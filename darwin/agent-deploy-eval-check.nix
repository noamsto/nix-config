# Eval check for the darwin nix-config.deploy.agentTrigger: asserts the option
# guards, the exact launchd daemons, launchers and sudoers drop-in. Every
# expectation is a Nix-level assertMsg and only discarded-context strings or
# booleans reach the derivation, so nothing darwin is built.
{
  pkgs,
  exampleDarwin,
}: let
  inherit (pkgs) lib;
  noCtx = builtins.unsafeDiscardStringContext;

  moduleFile = "darwin/agent-deploy.nix";
  prefix = "nix-config.deploy.agentTrigger:";
  optionPath = "nix-config.deploy.agentTrigger";
  flakeRef = "github:example/nix-config";
  daemonPrefix = "nix-config-deploy";
  dropIn = "nix-config-agent-deploy";
  launcherComment = "# Run as a child: launchd's pid must stay /bin/bash, the stable binary a TCC grant names.";

  mk = agentExtra: extraModules:
    exampleDarwin.extendModules {
      modules =
        [
          {
            nix-config.deploy.agentTrigger =
              {
                enable = true;
                flake = flakeRef;
                user = "alice";
              }
              // agentExtra;
          }
        ]
        ++ extraModules;
    };

  # Reading only the module's own definitions avoids evaluating the merged
  # assertions of every module.
  moduleDefinitions = sys: lib.filter (d: lib.hasSuffix moduleFile d.file) sys.options.assertions.definitionsWithLocations;
  moduleFailed = sys: lib.concatMap (d: map (a: a.message) (lib.filter (a: !a.assertion) d.value)) (moduleDefinitions sys);

  prefixed = lib.filter (lib.hasPrefix prefix);
  rejects = opt: msgs: lib.any (lib.hasInfix "${optionPath}.${opt}") (prefixed msgs);

  baseline = mk {} [];
  cfg = baseline.config;

  scripts = import ./agent-deploy-scripts.nix {
    inherit (baseline) pkgs;
    inherit (baseline.pkgs) lib;
    darwinRebuild = "${cfg.system.build.darwin-rebuild}/bin/darwin-rebuild";
    flake = flakeRef;
    host = "example-darwin";
  };
  darwinRebuildPath = noCtx "${cfg.system.build.darwin-rebuild}/bin/darwin-rebuild";

  daemons = [
    {
      attr = "nix-config-deploy";
      label = "org.nix-config.deploy";
      script = "deploy";
    }
    {
      attr = "nix-config-deploy-rollback";
      label = "org.nix-config.deploy-rollback";
      script = "rollback";
    }
  ];

  unsetKeys = ["KeepAlive" "RunAtLoad" "StartInterval" "StartCalendarInterval" "WatchPaths" "QueueDirectories" "Sockets" "EnvironmentVariables" "UserName"];

  daemonOk = d: let
    sc = cfg.launchd.daemons.${d.attr}.serviceConfig;
    log = "/var/log/${d.label}.log";
  in
    sc.Label
    == d.label
    && sc.ProgramArguments == ["/bin/bash" "/etc/nix-config-deploy/${d.script}"]
    && sc.StandardOutPath == log
    && sc.StandardErrorPath == log
    && lib.all (k: sc.${k} == null) unsetKeys
    && !lib.hasInfix builtins.storeDir cfg.environment.launchDaemons."${d.label}.plist".text;

  expectedLauncher = body: "#!/bin/bash\n${launcherComment}\n${noCtx body}\nexit $?\n";
  launcherOk = d: let
    text = noCtx cfg.environment.etc."nix-config-deploy/${d.script}".text;
  in
    text
    == expectedLauncher scripts.${d.script}
    && !lib.any (l: builtins.match "[[:space:]]*exec([[:space:]].*)?" l != null) (lib.splitString "\n" text);

  deployText = noCtx scripts.deploy.text;
  rollbackText = noCtx scripts.rollback.text;

  sudoersText = noCtx cfg.environment.etc."sudoers.d/${dropIn}".text;
  sudoersLines = lib.filter (l: l != "") (lib.splitString "\n" sudoersText);
  sudoersLine = label: "alice ALL=(root) NOPASSWD: /bin/launchctl kickstart system/${label}";
  lineShape = ''alice ALL=\(root\) NOPASSWD: /bin/launchctl kickstart system/org\.nix-config\.deploy(-rollback)?'';

  badFlakes = [
    "/etc/nixos"
    "."
    "./flake"
    "path:/x"
    "file:///x"
    "git+file:///x"
    "git+https://x/y?dir=z"
    "github:o/r?ref=x"
    "github:o/r#attr"
    "github:o/r/a;b"
    "github:o/r/a b"
    "github:o/../r"
    ""
    "http://x/y"
    "ssh://git@h/r"
    "flake:nixpkgs"
    "tarball+https://x/y.tar"
    "github:o"
    # Split so secret scanners don't take the fixture for a real credential.
    ("git+https://u" + ":tok@h/r")
    "git+https://tok@h/r"
  ];
  goodFlakes = [
    "github:example/nix-config"
    "github:o/r/main"
    "git+ssh://git@github.com/o/r"
    "git+https://example.com/o/r.git"
  ];
  badHosts = ["a#b" "a/b" "a b" "-x" ""];
  goodHosts = ["example" "my-host.1"];
  badUsers = ["root" "ghost" "ALL" "%admin" "a,b" "a b" "a:b" "a=b"];

  perValue = label: values: f:
    lib.listToAttrs (map (v: {
        name = "${label} ${builtins.toJSON v}";
        value = f v;
      })
      values);

  cases =
    {
      "toplevel evaluates" = lib.hasSuffix ".drv" (noCtx baseline.config.system.build.toplevel.drvPath);
      "module contributes assertions" = moduleDefinitions baseline != [];
      "baseline passes its own assertions" = prefixed (moduleFailed baseline) == [];

      "exactly the two daemons" = lib.filter (lib.hasPrefix daemonPrefix) (lib.attrNames cfg.launchd.daemons) == map (d: d.attr) daemons;

      "deploy script runs the fixed switch" = lib.hasInfix ''"${darwinRebuildPath}" switch --flake "${flakeRef}#example-darwin" --refresh --no-update-lock-file'' deployText;
      "rollback script switches generation" = lib.hasInfix ''"${darwinRebuildPath}" --switch-generation'' rollbackText;
      "rollback script avoids nix-env" = !lib.hasInfix "/bin/nix-env" rollbackText;

      "sudoers is exactly the two kickstart lines" = sudoersText == lib.concatMapStrings (d: "${sudoersLine d.label}\n") daemons;
      "sudoers lines all match the fixed shape" = lib.all (l: builtins.match lineShape l != null) sudoersLines;
      "sudoers has two lines" = lib.length sudoersLines == 2;
      "sudoers has no glob or negation" = !lib.any (c: lib.hasInfix c sudoersText) ["*" "?" "[" "!"];
      "sudoers commands never say ALL" = lib.all (l: !lib.hasInfix "ALL" (lib.last (lib.splitString "NOPASSWD: " l))) sudoersLines;
      "sudoers drop-in name has no dot" = !lib.hasInfix "." dropIn;
      "sudoers drop-in sorts after the nix-darwin extra config" = dropIn > "10-nix-darwin-extra-config";

      "rejects user-less config" = rejects "user" (moduleFailed (mk {user = null;} []));
      "rejects empty host via networking.hostName" = rejects "host" (moduleFailed (mk {} [{networking.hostName = lib.mkForce null;}]));
      "rejects credentialed flake" = rejects "flake" (moduleFailed (mk {flake = "git+https://tok@h/r";} []));

      "feature off: no deploy daemons" = lib.filter (lib.hasPrefix daemonPrefix) (lib.attrNames exampleDarwin.config.launchd.daemons) == [];
      "feature off: no sudoers drop-in" = !(exampleDarwin.config.environment.etc ? "sudoers.d/${dropIn}");
      "feature off: no launchers" = !lib.any (n: lib.hasPrefix "nix-config-deploy/" n) (lib.attrNames exampleDarwin.config.environment.etc);
      "feature off: no failed assertion" = prefixed (moduleFailed exampleDarwin) == [];
    }
    // lib.listToAttrs (lib.concatMap (d: [
        {
          name = "daemon ${d.attr} is exactly the fixed launcher";
          value = daemonOk d;
        }
        {
          name = "launcher ${d.script} is a plain child run";
          value = launcherOk d;
        }
      ])
      daemons)
    // perValue "rejects flake" badFlakes (f: rejects "flake" (moduleFailed (mk {flake = f;} [])))
    // perValue "accepts flake" goodFlakes (f: prefixed (moduleFailed (mk {flake = f;} [])) == [])
    // perValue "rejects host" badHosts (h: rejects "host" (moduleFailed (mk {host = h;} [])))
    // perValue "accepts host" goodHosts (h: prefixed (moduleFailed (mk {host = h;} [])) == [])
    // perValue "rejects user" badUsers (u: rejects "user" (moduleFailed (mk {user = u;} [])));
in
  assert lib.all lib.id (lib.mapAttrsToList (n: ok: lib.assertMsg ok "darwin-agent-deploy-eval: ${n}") cases);
    pkgs.runCommand "darwin-agent-deploy-eval" {} "touch $out"

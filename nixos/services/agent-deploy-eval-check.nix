# Eval check for nix-config.deploy.agentTrigger: asserts the option guards, the
# exact rendered unit strings and the polkit fragment. Every expectation is a
# Nix-level assertMsg, so a regression fails while the drvPath is computed.
{
  pkgs,
  example,
}: let
  inherit (pkgs) lib;

  moduleFile = "nixos/services/agent-deploy.nix";
  prefix = "nix-config.deploy.agentTrigger:";
  optionPath = "nix-config.deploy.agentTrigger";
  deployUnit = "nixos-deploy.service";
  rollbackUnit = "nixos-deploy-rollback.service";

  mk = agentExtra: extraModules:
    example.extendModules {
      modules =
        [
          {
            users.users.agent.isNormalUser = true;
            users.users.mallory.isNormalUser = true;
            nix-config.deploy.agentTrigger =
              {
                enable = true;
                flake = "github:example/nix-config";
                user = "agent";
              }
              // agentExtra;
          }
        ]
        ++ extraModules;
    };

  failed = sys: map (a: a.message) (lib.filter (a: !a.assertion) sys.config.assertions);

  # Reading only the module's own definitions avoids evaluating the merged
  # assertions of every module; the trusted-user cases need merged config and
  # use `failed` instead.
  moduleDefinitions = sys: lib.filter (d: lib.hasSuffix moduleFile d.file) sys.options.assertions.definitionsWithLocations;
  moduleFailed = sys: lib.concatMap (d: map (a: a.message) (lib.filter (a: !a.assertion) d.value)) (moduleDefinitions sys);

  prefixed = lib.filter (lib.hasPrefix prefix);
  rejects = opt: msgs: lib.any (lib.hasInfix "${optionPath}.${opt}") (prefixed msgs);
  rejectsTrusted = msgs: rejects "user" msgs && lib.any (lib.hasInfix "trusted") (prefixed msgs);

  baseline = mk {} [];
  base = {
    inherit (baseline.config.networking) hostName;
    inherit (baseline.config.system.build) nixos-rebuild;
    utils = baseline._module.args.utils;
  };
  expectedDeploy = base.utils.escapeSystemdExecArgs [
    "${base.nixos-rebuild}/bin/nixos-rebuild"
    "switch"
    "--flake"
    "github:example/nix-config#${base.hostName}"
    "--refresh"
    "--no-update-lock-file"
  ];

  # `or null` keeps a missing module a failed agent-deploy-eval case instead
  # of an "attribute missing" error.
  svc = sys: name: sys.config.systemd.services.${name} or null;
  # The first two argv elements are the module's lock wrapper and the unit's
  # helper script; everything after them must match exactly.
  lockedExec = helper: execStart: builtins.match ''"${builtins.storeDir}/[a-z0-9]{32}-nixos-deploy-locked" "${builtins.storeDir}/[a-z0-9]{32}-nixos-deploy-${helper}"(.*)'' execStart;
  unitOk = name: helper: rest: let
    s = svc baseline name;
    locked = lockedExec helper (s.serviceConfig.ExecStart or "");
  in
    s
    != null
    && locked != null
    && lib.head locked == rest
    && (s.serviceConfig.StateDirectory or null) == "nixos-deploy"
    && (s.serviceConfig.StateDirectoryMode or null) == "0700"
    && (s.serviceConfig.Type or null) == "oneshot"
    && (s.serviceConfig.User or "root") == "root"
    && !(s.serviceConfig ? EnvironmentFile)
    && (s.wantedBy or null) == []
    && (s.requiredBy or null) == []
    && (s.restartIfChanged or null) == false
    && (s.unitConfig.X-StopOnRemoval or null) == false
    && lib.elem "network-online.target" (s.wants or [])
    && lib.elem "network-online.target" (s.after or []);

  recordsOutcome = name: let
    stopPost = (svc baseline name).serviceConfig.ExecStopPost or "";
  in
    lib.hasInfix "-nixos-deploy-record " stopPost && lib.hasSuffix " ${name}" stopPost;

  deployNamed = lib.filter (lib.hasPrefix "nixos-deploy");
  systemdUnits = baseline.config.systemd;

  # nothing may depend on the deploy units: `restart-dependencies` would
  # otherwise propagate a trigger's restart to the dependent.
  dependsOnDeploy = value:
    lib.any (field: lib.any (u: lib.elem u [deployUnit rollbackUnit]) (value.${field} or [])) ["partOf" "bindsTo" "requires" "requisite"];
  anyDependent = lib.any (set: lib.any dependsOnDeploy (lib.attrValues (systemdUnits.${set} or {}))) ["services" "targets" "sockets" "timers" "paths"];

  # polkit fragment of the ENABLED system: `mkIf false` definitions are
  # dropped, so the feature-off system would show none.
  polkitDefinitions = sys: lib.filter (d: lib.hasSuffix moduleFile d.file) sys.options.security.polkit.extraConfig.definitionsWithLocations;
  fragment = lib.concatStrings (map (d: d.value) (polkitDefinitions baseline));
  occurrences = needle: lib.length (lib.splitString needle fragment) - 1;
  guardedUnits = lib.unique (lib.sort lib.lessThan (map lib.head (lib.filter lib.isList (builtins.split "([A-Za-z0-9@_.-]+\\.service)" fragment))));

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

  perValue = label: values: f:
    lib.listToAttrs (map (v: {
        name = "${label} ${builtins.toJSON v}";
        value = f v;
      })
      values);

  cases =
    {
      "module contributes assertions" = moduleDefinitions baseline != [];
      "plain agent passes the trusted-user rule" = prefixed (failed baseline) == [];
      "other user in trusted-users does not fail agent" = prefixed (failed (mk {} [{nix.settings.trusted-users = ["mallory"];}])) == [];

      "rejects user root" = rejects "user" (moduleFailed (mk {user = "root";} []));
      "rejects undefined user" = rejects "user" (moduleFailed (mk {user = "ghost";} []));
      "rejects wheel member via extraGroups" = rejectsTrusted (failed (mk {} [{users.users.agent.extraGroups = ["wheel"];}]));
      "rejects wheel as primary group" = rejectsTrusted (failed (mk {} [{users.users.agent.group = "wheel";}]));
      "rejects user named in trusted-users" = rejectsTrusted (failed (mk {} [{nix.settings.trusted-users = ["agent"];}]));
      "rejects wheel member via users.groups.wheel.members" = rejectsTrusted (failed (mk {} [{users.groups.wheel.members = ["agent"];}]));
      "rejects trusted-users wildcard" = rejectsTrusted (failed (mk {} [{nix.settings.trusted-users = ["*"];}]));

      "deploy unit is exactly the fixed command" = unitOk "nixos-deploy" "record-undo" " ${expectedDeploy}";
      "rollback unit is exactly the guarded undo" = unitOk "nixos-deploy-rollback" "undo" "";
      "deploy unit records its outcome" = recordsOutcome "nixos-deploy";
      "rollback unit records its outcome" = recordsOutcome "nixos-deploy-rollback";
      "only the two deploy services exist" = deployNamed (lib.attrNames systemdUnits.services) == ["nixos-deploy" "nixos-deploy-rollback"];
      "no deploy timer, socket or path" = deployNamed (lib.concatMap lib.attrNames (map (set: systemdUnits.${set} or {}) ["timers" "sockets" "paths"])) == [];
      "no unit depends on a deploy unit" = !anyDependent;

      "polkit has exactly one module definition" = lib.length (polkitDefinitions baseline) == 1;
      "polkit allows exactly once" = occurrences "polkit.Result.YES" == 1;
      "polkit returns no other result" = occurrences "polkit.Result." == 1;
      "polkit adds exactly one rule" = occurrences "polkit.addRule" == 1;
      "polkit guards only manage-units" = occurrences "org.freedesktop.systemd1" == 1 && lib.hasInfix "org.freedesktop.systemd1.manage-units" fragment;
      "polkit guards only the two units" = guardedUnits == lib.sort lib.lessThan [deployUnit rollbackUnit];
      "polkit requires the start verb" = lib.hasInfix ''action.lookup("verb") == "start"'' fragment;
      "polkit requires the configured user" = lib.hasInfix ''subject.user == "agent"'' fragment;
      "polkit does not match groups" = !lib.hasInfix "isInGroup" fragment;

      "feature off: no deploy services" = svc example "nixos-deploy" == null && svc example "nixos-deploy-rollback" == null;
      "feature off: no polkit fragment" = polkitDefinitions example == [];
      "feature off: no failed assertion" = prefixed (moduleFailed example) == [];
    }
    // perValue "rejects flake" badFlakes (f: rejects "flake" (moduleFailed (mk {flake = f;} [])))
    // perValue "accepts flake" goodFlakes (f: prefixed (moduleFailed (mk {flake = f;} [])) == [])
    // perValue "rejects host" badHosts (h: rejects "host" (moduleFailed (mk {host = h;} [])))
    // perValue "accepts host" goodHosts (h: prefixed (moduleFailed (mk {host = h;} [])) == []);
in
  assert lib.all lib.id (lib.mapAttrsToList (n: ok: lib.assertMsg ok "agent-deploy-eval: ${n}") cases);
    pkgs.runCommand "agent-deploy-eval" {} "touch $out"

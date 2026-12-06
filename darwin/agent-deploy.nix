{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.nix-config.deploy.agentTrigger;
  opt = "nix-config.deploy.agentTrigger";
  inherit (cfg) flake user;
  v = import ../lib/agent-deploy.nix {inherit lib;};

  userOk = user != null && v.userNameOk user && user != "root" && lib.hasAttr user config.users.users;

  scripts = import ./agent-deploy-scripts.nix {
    inherit pkgs lib;
    darwinRebuild = "${config.system.build.darwin-rebuild}/bin/darwin-rebuild";
    inherit (cfg) flake host;
  };

  units = [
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

  # nix-darwin activation unloads and kills a daemon whose plist changed, which
  # would abort a running deploy when it switches to a new generation. The plist
  # therefore names only fixed /bin and /etc paths, never a store path; the
  # store scripts change behind the stable /etc launcher instead.
  daemon = u: {
    name = u.attr;
    value.serviceConfig = {
      Label = u.label;
      ProgramArguments = ["/bin/bash" "/etc/nix-config-deploy/${u.script}"];
      StandardOutPath = "/var/log/${u.label}.log";
      StandardErrorPath = "/var/log/${u.label}.log";
    };
  };

  launcher = u: {
    name = "nix-config-deploy/${u.script}";
    value.text = ''
      #!/bin/bash
      # Run as a child: launchd's pid must stay /bin/bash, the stable binary a TCC grant names.
      ${scripts.${u.script}}
      exit $?
    '';
  };
in {
  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = !cfg.enable || v.flakeShapeOk flake;
          message = "${opt}: ${opt}.flake must be `github:<owner>/<repo>[/<ref>]`, `git+https://<host>/<path>` or `git+ssh://<host>/<path>` with no query (`?`), fragment (`#`), `..`, whitespace or shell characters; got ${builtins.toJSON flake}.";
        }
        {
          assertion = !cfg.enable || v.flakeCredentialFree flake;
          message = "${opt}: ${opt}.flake must not carry credentials in its authority (any `user@` on https, `user:token@` on ssh): they would be readable in the launcher and the Nix store. Give root an access token or SSH key instead.";
        }
        {
          assertion = !cfg.enable || v.hostOk cfg.host;
          message = "${opt}: ${opt}.host must match `[A-Za-z0-9][A-Za-z0-9._-]*` (a plain darwinConfigurations attribute); got ${builtins.toJSON cfg.host}.";
        }
        {
          assertion = !cfg.enable || userOk;
          message = "${opt}: ${opt}.user must name a user defined in users.users other than root, with no sudoers metacharacters; got ${builtins.toJSON user}.";
        }
      ];
    }
    (lib.mkIf cfg.enable {
      launchd.daemons = lib.listToAttrs (map daemon units);

      environment.etc =
        lib.listToAttrs (map launcher units)
        // {
          # Root runas: kickstarting a system-domain daemon needs root, and
          # macOS has no polkit to grant it per job. sudo applies the last
          # matching rule, so the name sorts after nix-darwin's
          # 10-nix-darwin-extra-config and a broader rule there cannot add a
          # password prompt; no dot, since sudo skips such files in sudoers.d.
          "sudoers.d/nix-config-agent-deploy".text =
            lib.concatMapStrings (u: "${user} ALL=(root) NOPASSWD: /bin/launchctl kickstart system/${u.label}\n") units;
        };
    })
  ];
}

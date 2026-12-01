{
  config,
  lib,
  pkgs,
  utils,
  ...
}: let
  cfg = config.nix-config.deploy.agentTrigger;
  opt = "nix-config.deploy.agentTrigger";
  inherit (cfg) flake user;

  # No query at all: `?dir=`, `?ref=`, `?rev=` or `?narHash=` would let the ref
  # redirect what the root deploy fetches. Remote schemes only, so the build
  # never reads a local path the triggering user could write.
  ch = "[A-Za-z0-9._-]";
  url = "[A-Za-z0-9._~@:+-]";
  githubRef = "github:${ch}+/${ch}+(/${ch}+)?";
  gitRef = "git\\+(https|ssh)://${url}+/(${url}|/)+";
  flakeShapeOk =
    flake
    != null
    && (builtins.match githubRef flake != null || builtins.match gitRef flake != null)
    && !lib.hasInfix ".." flake;

  # Credentials would land in the world-readable unit file and store. On https
  # any userinfo can be a token (`<token>@host`); on ssh only a `:` password can.
  gitMatch =
    if flake == null
    then null
    else builtins.match "git\\+(https|ssh)://([^/]*)/.*" flake;
  authority = lib.elemAt gitMatch 1;
  flakeCredentialFree =
    gitMatch
    == null
    || (
      if lib.head gitMatch == "https"
      then !lib.hasInfix "@" authority
      else builtins.match "([A-Za-z0-9._~+-]+@)?[A-Za-z0-9._~:+-]+" authority != null
    );

  userDefined =
    user
    != null
    && builtins.match "[A-Za-z_][A-Za-z0-9._-]*" user != null
    && lib.hasAttr user config.users.users;

  # A trusted Nix user can add unsigned store paths, so it could plant the
  # exact outputs the root deploy then substitutes and activates.
  userGroups = let
    u = config.users.users.${user};
  in
    [u.group] ++ u.extraGroups ++ lib.attrNames (lib.filterAttrs (_: g: lib.elem user g.members) config.users.groups);
  isTrusted = lib.any (e: e == "*" || e == user || (lib.hasPrefix "@" e && lib.elem (lib.removePrefix "@" e) userGroups)) config.nix.settings.trusted-users;

  nixos-rebuild = "${config.system.build.nixos-rebuild}/bin/nixos-rebuild";

  # systemd unloads a successful oneshot nothing references, so its own
  # Result and InvocationID do not survive the run; each run records them here.
  recorder = pkgs.writeShellScript "nixos-deploy-record" ''
    set -eu
    dir=/run/nixos-deploy
    ${pkgs.coreutils}/bin/install -d -m 0755 -o root -g root "$dir"
    tmp=$(${pkgs.coreutils}/bin/mktemp "$dir/.$1.XXXXXX")
    printf 'INVOCATION_ID=%s\nSERVICE_RESULT=%s\nEXIT_CODE=%s\nEXIT_STATUS=%s\n' \
      "$INVOCATION_ID" "$SERVICE_RESULT" "''${EXIT_CODE-}" "''${EXIT_STATUS-}" > "$tmp"
    ${pkgs.coreutils}/bin/chmod 0644 "$tmp"
    ${pkgs.coreutils}/bin/mv -f "$tmp" "$dir/$1"
  '';

  # Deploy, rollback and nixos-upgrade must not switch concurrently: the boot
  # default and the active generation would diverge. The lock is created
  # root-only (umask 077) so no other uid can open and hold it; fd 9 stays open
  # across the exec, so the lock is held for the whole deploy or undo.
  lockWrapper = pkgs.writeShellScript "nixos-deploy-locked" ''
    set -eu
    umask_was=$(umask)
    umask 077
    exec 9>>/run/switch-as-owner.lock
    umask "$umask_was"
    ${pkgs.util-linux}/bin/flock -n 9 || { echo "nixos-deploy: waiting for another switch to finish" >&2; ${pkgs.util-linux}/bin/flock 9; }
    exec "$@"
  '';

  profiles = "/nix/var/nix/profiles";
  undoRecord = "/var/lib/nixos-deploy/undo";

  # Runs the deploy and, when it moved the system profile, records the link and
  # store path before and after so the rollback can undo exactly this deploy.
  # The old record goes first: a failed or no-op run must leave nothing to undo,
  # not an earlier deploy. A failed activation after the profile moved is
  # recorded too.
  recordDeploy = pkgs.writeShellScript "nixos-deploy-record-undo" ''
    set -eu
    ${pkgs.coreutils}/bin/rm -f ${undoRecord}
    pre=$(${pkgs.coreutils}/bin/readlink ${profiles}/system || true)
    pre_path=$(${pkgs.coreutils}/bin/readlink -f ${profiles}/system || true)
    status=0
    "$@" || status=$?
    post=$(${pkgs.coreutils}/bin/readlink ${profiles}/system || true)
    post_path=$(${pkgs.coreutils}/bin/readlink -f ${profiles}/system || true)
    if [ -n "$pre" ] && [ -n "$post" ] && [ "$pre" != "$post" ]; then
      tmp=$(${pkgs.coreutils}/bin/mktemp ${undoRecord}.XXXXXX)
      printf 'PRE=%s\nPRE_PATH=%s\nPOST=%s\nPOST_PATH=%s\n' "$pre" "$pre_path" "$post" "$post_path" > "$tmp"
      ${pkgs.coreutils}/bin/mv -f "$tmp" ${undoRecord}
    fi
    exit "$status"
  '';

  # Repeated `--rollback` would walk back to any retained generation; the undo
  # is bound to the agent's own last deploy, once, while it is still current.
  # Nix reuses generation numbers after deletions, so the store paths bind it,
  # and a record refused once can never become valid again.
  undo = pkgs.writeShellScript "nixos-deploy-undo" ''
    set -eu
    if [ ! -e ${undoRecord} ]; then
      echo "nothing to undo: no recorded agent deploy" >&2
      exit 1
    fi
    refuse() {
      echo "$1" >&2
      ${pkgs.coreutils}/bin/rm -f ${undoRecord}
      exit 1
    }
    field() { ${pkgs.gnused}/bin/sed -n "s/^$1=//p" ${undoRecord}; }
    pre=$(field PRE)
    pre_path=$(field PRE_PATH)
    post=$(field POST)
    post_path=$(field POST_PATH)
    link='^system-[0-9]+-link$'
    store='^/nix/store/[a-z0-9]{32}-[^/]+$'
    if ! [[ $pre =~ $link && $post =~ $link && $pre_path =~ $store && $post_path =~ $store ]]; then
      refuse "malformed record ${undoRecord}"
    fi
    cur=$(${pkgs.coreutils}/bin/readlink ${profiles}/system || true)
    cur_path=$(${pkgs.coreutils}/bin/readlink -f ${profiles}/system || true)
    if [ "$cur" != "$post" ] || [ "$cur_path" != "$post_path" ]; then
      refuse "refusing: the system profile is $cur ($cur_path), not the agent's deploy $post ($post_path)"
    fi
    if [ ! -e "${profiles}/$pre" ]; then
      refuse "generation $pre is gone"
    fi
    if [ "$(${pkgs.coreutils}/bin/readlink -f "${profiles}/$pre")" != "$pre_path" ]; then
      refuse "generation $pre is gone: it is no longer $pre_path"
    fi
    # Consumed before switching, so a failed activation cannot be undone again.
    ${pkgs.coreutils}/bin/rm -f ${undoRecord}
    gen=''${pre#system-}
    ${config.nix.package}/bin/nix-env -p ${profiles}/system --switch-generation "''${gen%-link}"
    exec ${profiles}/system/bin/switch-to-configuration switch
  '';

  mkUnit = name: description: argv: {
    inherit description;
    # The switch replaces this unit's own definition; activation must neither
    # restart nor stop the run that is performing it.
    restartIfChanged = false;
    unitConfig.X-StopOnRemoval = false;
    wants = ["network-online.target"];
    after = ["network-online.target"];
    environment = config.nix.envVars // config.networking.proxy.envVars // {HOME = "/root";};
    # nix shells out to git and ssh for git+ssh inputs.
    path = [pkgs.coreutils pkgs.gitMinimal config.programs.ssh.package config.nix.package];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = utils.escapeSystemdExecArgs ([lockWrapper] ++ argv);
      ExecStopPost = "${recorder} ${name}";
      StateDirectory = "nixos-deploy";
      StateDirectoryMode = "0700";
    };
  };
in {
  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = !cfg.enable || flakeShapeOk;
          message = "${opt}: ${opt}.flake must be `github:<owner>/<repo>[/<ref>]`, `git+https://<host>/<path>` or `git+ssh://<host>/<path>` with no query (`?`), fragment (`#`), `..`, whitespace or shell characters; got ${builtins.toJSON flake}.";
        }
        {
          assertion = !cfg.enable || flakeCredentialFree;
          message = "${opt}: ${opt}.flake must not carry credentials in its authority (any `user@` on https, `user:token@` on ssh): they would be readable in the unit file and the Nix store. Give root an access token or SSH key instead.";
        }
        {
          assertion = !cfg.enable || builtins.match "[A-Za-z0-9][A-Za-z0-9._-]*" cfg.host != null;
          message = "${opt}: ${opt}.host must match `[A-Za-z0-9][A-Za-z0-9._-]*` (a plain nixosConfigurations attribute); got ${builtins.toJSON cfg.host}.";
        }
        {
          assertion = !cfg.enable || (userDefined && user != "root");
          message = "${opt}: ${opt}.user must name a user defined in users.users other than root; got ${builtins.toJSON user}.";
        }
        {
          assertion = !cfg.enable || !userDefined || !isTrusted;
          message = "${opt}: ${opt}.user ${builtins.toJSON user} is a Nix trusted user (named, `*`, or via an `@group` in nix.settings.trusted-users). A trusted Nix user can write unsigned store paths and so poison the store the root deploy builds from; take it out of that group or narrow nix.settings.trusted-users.";
        }
      ];
    }
    (lib.mkIf cfg.enable {
      # nixpkgs leaves polkit off, and without polkitd systemd refuses every
      # unprivileged manage-units call.
      security.polkit.enable = true;

      # Only `start` is granted, but polkit never sees the job mode: `start
      # --job-mode=flush` cancels every installed job, running or waiting.
      # Dependent-free units bound `isolate`/`restart-dependencies`, not `flush`.
      security.polkit.extraConfig = ''
        polkit.addRule(function(action, subject) {
          if (action.id == "org.freedesktop.systemd1.manage-units" &&
              (action.lookup("unit") == "nixos-deploy.service" ||
               action.lookup("unit") == "nixos-deploy-rollback.service") &&
              action.lookup("verb") == "start" &&
              subject.user == ${builtins.toJSON user}) {
            return polkit.Result.YES;
          }
        });
      '';

      # No journal group is added: the host decides who may read the logs.
      systemd.services = {
        nixos-deploy = mkUnit "nixos-deploy" "Switch to this host's configuration from the fixed remote flake" [
          recordDeploy
          nixos-rebuild
          "switch"
          "--flake"
          "${flake}#${cfg.host}"
          "--refresh"
          "--no-update-lock-file"
        ];
        nixos-deploy-rollback = mkUnit "nixos-deploy-rollback" "Undo the agent's last deploy (switch back to the generation before it)" [undo];
      };
    })
  ];
}

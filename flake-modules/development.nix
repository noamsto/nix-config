# Development environment configuration
{inputs, ...}: {
  imports = [
    inputs.treefmt-nix.flakeModule
    ../pre-commit-hooks.nix
  ];

  perSystem = {
    inputs',
    config,
    pkgs,
    lib,
    system,
    ...
  }: let
    exampleDarwin = inputs.nix-darwin.lib.darwinSystem {modules = [(import ../hosts/example-darwin {inherit (inputs) self;})];};
  in {
    # Match the hosts' pkgs: devShell tools sit first on PATH, so a stock build
    # here (e.g. nom) would shadow the patched system one.
    _module.args.pkgs = import inputs.nixpkgs {
      inherit system;
      overlays = import ../lib/overlays.nix inputs;
      config.allowUnfree = true;
    };

    # The hosts' pkgs (overlays + allowUnfree), for scripts/update-bot's failure-to-attr mapping.
    legacyPackages = pkgs;

    checks =
      {
        # pi's hookyard guard manifest, end to end: the locked hookyard binary
        # installs it, then routes real pi tool_call payloads through the real
        # handler executables. A guard that stops blocking fails open and silently,
        # so it is checked here rather than left to the rebuild.
        pi-guards = import ../home/ai/pi/guards-check.nix {
          inherit pkgs;
          hookyard = inputs'.hookyard.packages.default;
          inherit (inputs) dispatcher;
        };

        # Every pi handler in the locked dispatcher's hookyard.json must reach the
        # generated manifest, or be in guards.nix's explicit exclusion list. A
        # silently dropped handler fails the build here rather than disappearing
        # at hook-fire time.
        pi-dispatcher-manifest = import ../home/ai/pi/dispatcher-manifest-check.nix {
          inherit pkgs;
          inherit (inputs) dispatcher;
        };

        # Pi-Bolt uses dispatcher's compiled-in extensions only when dispatch's
        # `-e $PI_DIR/extensions/...` path equals the compiled one; on a drift
        # workers silently load them interpreted, so a mismatch fails here.
        pi-dispatcher-compiled-path = let
          piDir = lib.removeSuffix "/extensions/subagent/index.ts" config.packages.pi-bolt-compiled.compiledExtensionPaths.dispatcher-subagent;
        in
          pkgs.runCommand "pi-dispatcher-compiled-path" {} ''
            if ! grep -qF '_resolve_dir PI_DIR DISPATCHER_PI_DIR "${piDir}"' ${inputs'.dispatcher.packages.dispatch}/bin/dispatch; then
              echo "dispatch's PI_DIR is not ${piDir}, the path pi-bolt-compiled compiles dispatcher's extensions from" >&2
              exit 1
            fi
            touch $out
          '';

        # Direct bats regression suite for the pi openrouter auth.json upsert script.
        pi-openrouter-auth = import ../home/ai/pi/openrouter-auth-check.nix {inherit pkgs;};

        # Merge unit tests for the pi managed-settings modelOverrides block.
        pi-model-overrides = import ../home/ai/pi/model-overrides-check.nix {inherit pkgs;};

        # Unit tests of the flake-update bot's input and pin selection and
        # failure-to-attr logic; the cascade config files, cache-gate.json,
        # lib/caches.nix and flake.lock are copied in for the config test.
        update-bot = pkgs.runCommand "update-bot-tests" {nativeBuildInputs = [pkgs.python3];} ''
          cp -r ${../scripts/update-bot} src
          chmod -R u+w src
          cp ${../.github/upstreams.json} src/upstreams.json
          cp ${../.github/consumers.json} src/consumers.json
          cp ${../.github/cache-gate.json} src/cache-gate.json
          cp ${../lib/caches.nix} src/caches.nix
          cp ${../flake.lock} src/flake.lock
          PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover src
          touch $out
        '';

        # Unit tests of the R2 binary-cache tool; build.yml and cache-gc.yml are copied in for the workflow consistency tests, and lib/caches.nix for the substituter-partition test (no nix binary in the check, so it is read as text).
        nix-cache = pkgs.runCommand "nix-cache-tests" {nativeBuildInputs = [pkgs.python3];} ''
          cp -r ${../scripts/nix-cache} src
          chmod -R u+w src
          cp ${../.github/workflows/build.yml} src/build.yml
          cp ${../.github/workflows/cache-gc.yml} src/cache-gc.yml
          cp ${../lib/caches.nix} src/caches.nix
          PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover src
          touch $out
        '';

        # Direct bats regression suite for the secret-read, git-identity and pgrep-self-match guard scripts.
        agent-hooks = import ../home/ai/agent-hooks/check.nix {inherit pkgs;};

        # Merging Tern's default settings into a user's settings.json.
        tern-seed = import ../home/tern-check.nix {inherit pkgs;};

        # Direct bats regression suite for the deslop push guard.
        deslop-guard = import ../home/ai/claude-code/check.nix {inherit pkgs;};

        # Direct bats regression suite for the lock-commit fish function.
        lock-commit = import ../home/terminal/fish/check.nix {inherit pkgs;};

        # Direct bats regression suite for the secret-commit fish function,
        # including a real sops round trip on a throwaway age key.
        secret-commit = import ../home/terminal/fish/secret-commit-check.nix {inherit pkgs;};

        # Every locked input must come from a public URL scheme. A
        # `github:<owner>/<private-repo>` node passes this walk, so CI also
        # archives every input with no access tokens. URLs with embedded
        # credentials also fail.
        no-private-inputs = pkgs.runCommand "no-private-inputs" {nativeBuildInputs = [pkgs.jq];} ''
          offenders=$(jq -c '[.nodes | to_entries[] | select(.value.locked != null)
            | select(.value.locked | ((.type == "github" or .type == "gitlab"
                or ((.url // "") | startswith("https://")))
                and ((.url // "") | test("^[a-z+]+://[^/]*@|[?&][^=&]*(token|key|signature|credential|secret|password)[^=&]*="; "i") | not)) | not) | .key]' ${../flake.lock})
          if [ "$offenders" != "[]" ]; then
            echo "flake.lock nodes not fetched from a public URL: $offenders" >&2
            exit 1
          fi
          touch $out
        '';
      }
      // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
        steam-console-idle = import ../nixos/steam-console/idle-test.nix {inherit pkgs;};
        # greetd IPC against the real PAM chain: a typed password never waits on
        # the fingerprint reader; only an empty submit uses it.
        greetd-pam = import ../nixos/hyprland/greetd-pam-test.nix {inherit pkgs;};
        # Only `start` of the two deploy units is allowed to the configured
        # user, against the real polkit and systemd job modes.
        agent-deploy = import ../nixos/services/agent-deploy-test.nix {inherit pkgs;};
        # Drives the real keyring TPM unlock units in a VM: one unlock per new
        # keyring control socket, and a broken PCR 7 seal notifies once.
        keyring-tpm-unlock = import ../nixos/hyprland/keyring-tpm-unlock-test.nix {inherit pkgs;};
        bt-headset-mode = import ../home/desktop/bt-headset/check.nix {inherit pkgs;};
        # Direct bats regression suite for the xresources-apply script, against a
        # real Xvfb server + xrdb (fresh-X-server behaviour).
        xresources-apply = import ../home/desktop/hyprland/check.nix {inherit pkgs;};

        # Direct bats regression suite for aegis-lock-guard: locks despite a
        # lingering lock client, never replaces one while the session is locked.
        aegis-lock-guard = import ../home/desktop/hyprland/aegis-lock-check.nix {inherit pkgs;};

        # voxtype-submit: the spoken "send send" trigger arms Enter only at the
        # end of an utterance, and Enter needs a fresh marker.
        voxtype-submit = import ../home/desktop/hyprland/voxtype-submit-check.nix {inherit pkgs;};

        theme-apply = import ../home/theme/check.nix {inherit pkgs;};

        # hyprmoncfg's post-apply hook against a stub hyprctl, and the generated
        # profile directory against hyprmoncfg's own validator.
        hyprmoncfg-post-apply = (import ../home/desktop/hyprland/hyprmoncfg-check.nix {inherit pkgs;}).post-apply;
        hyprmoncfg-profiles-valid = (import ../home/desktop/hyprland/hyprmoncfg-check.nix {inherit pkgs;}).profiles-valid;
        hyprmoncfg-profiles-invalid = (import ../home/desktop/hyprland/hyprmoncfg-check.nix {inherit pkgs;}).profiles-invalid;

        # Runs jellyfin-known-proxies against a missing, populated and
        # element-less network.xml, plus an idempotent rerun.
        jellyfin-known-proxies = import ../nixos/services/jellyfin-known-proxies-check.nix {inherit pkgs;};

        # Runs jellyfin-declarative against a mock Jellyfin API and a stub
        # systemctl: convergence, idempotence, failure paths and log hygiene.
        jellyfin-declarative = import ../nixos/services/jellyfin-declarative-check.nix {inherit pkgs;};
      }
      // lib.optionalAttrs (system == "x86_64-linux") {
        # The Nix-served LazyVim config, headless in the sandbox (x86_64-linux: the
        # example host's system).
        nvim-lazy = import ../home/nvim/check.nix {
          inherit pkgs;
          hmConfig = let
            inherit (inputs.self.nixosConfigurations.example) config;
          in
            config.home-manager.users.${config.username};
        };

        # The deployed hyprmoncfg profiles dir validates itself while building.
        hyprmoncfg-profiles-example-desktop = let
          inherit (inputs.self.nixosConfigurations.example-desktop) config;
        in
          config.home-manager.users.${config.username}.xdg.configFile."hyprmoncfg/profiles".source;

        # voxtype runs hooks and the OSD through sh, so its service PATH needs a shell.
        voxtype-service-path = import ../home/desktop/hyprland/voxtype-path-check.nix {
          inherit pkgs;
          host = inputs.self.nixosConfigurations.example-desktop;
        };

        # The example host with declarative Jellyfin, Open Subtitles and library
        # subtitle options: generated config and units hold secret paths only.
        jellyfin-declarative-eval = import ../nixos/services/jellyfin-declarative-eval-check.nix {
          inherit pkgs;
          inherit (inputs.self.nixosConfigurations) example;
        };

        # The example host with the agent deploy trigger enabled: option
        # assertions, exact unit strings and the polkit fragment.
        agent-deploy-eval = import ../nixos/services/agent-deploy-eval-check.nix {
          inherit pkgs;
          inherit (inputs.self.nixosConfigurations) example;
        };

        # The darwin example host with the agent deploy trigger enabled: option
        # assertions, daemons, launchers and the sudoers drop-in.
        darwin-agent-deploy-eval = import ../darwin/agent-deploy-eval-check.nix {inherit pkgs exampleDarwin;};

        # The Tern remote service in a VM: private flags, tailnet address only,
        # refused on the LAN and on trusted interfaces, one service with Tern's own.
        tern-remote = import ../home/tern-remote-test.nix {inherit pkgs inputs;};

        # The Tern remote option on and off, on NixOS and darwin.
        tern-remote-eval = import ../home/tern-remote-eval-check.nix {
          inherit pkgs exampleDarwin;
          inherit (inputs.self.nixosConfigurations) example;
        };

        # Runs the darwin deploy and rollback scripts against a fake profile tree.
        darwin-agent-deploy-scripts = import ../darwin/agent-deploy-scripts-check.nix {inherit pkgs;};

        # Instantiates templates/darwin-host against this checkout and evaluates
        # its aarch64-darwin system and homeConfigurations drvPaths (eval only).
        darwin-host-template-eval = import ../templates/darwin-host-eval-check.nix {inherit inputs pkgs;};

        # The activated pi managed settings still carry compaction.modelOverrides.
        pi-settings-activation = let
          inherit (inputs.self.nixosConfigurations.example) config;
        in
          import ../home/ai/pi/settings-activation-check.nix {
            inherit pkgs;
            inherit (config.home-manager.users.${config.username}.home.activation.piSettings) data;
          };
      };

    devShells.default = pkgs.mkShell {
      packages =
        [
          # Core NixOS configuration tools
          config.treefmt.build.wrapper
          pkgs.git
          pkgs.nh
          pkgs.prettier
          pkgs.fish
          pkgs.nix-output-monitor
          pkgs.just
          pkgs.statix
          pkgs.shellcheck
          # Same derivation the git hook calls, so the two cannot drift.
          config.pre-commit.settings.package

          # Package authoring helpers (see nix-package-authoring skill)
          pkgs.nurl # generate fetcher + hash from a URL
          pkgs.nix-init # scaffold a full derivation from a URL

          # Lightweight development essentials
          pkgs.jq # JSON processing (small and useful)
          pkgs.tokei # Code statistics (lightweight and useful for dev-stats)

          pkgs.home-manager
          pkgs.cachix
        ]
        # Remote NixOS installer — Linux-only, irrelevant on the darwin devShell.
        ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [
          inputs'.nixos-anywhere.packages.default
        ];
      name = "dots";
      DIRENV_LOG_FORMAT = "";
      shellHook = ''
        # prek chains a foreign hook as .legacy. Two stale kinds break it: git-lfs
        # shims (fail when git-lfs is missing) and Python pre-commit scripts
        # (fail with "installed in migration mode"). Drop them first; the guard
        # leaves prek's own hooks ("generated by prek:") alone.
        hooks_dir=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)/hooks
        for h in pre-commit pre-commit.legacy pre-push pre-push.legacy post-checkout post-commit post-merge; do
          if [ -f "$hooks_dir/$h" ] && grep -qE 'git[ -]lfs|generated by pre-commit:' "$hooks_dir/$h"; then
            rm -f "$hooks_dir/$h"
            echo "removed stale git-lfs/pre-commit hook: $hooks_dir/$h"
          fi
        done

        ${config.pre-commit.installationScript}
        # prek records its store path in the hook command, so every nixpkgs bump
        # drifts .git/config; call prek from PATH (home/packages.nix) instead.
        for t in pre-commit pre-push; do
          if git config --get "hook.prek-managed-$t.command" >/dev/null 2>&1; then
            git config "hook.prek-managed-$t.command" "exec prek hook-impl --hook-type=$t --config=.pre-commit-config.yaml --"
          fi
        done

        # Enhanced environment setup
        export EDITOR=nvim
        export DEVELOPMENT_MODE=true

        # Fish-compatible aliases and functions
        if command -v fish >/dev/null 2>&1; then
          fish -c "
            alias nix-agent='agent-helper.sh'
            alias nbuild='nom build'
            function dev-stats
              tokei
              echo
              git log --oneline | wc -l | xargs echo 'Total commits:'
            end
            funcsave dev-stats
          "
        else
          # Fallback for other shells
          alias nix-agent="agent-helper.sh"
          alias nbuild="nom build"
        fi

        echo "🚀 NixOS Development Environment Ready!"
        echo "📊 Project stats: 'dev-stats'"
      '';
    };

    # configure treefmt
    treefmt = {
      projectRootFile = "flake.nix";

      programs = {
        alejandra.enable = true;
        ruff.enable = true;
        statix.enable = true;
        deadnix = {
          enable = true;
          # NixOS/HM modules destructure `{ config, lib, pkgs, ... }:`, so keep
          # those pattern names: without this deadnix rewrites the signatures.
          no-lambda-pattern-names = true;
        };
        shellcheck.enable = true;
        shfmt = {
          enable = true;
          indent_size = 2;
        };
        prettier = {
          enable = true;
          # Markdown, JS and TS are left to their own tools; JSON is in scope
          # here (the old hook's `(.js|…)` regex skipped it by accident).
          # `home/nvim/` is owned by the unmerged #778 branch (vendored LazyVim
          # JSON), and a generated npm lockfile feeds `fetchNpmDeps`, whose
          # pinned `npmDepsHash` is whitespace-sensitive.
          # pins.json is machine-written by scripts/update-bot in json.dumps form;
          # reformatting it would fail the next round's treefmt check.
          excludes = ["pins.json" "*.md" "*.js" "*.ts" "home/nvim/**" "**/package-lock.json"];
        };
      };
    };
  };
}

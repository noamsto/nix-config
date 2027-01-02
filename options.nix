{
  config,
  lib,
  pkgs,
  ...
}: {
  imports = [
    (lib.mkRemovedOptionModule ["nix-config" "desktop" "monitors" "configFile"] "hyprdynamicmonitors was replaced by hyprmoncfg. Set nix-config.desktop.monitors.internal (the built-in panel's make/model/serial, as `hyprmoncfg monitors` prints them) and put docked layouts in nix-config.desktop.monitors.profiles (bodies of ~/.config/hyprmoncfg/profiles/<name>.json, e.g. from `hyprmoncfg save`).")
  ];
  options = {
    desktop = {
      mode = lib.mkOption {
        type = lib.types.enum ["none" "hyprland"];
        default = "none";
        description = "Desktop mode";
      };
      isEnabled = lib.mkOption {
        type = lib.types.bool;
        default = config.desktop.mode != "none";
        readOnly = true;
      };
      isHyprland = lib.mkOption {
        type = lib.types.bool;
        default = config.desktop.mode == "hyprland";
        readOnly = true;
      };
    };
    # Deliberately NOT a `desktop.mode` value. `desktop.mode` governs whether
    # *this user* gets a desktop and drives the `home/desktop` import in
    # home/profile.nix; the console session runs as a separate account, so none of
    # that should change. Orthogonal axis, not a fourth enum member.
    steamConsole = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Run Steam Gaming Mode (Jovian) as a dedicated console user.";
      };
      user = lib.mkOption {
        type = lib.types.str;
        default = "steam";
        description = ''
          Unprivileged account the console session runs as. Deliberately not
          `username`: autologin means whoever holds the TV remote is logged in,
          and that must not be the account with SSH keys, sudo and agent access.
        '';
      };
      start = lib.mkOption {
        type = lib.types.enum ["boot" "manual" "controller"];
        default = "boot";
        description = ''
          How Gaming Mode's display manager gets started:
          - `boot`: started at boot, as usual.
          - `manual`: installed but not booted; start it from the couch or
            over ssh with `systemctl start display-manager`.
          - `controller`: like `manual`, plus a controller Home-button press
            starts it, and Steam's own idle sleep or the TV going off stops
            it. Never stops while a game is running.
        '';
      };
    };
    machine = {
      type = lib.mkOption {
        type = lib.types.enum ["server" "desktop" "laptop"];
        default = "server";
        description = "Machine type";
      };
      isLaptop = lib.mkOption {
        type = lib.types.bool;
        default = config.machine.type == "laptop";
        readOnly = true;
      };
      isPC = lib.mkOption {
        type = lib.types.bool;
        default = config.machine.type == "laptop" || config.machine.type == "desktop";
        readOnly = true;
      };
      serverMode = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Run this host as an always-on headless server: logind ignores the
          lid and idle suspend is dropped, so SSH/tmux sessions survive a
          closed lid. Thermal emergency suspend stays active.
          Flip back to false to restore normal laptop power behavior.
        '';
      };
    };
    agentDashboard = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Run houston and `hookyard serve` as user services and register them on `services.localProxy`. On macOS only houston runs, as a launchd agent; `hookyard serve` and the proxy are Linux-only.";
      };
      peers = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = {};
        description = ''
          Peer houstons to mirror, name to URL, passed as `-peer NAME=URL`.
          Names match `^[a-z0-9][a-z0-9-]{0,62}$` and are not `local`; plain
          `http` is accepted only for loopback, Tailscale addresses and
          `.ts.net` names. houston validates both at startup. One list can be
          deployed to every host: a peer that is this host is refused as `self`.
        '';
      };
      tokenFile = lib.mkOption {
        type = lib.types.nullOr (lib.types.strMatching "^/.*");
        default = null;
        description = ''
          Absolute path of the token shared by every houston. Used as each
          peer's `-peer-token-file` and symlinked to houston's own API token,
          replacing a generated one. A string, so the secret stays out of the
          Nix store. While the file is missing or empty houston does not start.
          houston reads its own token only at startup, so rotating this file
          needs a houston restart on every host.
        '';
      };
      geminiKeyFile = lib.mkOption {
        type = lib.types.nullOr (lib.types.strMatching "^/.*");
        default = config.nix-config.voxtype.gemini.keyFile;
        defaultText = lib.literalExpression "config.nix-config.voxtype.gemini.keyFile";
        description = ''
          Absolute path of a file holding the Gemini API key, passed to
          houston as `-gemini-key-file`. A string, not a path, so the key
          stays out of the Nix store and out of the service environment.
          Null omits the flag. Defaults to the voxtype Gemini key.
        '';
      };
      listenAddress = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = ''
          HOST:PORT passed as `-addr`; null keeps houston's 127.0.0.1:9090.
          houston hands its API token to any client that reaches this address
          with a Host it allows, its own Tailscale addresses included. A
          non-loopback bind therefore makes network reach the only gate, and
          with a shared `tokenFile` that client can use every peer: restrict
          the port, for example with Tailscale ACLs. Prefer a tailnet address
          to a wildcard: a wildcard can start before the tailnet is up, and
          houston reads its own allowed Host names only at startup. On a host
          using `services.localProxy`, which proxies to 127.0.0.1:9090, it
          must still listen there.
        '';
      };
      extraHostnames = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [];
        example = ["houston.home.stole.ro"];
        description = ''
          Extra names passed to houston as repeated `-hostname`. Use for a name
          houston cannot derive itself, such as a reverse-proxy vhost. Empty
          keeps today's flags.
        '';
      };
    };
    username = lib.mkOption {
      type = lib.types.str;
      default = "user";
    };
    user-full-name = lib.mkOption {
      type = lib.types.str;
      default = "Example User";
    };
    email = lib.mkOption {
      type = lib.types.str;
      default = "user@example.com";
    };
    hostname = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
    };
    laptop-scale = lib.mkOption {
      type = lib.types.str;
      default = "1.25";
      description = "Laptop display scale";
    };
    flakePath = lib.mkOption {
      type = lib.types.str;
      default =
        if pkgs.stdenv.hostPlatform.isDarwin
        then "/Users/${config.username}/nix-config"
        else "/home/${config.username}/nix-config";
    };
    nix-config = {
      checkoutPath = lib.mkOption {
        type = lib.types.str;
        default =
          if pkgs.stdenv.hostPlatform.isDarwin
          then "/Users/${config.username}/nix-config"
          else "/home/${config.username}/nix-config";
        defaultText = lib.literalExpression ''"/home/''${config.username}/nix-config" ("/Users/..." on Darwin)'';
        description = ''
          Absolute path of the working copy of this repo. Home Manager modules
          link files out of it (Claude Code settings, commands and skills, pi,
          Cursor and Amp shared instructions, the Harper dictionary) so edits
          apply without a rebuild. Set it when the checkout is not at the
          default; a missing directory makes activation print a warning.
        '';
      };
      ai = {
        localServer.enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether this host runs the local model server: pi defaults to it, and the remote client CLI for it is not installed.";
        };
        lemonade.enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = ''
            Darwin only: run the Lemonade local-LLM server (`lemond`) as a user
            launchd agent on localhost:13305, with idle models evicted after
            their idle timeout. Installs the `lemonade` CLI too. It only runs
            the server: pi defaulting to it and the remote client CLI being
            dropped stay on `localServer.enable`.
          '';
        };
        dispatcher.localModels = lib.mkOption {
          type = lib.types.attrs;
          default = {};
          description = "Local model definitions passed verbatim to programs.dispatcher.localModels.";
        };
        pi.modelsFile = lib.mkOption {
          type = lib.types.nullOr lib.types.path;
          default = null;
          description = "File linked as ~/.pi/agent/models.json; null links nothing.";
        };
        openrouter.keyFile = lib.mkOption {
          type = lib.types.nullOr (lib.types.strMatching "/.*");
          default = null;
          description = "Absolute path to a file holding only the OpenRouter API key, readable by the user. Set, the dispatcher reads the key from it and pi's auth.json gets an openrouter entry that runs cat on it; null changes nothing. A string, not a path, so the key never lands in the Nix store.";
        };
        anthropic.adminKeyFile = lib.mkOption {
          type = lib.types.nullOr (lib.types.strMatching "/.*");
          default = null;
          description = "Absolute path to a file whose first line is an Anthropic Admin API key, readable by the user. Set, the dispatcher's budget refresh reads org-wide spend from Anthropic's cost report; null changes nothing. A string, not a path, so the key never lands in the Nix store.";
        };
        claudeCode.autoModeAllow = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [];
          description = "Extra Claude Code auto-mode allow rules for this host, added to the --settings overlay after \"$defaults\"; empty adds nothing.";
        };
      };
      deploy.agentTrigger = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to install the root-run deploy units that `user` may start without a password (on NixOS systemd units plus a polkit rule; on darwin two launchd daemons plus a sudo rule for their `launchctl kickstart`). The user can trigger a deploy but never choose what deploys: the flake ref and host are fixed by these options.";
        };
        flake = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Remote flake ref the deploy unit builds, e.g. `github:owner/repo`. Must be a remote ref (`github:`, `git+https://` or `git+ssh://`) with no query or fragment, so the build never reads a local path the triggering user could write; required when enabled.";
        };
        host = lib.mkOption {
          type = lib.types.str;
          default =
            if config.networking.hostName == null
            then ""
            else config.networking.hostName;
          defaultText = lib.literalExpression ''config.networking.hostName ("" when null, on darwin)'';
          description = "NixOS or darwin configuration attribute (`nixosConfigurations`/`darwinConfigurations`) the deploy switches to, fixed here so the triggering user cannot pick another host.";
        };
        user = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "On NixOS the user polkit lets start the units; on darwin the user sudo lets run the two `launchctl kickstart` triggers without a password (normally the owner). Required when enabled. On NixOS it must not be a Nix trusted user, since a trusted Nix user can poison the store that the deploy builds from.";
        };
      };
      terminal = {
        kittyBidi.enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Use the noamsto/kitty gpu fork (bidi support) as the system `kitty` instead of stock kitty, with `KITTY_BIDI=1` set. Linux hosts with a desktop, and darwin, where the host installs the fork's kitty.app itself; ignored elsewhere. Kitty lays out only the shells that run outside tmux; inside tmux the panes are laid out by tmux.";
        };
        bidiShell.enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Make fish send the terminal bidi mode (`CSI 8 h`, `CSI ? 2501 h`) on every prompt inside tmux, so that tmux lays that pane out itself (tmux-og's FriBidi layout, pane option `bidi-layout app`) while keeping the terminal in bidi explicit mode. That per-prompt send is also the pane's BDSM signal, which tmux-og's remote bridge replays onto a mirror pane, so the local tmux lays the mirror out. Installs nothing, adds no prompt marks, needs no desktop. Accepted trade-off: inside tmux a Hebrew-first prompt line is no longer its own RTL isolate. Implied by `kittyBidi.enable` wherever that applies.";
        };
        remoteHosts = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [];
          description = "SSH aliases the tmux session picker bridges into.";
        };
        tailscale.loginAccount = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Tailnet login account the `tsp` abbreviation switches to; null leaves `tsp` out.";
        };
        lockCommit.watchedInputs = lib.mkOption {
          type = lib.types.listOf (lib.types.submodule {
            options = {
              input = lib.mkOption {
                type = lib.types.strMatching "[A-Za-z0-9_-]+";
                description = "Root flake input name.";
              };
              glob = lib.mkOption {
                type = lib.types.strMatching "[A-Za-z0-9_.*/-]+";
                description = "git pathspec of the files to name, e.g. \"*.age\".";
              };
            };
          });
          default = [];
          description = "Flake inputs whose bumps lock-commit summarises by the changed files matching `glob`; each must be a git input it can fetch. A lone bump of a watched input is committed as chore(secrets): ….";
        };
      };
      desktop = {
        easyeffects.preset = lib.mkOption {
          type = lib.types.nullOr (lib.types.enum ["thinkpad-p14s-g4-linux" "thinkpad-p14s-g5-linux"]);
          default = null;
          description = "Bundled ThinkPad EasyEffects preset set to install; null installs none.";
        };
        dataMount = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether this host mounts ~/Data, which adds a GTK bookmark for it.";
        };
        avatar = lib.mkOption {
          type = lib.types.nullOr lib.types.path;
          default = null;
          description = "Image linked as ~/.face; null links nothing.";
        };
        monitors = {
          internal = lib.mkOption {
            type = lib.types.nullOr (lib.types.submodule {
              options = {
                make = lib.mkOption {
                  type = lib.types.str;
                  description = "Panel make, as `hyprmoncfg monitors` prints it.";
                };
                model = lib.mkOption {
                  type = lib.types.str;
                  description = "Panel model, as `hyprmoncfg monitors` prints it.";
                };
                serial = lib.mkOption {
                  type = lib.types.str;
                  default = "";
                  description = "Panel serial, as `hyprmoncfg monitors` prints it; empty when it reports none.";
                };
              };
            });
            default = null;
            description = ''
              Hardware identity of the built-in panel. On laptops it generates
              the `laptop` hyprmoncfg profile (panel at laptop-scale, workspaces
              1-9). Null generates none: hyprmoncfg matches by hardware identity
              only, so no host-agnostic default is possible.
            '';
          };
          profiles = lib.mkOption {
            type = lib.types.attrsOf (pkgs.formats.json {}).type;
            default = {};
            description = ''
              Extra hyprmoncfg profiles by name, each the body of
              `~/.config/hyprmoncfg/profiles/<name>.json`. `name` defaults to the
              attribute name and `exec` to the Xft.dpi post-apply hook. An entry
              named `laptop` replaces the generated one.
            '';
            example = lib.literalExpression ''
              let
                output = key: serial: x: {
                  inherit key serial x;
                  make = "Samsung";
                  model = "LS27A600U";
                  mode = "2560x1440@60";
                  width = 2560;
                  height = 1440;
                  refresh = 60;
                  y = 0;
                  scale = 1.0;
                  enabled = true;
                  transform = 0;
                };
                rule = workspace: output_key: default: {
                  inherit workspace output_key default;
                };
              in {
                docked-home = {
                  outputs = [
                    (output "left" "SERIAL-L" 0)
                    (output "right" "SERIAL-R" 2560)
                    {
                      key = "laptop";
                      make = "Example";
                      model = "EXAMPLE-PANEL";
                      serial = "";
                      x = 5120;
                      y = 0;
                      scale = 1.25;
                      enabled = true;
                      width = 0;
                      height = 0;
                      refresh = 0;
                    }
                  ];
                  workspaces = {
                    enabled = true;
                    strategy = "manual";
                    monitor_order = ["right" "left" "laptop"];
                    rules =
                      map (ws: rule (toString ws) "left" (ws == 1)) (lib.range 1 4)
                      ++ map (ws: rule (toString ws) "right" (ws == 5)) (lib.range 5 8)
                      ++ [(rule "9" "laptop" false)];
                  };
                };
              }
            '';
          };
        };
      };
      tern.remote.enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Run Tern's per-user remote service, so the user's paired devices can
          open its sessions over Tailscale: no relay, no public address lookup,
          no router port mapping. Anyone who logs in to it gets a shell as the
          user. Works with `desktop.mode = "none"`, where it also installs
          Node.js and seeds the shell and agent settings Tern's agent chats
          need.

          Login is by key only, from Tern's own `authorized_keys`
          (`~/.config/tern`, on macOS `~/Library/Application Support/Tern`),
          which `tern remote pair` appends to; keys there do not grant SSH
          login, and keys in `~/.ssh/authorized_keys` do not work here.

          It runs with nobody signed in, from boot: on macOS through a boot
          daemon Home Manager adds, on NixOS where the user lingers, which
          `nixosModules.core` sets.

          On NixOS it listens on UDP 8376 of every address, so that both the
          IPv4 and IPv6 tailnet addresses answer, and the firewall refuses the
          port on every interface but Tailscale's: stopping the firewall exposes
          it.

          On macOS there is no firewall rule, so it listens on the tailnet IPv4
          address only, once there is one. Packets to the Mac's other addresses
          do not reach it, but nothing checks which interface a packet for the
          tailnet address came in on, so a device on the same LAN may reach the
          login. The key is then the only barrier, as it is for every tailnet
          peer the ACLs let through.

          Needs the full Home Manager profile (`homeModules.default`), on
          x86_64-linux or aarch64-darwin. On macOS it runs
          `/Applications/Tern.app`, so the host also declares the
          `stencil-tern` Homebrew cask.
        '';
      };
      wallpapers = {
        default = lib.mkOption {
          type = lib.types.path;
          default = pkgs.nixos-artwork.wallpapers.nineish.gnomeFilePath;
          defaultText = lib.literalExpression "pkgs.nixos-artwork.wallpapers.nineish.gnomeFilePath";
          description = "Image used by hyprpaper.";
        };
        directory = lib.mkOption {
          type = lib.types.nullOr lib.types.path;
          default = null;
          description = "Directory of images linked as ~/Pictures/Wallpapers for the Noctalia shuffle; null links nothing.";
        };
      };
      voxtype.gemini = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether voxtype transcribes through Gemini Transcribe (via a local adapter) instead of the local Parakeet model. Takes effect only once keyFile is set too.";
        };
        keyFile = lib.mkOption {
          type = lib.types.nullOr (lib.types.strMatching "/.*");
          default = null;
          description = "Absolute path to a file holding only the Gemini API key, readable by the user. A string, not a path, so the key never lands in the Nix store. Null leaves Gemini transcription inactive.";
        };
        port = lib.mkOption {
          type = lib.types.port;
          default = 8923;
          description = "Loopback port the adapter listens on.";
        };
        model = lib.mkOption {
          type = lib.types.str;
          default = "gemini-3.5-transcribe";
          description = "Gemini transcription model the adapter calls.";
        };
        vocabulary = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = ["nix" "tmux" "Hyprland" "voxtype" "dispatcher" "worktree" "sops" "pi" "Claude" "Codex" "GitHub" "PR" "sage" "atlas" "nova" "ember" "reef" "iris" "amber" "coral" "moss" "slate" "rust" "plum" "lime" "rose" "sky" "onyx" "pine" "lagoon" "indigo" "fern" "bronze" "violet" "khaki" "ash" "brick" "mauve" "tan" "crimson" "fuchsia" "blush" "orchid" "cobalt" "crew" "roster" "reap" "nudge" "ledger" "worker" "dispatch" "tmux-og" "forged" "prdash" "hookyard" "aeye" "remux" "nix-config" "Sonnet" "Opus" "Haiku" "Fable" "Qwen" "Kimi" "Grok" "Cursor" "OpenRouter" "Gemini" "Parakeet" "lemonade" "kitty" "bidi" "worktrunk" "flake" "NixOS" "Home-Manager" "bats" "shellcheck" "golangci-lint"];
          description = "Custom vocabulary sent with each request, so jargon is spelled right. Only this list reaches Gemini: voxtype's own vocabulary and profile prompt are not forwarded.";
        };
        languageCodes = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = ["he-IL" "en-US"];
          description = "Language codes the audio may contain.";
        };
        smartTranscription = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether Gemini applies smart transcription, which removes disfluencies and applies spoken voice edits such as self-corrections. Off keeps the verbatim transcript.";
        };
        silenceTrim = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Whether the adapter shortens long silences before sending audio to Gemini, which bills per second of audio.";
          };
          maxSilenceMs = lib.mkOption {
            type = lib.types.ints.positive;
            default = 300;
            description = "Silences longer than this many milliseconds are shortened to it before the audio is sent to Gemini.";
          };
          paddingMs = lib.mkOption {
            type = lib.types.ints.unsigned;
            default = 200;
            description = "Milliseconds of silence kept around speech at the start and end of a clip.";
          };
        };
        phrase = {
          pauseSecs = lib.mkOption {
            type = lib.types.numbers.positive;
            default = 0.9;
            description = "sherpa-dictate's Gemini phrase mode cuts a phrase at pauses of at least this many seconds.";
          };
          minSecs = lib.mkOption {
            type = lib.types.numbers.nonnegative;
            default = 1.5;
            description = "Phrases shorter than this many seconds are merged into the next one.";
          };
          holdSecs = lib.mkOption {
            type = lib.types.numbers.nonnegative;
            default = 2.0;
            description = "A phrase shorter than minSecs waits this many seconds after it ends, counting silence only, for more speech to merge with.";
          };
          preRollSecs = lib.mkOption {
            type = lib.types.numbers.nonnegative;
            default = 0.2;
            description = "Seconds of audio kept before each detected phrase so the first word is not clipped.";
          };
        };
      };
      voxtype.submit = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Whether ending a dictation with one of the trigger phrases removes it and presses Enter after typing. Applies to batch dictation only: voxtype skips post-processing while streaming. Do not combine it with file output or meeting mode: they run the trigger but never press Enter, and the next dictation or cancel within 20 seconds would. Enter is also sent when typing fell back to the clipboard.";
        };
        phrases = lib.mkOption {
          type = lib.types.listOf (lib.types.strMatching "[^].\\[()*+?{}|^$]+");
          default = ["send send" "שלח שלח"];
          description = ''
            Trigger phrases, matched case-insensitively at the very end of an utterance, ignoring trailing punctuation. Words may be separated by spaces, commas, semicolons or hyphens, not by a full stop, so a single "send" and "please send. Send." never submit. Pick doubled or otherwise rare words; regex characters are not allowed.
            Gemini smart transcription (voxtype.gemini.smartTranscription) may collapse a doubled word, so keep it off (the default) for the default phrases to match.
          '';
        };
      };
      hardware.thinkpad.enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether to apply the shared ThinkPad boot and hardware settings in nixos/hardware/thinkpad-common.nix.";
      };
      rpi = {
        board = lib.mkOption {
          type = lib.types.enum ["rpi4"];
          description = "Raspberry Pi board nixosModules.rpi targets. No default: the host must say which board it is.";
        };
        sshAuthorizedKeys = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          description = "SSH public keys allowed to log in as `username` on a Raspberry Pi host. No default: sshd is key-only, so an empty list locks the host out.";
        };
      };
      user.hashedPasswordFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "File holding the user's hashed password, read at activation; null sets none.";
      };
      nix.accessTokensFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "nix.conf fragment carrying `access-tokens`, `!include`d into the Nix configuration; null includes nothing (on darwin, null keeps the hand-written ~/.config/nix/access-tokens.conf).";
      };
      shell.hostEnvFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "KEY=value file that interactive fish exports when it exists; null skips it.";
      };
      ssh.onePasswordAgent = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Route SSH and git commit signing through the 1Password SSH agent, so no private key sits on disk. Needs the 1Password app (on NixOS, nixos/desktop/1password).";
        };
        publicKey = lib.mkOption {
          type = lib.types.str;
          description = "Public key (`ssh-ed25519 AAAA…`) 1Password serves for GitHub: written to ~/.ssh/1password.pub as github.com's IdentityFile, and git's default signing key.";
        };
        keys = lib.mkOption {
          type = lib.types.listOf (lib.types.submodule {
            options = lib.genAttrs ["item" "vault" "account"] (_:
              lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
              });
          });
          default = [];
          description = "`[[ssh-keys]]` entries of ~/.config/1Password/ssh/agent.toml, each selecting by item, vault and/or account. [] writes no file, so 1Password offers every key in the Personal and Private vaults.";
        };
      };
      ssh.githubKey = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "~/.ssh/id_ed25519_github";
        description = "Path of an on-disk, passphrase-less private key with its `.pub` beside it, generated by hand on the host and never managed by Nix. github.com authenticates with it directly (IdentityAgent none) and git signs commits with it via ssh-keygen, so git never asks the 1Password agent, which stays the identity agent for other hosts; protection is disk encryption. Meant for hosts that run agents unattended or are driven over SSH; register the key in GitHub as both an authentication and a signing key, and add it to nix-config.git.allowedSigners so local verification accepts its signatures. null keeps GitHub on the 1Password agent (or ~/.ssh/id_ed25519).";
      };
      git = {
        signingKey = lib.mkOption {
          type = lib.types.str;
          default =
            if config.nix-config.ssh.githubKey != null
            then "${config.nix-config.ssh.githubKey}.pub"
            else if config.nix-config.ssh.onePasswordAgent.enable
            then "key::${config.nix-config.ssh.onePasswordAgent.publicKey}"
            else "~/.ssh/id_ed25519.pub";
          defaultText = lib.literalExpression ''"''${nix-config.ssh.githubKey}.pub" when githubKey is set, else "key::''${nix-config.ssh.onePasswordAgent.publicKey}" with the 1Password agent, else "~/.ssh/id_ed25519.pub"'';
          description = "git's `user.signingkey` for ssh signing: a public key path, or `key::` followed by a public key literal.";
        };
        allowedSigners = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [];
          description = "Lines of ~/.config/git/allowed_signers, each `<principal> <public key>`.";
        };
      };
    };
  };
}

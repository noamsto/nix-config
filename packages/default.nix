{
  lib,
  inputs,
  ...
}: {
  perSystem = {pkgs, ...}: let
    piExtensions = pkgs.callPackage ./pi-extensions {};
    pi-bolt = pkgs.callPackage ./pi-bolt {};
    silero-vad = pkgs.callPackage ./silero-vad.nix {};

    # Every `-e` path a `pi` wrapper launch can pass (home/ai/pi), by name; the
    # wrapper reads them back from pi-bolt-compiled.compiledExtensionPaths so
    # the compiled paths and the launch paths are one set of strings. Pi-Bolt
    # uses a compiled copy only for an exact path match.
    # aeye's pi adapter is a self-contained hookyard "build mode" package: its
    # own router covers session_start, resume backfill, post_tool capture and
    # /aeye, and it never touches the yard state ../home/ai/hookyard writes.
    aeyeTree =
      (import ../home/ai/hookyard/aeye.nix {
        inherit pkgs;
        aeye = inputs.tmux-og.inputs.aeye;
      }).tree;
    # dispatch bakes its adapters/pi as a store path named `pi` (its flake.nix
    # substitutes @piDir@ with ${./adapters/pi}); builtins.path with that name
    # yields the identical path, and workers get
    # `-e $PI_DIR/extensions/subagent/index.ts` from it.
    dispatcherPi = builtins.path {
      path = "${inputs.dispatcher}/adapters/pi";
      name = "pi";
    };
    piBoltExtensions = {
      pi-lens = "${piExtensions.pi-lens}/lib/node_modules/pi-lens";
      pi-vim = "${piExtensions.pi-vim}/lib/node_modules/pi-vim";
      pi-web-access = "${piExtensions.pi-web-access}/lib/node_modules/pi-web-access";
      rpiv-todo = "${piExtensions.rpiv-todo}/lib/node_modules/@juicesharp/rpiv-todo";
      aeye = "${aeyeTree}/adapters/pi";
      subagent = "${pkgs.pi}/libexec/pi/examples/extensions/subagent/index.ts";
      # Compiled in whether or not a host enables agentDashboard.
      houston = "${inputs.houston}/contrib/pi-mod/houston.ts";
      dispatcher-subagent = "${dispatcherPi}/extensions/subagent/index.ts";
      # Passed with it on the dispatcher orchestrator's own pi launch.
      dispatcher-crew-lane = "${dispatcherPi}/extensions/crew-lane/index.ts";
    };
    voxtype-gemini = pkgs.callPackage ./voxtype-gemini {inherit silero-vad;};
  in {
    # linear-cli ships prebuilt binaries for both linux and darwin, and the pi
    # extensions are portable npm packages, and kitty-bidi builds a kitty.app on
    # darwin, so these live outside the Linux-only
    # guard below and build on every system.
    #
    # The rest are Linux-only (claude-squad, …). Guarding them keeps
    # `packages.aarch64-darwin` from trying to build them on macOS.
    packages =
      {
        deja-vu = pkgs.callPackage ./deja-vu.nix {};
        gh-repo-defaults = pkgs.callPackage ./gh-repo-defaults {};
        heebo-sans-hebrew = pkgs.callPackage ./heebo-sans-hebrew.nix {};
        linear-cli = pkgs.callPackage ./linear-cli.nix {};
        kitty-bidi = pkgs.callPackage ./kitty-bidi {};
        kitty-bidi-unwrapped = (pkgs.callPackage ./kitty-bidi {}).unwrapped;
        lock-commit = pkgs.callPackage ./lock-commit.nix {};
        inherit pi-bolt;
        inherit (piExtensions) pi-lens pi-vim pi-web-access rpiv-todo;
        pi-bolt-compiled = pkgs.callPackage ./pi-bolt/compiled.nix {
          inherit pi-bolt;
          extensions = lib.attrValues piBoltExtensions;
          named = piBoltExtensions;
        };
      }
      // lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
        lemonade-macos = pkgs.callPackage ./lemonade-macos.nix {};
        ytm-rs-macos = pkgs.callPackage ./ytm-rs-macos.nix {};
      }
      // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
        claude-squad = pkgs.callPackage ./claude-squad {};
        halo-wlan0-suspend-repro = pkgs.callPackage ./halo-wlan0-suspend-repro {};
        sherpa-dictate = pkgs.callPackage ./sherpa-dictate {inherit silero-vad voxtype-gemini;};
        inherit voxtype-gemini;
        inherit (pkgs) ytm-rs;
      }
      # AirConnect ships an x86_64-linux-only derivation here and Tern has no
      # aarch64-linux one (meta.platforms), so evaluating them elsewhere fails.
      // lib.optionalAttrs (pkgs.stdenv.hostPlatform.system == "x86_64-linux") {
        airconnect = pkgs.callPackage ./airconnect.nix {};
      }
      // lib.optionalAttrs (lib.elem pkgs.stdenv.hostPlatform.system ["x86_64-linux" "aarch64-darwin"]) {
        tern = pkgs.callPackage ./tern.nix {};
      };
  };
}

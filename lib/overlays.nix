# Reusable overlays for both NixOS and standalone Home Manager
inputs: [
  # First on purpose: later overlays customize via `prev`, so they wrap the
  # fallback package. An empty pins list never forces the fallback input.
  # The pin ignores `prev`, so a pinned attr also drops any customization from
  # overlays applied before this list (e.g. another module's `nixpkgs.overlays`
  # entry), and a later overlay that sets the attr outright (llm-agents,
  # mcp-servers-nix, ...) overrides the pin.
  (final: _prev: let
    inherit (builtins.fromJSON (builtins.readFile ../pins.json)) pins;
    fallback = import inputs.nixpkgs-fallback {
      inherit (final.stdenv.hostPlatform) system;
      config.allowUnfree = true;
    };
    pinned = p:
      if builtins.match ".*[.].*" p.attr != null
      then throw "pins.json: '${p.attr}' is nested; only top-level attrs can be pinned"
      else if !(fallback ? ${p.attr})
      then throw "pins.json: '${p.attr}' is missing from nixpkgs-fallback"
      else fallback.${p.attr};
  in
    builtins.listToAttrs (map (p: {
        name = p.attr;
        value = pinned p;
      })
      pins))

  (final: _: {
    stable = import inputs.nixpkgs-stable {
      inherit (final.stdenv.hostPlatform) system;
      config.allowUnfree = true;
    };
    inherit (import inputs.nixpkgs-bambu {
      inherit (final.stdenv.hostPlatform) system;
      config.allowUnfree = true;
    }) bambu-studio;
  })

  (final: _: {
    wtc = inputs.wtc.packages.${final.stdenv.hostPlatform.system}.default;
    zr = inputs.zr.packages.${final.stdenv.hostPlatform.system}.default;
    argonaut = inputs.argonaut.packages.${final.stdenv.hostPlatform.system}.default;
  })

  # Upstream's flake only exposes Linux packages, so indexing it by a darwin
  # system would fail; macOS repackages the release zip instead.
  # Upstream's package doesn't include SQLite in its build inputs, so the Linux link fails without it.
  (final: _: {
    ytm-rs =
      if final.stdenv.hostPlatform.isLinux
      then
        inputs.ytm-rs.packages.${final.stdenv.hostPlatform.system}.ytm-rs.overrideAttrs (old: {
          buildInputs = (old.buildInputs or []) ++ [final.sqlite];
          nativeBuildInputs = (old.nativeBuildInputs or []) ++ [final.pkg-config];
          # The test resolves a hostname, which the Nix sandbox cannot.
          checkFlags = (old.checkFlags or []) ++ ["--skip=sources::tests::the_proxys_own_name_may_lead_home"];
        })
      else final.callPackage ../packages/ytm-rs-macos.nix {};
  })

  # AMD's Lemonade server for macOS (the nixpkgs `lemonade` is another program).
  (final: _: {
    lemonade-macos = final.callPackage ../packages/lemonade-macos.nix {};
  })

  (final: _prev: {
    inherit (inputs.llm-agents.packages.${final.stdenv.hostPlatform.system}) antigravity-cli claude-code cursor-agent pi;
  })

  inputs.mcp-servers-nix.overlays.default

  # Firefox add-ons built through *this* repo's pkgs, so `allowUnfree` applies
  # (the flake's own `packages` output can't see it — 1Password is unfree).
  inputs.firefox-addons.overlays.default

  # Provides `claude-desktop` and `claude-desktop-fhs` (FHS variant for MCP)
  inputs.claude-desktop.overlays.default

  (_final: prev: {
    # rocmSupport pulls rocm-smi (Linux-only). Keep the GPU-enabled btop on
    # Linux; leave btop untouched on darwin.
    btop =
      if prev.stdenv.hostPlatform.isLinux
      then prev.btop.override {rocmSupport = true;}
      else prev.btop;
  })

  (_final: prev: {
    # catppuccin 2.5.0's build-time checks import its matplotlib extra (a
    # check-only optional-dep, never propagated to runtime), which crashes on
    # matplotlib 3.11 — it dropped the internal `matplotlib.style.core`. We only
    # consume the pygments extra, so skip the checks until catppuccin supports
    # matplotlib 3.11. Applied via pythonPackagesExtensions so python313.withPackages sees it.
    pythonPackagesExtensions =
      prev.pythonPackagesExtensions
      ++ [
        (_pyfinal: pyprev: {
          catppuccin = pyprev.catppuccin.overridePythonAttrs (_: {
            doCheck = false;
            dontUsePythonImportsCheck = true;
          });
        })
      ];
  })

  (_final: prev: {
    slack = prev.slack.overrideAttrs (old: {
      installPhase =
        (old.installPhase or "")
        + ''
          wrapProgram $out/bin/slack \
            --add-flags "--enable-features=VaapiVideoDecodeLinuxGL,VaapiVideoEncoder,VaapiIgnoreDriverChecks" \
            --add-flags "--enable-gpu-rasterization" \
            --add-flags "--enable-zero-copy" \
            --add-flags "--ignore-gpu-blocklist"
        '';
    });
  })

  # nixpkgs bumped python3Packages.zxing-cpp to 3.0.2; normcap 0.6.0 still
  # pins ==2.3.0 in pyproject.toml. Same relax pattern nixpkgs already uses
  # for jeepney/shiboken6 — drop once upstream loosens the pin / nixpkgs
  # adds this to pythonRelaxDeps.
  (_final: prev: {
    normcap = prev.normcap.overrideAttrs (old: {
      pythonRelaxDeps = (old.pythonRelaxDeps or []) ++ ["zxing-cpp"];
    });
  })

  # Pins an unreleased fork commit (noamsto/tmux-fingers PR #2, OSC 8 hyperlink
  # hints). Drop once upstream releases it and nixpkgs picks it up.
  (final: prev: {
    tmuxPlugins =
      prev.tmuxPlugins
      // {
        fingers = final.callPackage ../packages/tmux-fingers {inherit (prev.tmuxPlugins) mkTmuxPlugin;};
      };
  })

  # sesh builds with Go 1.27 and rebuilds go-mockery with it for its preBuild,
  # but mockery 3.8.0 vendors golang.org/x/tools v0.49.0, which can't decode
  # Go 1.27.2 export data (v5 > 4), so both mockery's checks and sesh's mock
  # generation fail. sesh's go.mod only needs 1.26, so build both with 1.26.
  # Upstream PR vektra/mockery#1188 (fixes #1187) bumps x/tools to v0.51.0.
  # Drop once nixpkgs ships a mockery release carrying it.
  (_final: prev: {
    sesh = prev.sesh.override {buildGo127Module = prev.buildGo126Module;};
  })

  # typescript-language-server 6.0.2 moved from yarn to pnpm and shipped a
  # stale fetchPnpmDeps hash, so the whole darwin/hm build dies in the FOD's
  # fixupPhase with a hash mismatch. Upstream fixed the hash in ac7b1aaed03d
  # ("typescript-language-server: fix pnpm hash"), which nixos-unstable at
  # 7fd4004d has not picked up yet. The corrected FOD is already on
  # cache.nixos.org, so this only rewrites the hash. Drop once nixpkgs ships a
  # rev carrying the fix.
  (_final: prev: {
    typescript-language-server =
      if prev.typescript-language-server.version == "6.0.2"
      then
        prev.typescript-language-server.overrideAttrs (old: {
          pnpmDeps = old.pnpmDeps.overrideAttrs (_: {
            outputHash = "sha256-xR/EF60lVBsITKgH7wCM2wHM46PFQevD51KfCENSUH4=";
          });
        })
      else prev.typescript-language-server;
  })
]

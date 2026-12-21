# Standalone nix-darwin host

Minimal private host flake for a single Apple Silicon (`aarch64-darwin`) Mac
consuming [`github:noamsto/nix-config`](https://github.com/noamsto/nix-config).

## Bootstrap on a fresh Mac

1. Install Nix (for example [Determinate Nix](https://docs.determinate.systems/)).
2. Create a repository for this host and initialize it from the template:
   ```sh
   mkdir my-mac && cd my-mac
   git init
   nix flake init -t github:noamsto/nix-config#darwin-host
   ```
3. Replace every `CHANGEME` placeholder in `flake.nix` and `host.nix`:
   - Set `host` in `flake.nix` (it is passed into `host.nix` as `hostname`;
     matching `scutil --get LocalHostName` lets bare `nh darwin switch .`
     auto-select the host).
   - Set `username` and `email` in `host.nix`, and check `uid` against `id -u`
     on the target Mac.
   - Optionally set `flakePath` (controls `NH_FLAKE`) and
     `nix-config.checkoutPath` if you keep a local checkout of `nix-config`
     outside `/Users/<username>/nix-config`.
   - Stage the files so Nix sees them (`git add .`).
4. Run the first switch (before `darwin-rebuild` and `nh` are on `PATH`):
   ```sh
   sudo nix run --inputs-from . nix-darwin -- switch --flake .#<host> --option accept-flake-config true
   ```
   `--inputs-from .` pins `nix-darwin` to the flake's own lock, and
   `--option accept-flake-config true` lets the first build use the
   substituters in `flake.nix:nixConfig` before `determinateNix.customSettings`
   takes effect.
5. For every switch after bootstrap, use `nh` (or `just switch` outside tmux,
   since `just` runs under `sh` and bypasses the fish `nh` wrapper that hands
   off to Kitty for macOS app-data grants):
   ```sh
   nh darwin switch .
   ```

## Homebrew

GUI applications belong in `homebrew.casks` in `host.nix`; keep CLI tools in
Nix. The template installs stock kitty, which the macOS theme agent updates on
light/dark changes; any terminal works with tmux-og's bidi layout as long as its
own bidi reordering is off.

- `brew upgrade` still works by hand whenever you want to run it directly.
- Each switch also runs `brew bundle` and upgrades installed formulae and casks
  (`homebrew.onActivation.upgrade = true`).
- `homebrew.onActivation.cleanup = "none"` leaves packages installed manually
  or by MDM untouched.

## AI tooling

`darwinModules.home` imports `homeModules.default`, which enables `home/ai/`:

- **On by default:** `deja-vu` (through `home/ai/deja-vu`).
- **Off in this template:** `priors` (`priors.enable = false` in `host.nix`, as
  its import path is not ready yet) and `houston` (`agentDashboard.enable`
  defaults to `false`).
- **Individually switchable** (via `lib.mkForce false` under
  `home-manager.users.<username>` in `host.nix`):
  - `programs.claude-code.enable` (disables the Home Manager `claude-code`
    module; `home/ai/claude-code` still links `~/.claude/*`, registers its
    hookyard guards, and imports `mcp-profiles` and `session-archive`)
  - `programs.agent-smith.enable`
  - `programs.resolved.enable`
  - `programs.mcp.enable`
  - `programs.dispatcher.enable = lib.mkForce false` paired with
    `programs.dispatcher.agentBrowser.package = lib.mkForce null` (both are
    required because `home/ai/pi` checks `agentBrowser.package != null`;
    `home/ai/claude-code` still references `claudePluginDir`)
- **Cannot be turned off alone** without modifying `home/ai/` in `nix-config`:
  `agent-skills` (`home/ai/antigravity` reads
  `programs.agent-skills.targetBundlePaths.claude` unconditionally), `pi`,
  `cursor`, `antigravity`, `grok`, `deja-vu`, `forged`, and `hookyard` (an
  assertion requires its single install pass).

## Notes

- **Out-of-store links:** `home/ai/` and `home/nvim/` create out-of-store
  symlinks into `nix-config.checkoutPath` (default `/Users/<username>/nix-config`).
  Without a local clone of `nix-config` at that path, those links will dangle
  and activation will print a warning (`home/checkout-check.nix`).
- **Darwin Home Manager defaults:** `darwinModules.home` imports
  `home/darwin/default.nix`, which currently includes `aerospace`, `karabiner`,
  `chrome-claude`, `xcodebuildmcp`, `maccy`, and `ytm-rs` on Darwin.
- **Secrets:** This template ships no secrets backend (`sops-nix`, `.sops.yaml`,
  or secret files). Add one locally if needed and pass decrypted paths through
  `nix-config.*` options.

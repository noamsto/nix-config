# Standalone nix-darwin host

Minimal private host flake for a single Apple Silicon (`aarch64-darwin`) Mac
consuming [`github:noamsto/nix-config`](https://github.com/noamsto/nix-config).

It sets up only the basics, a themed terminal and a tiling window manager:

- **kitty** (stock, from Homebrew) with the Catppuccin theme, which follows the
  macOS light/dark appearance automatically
- **fish** as the login shell, with **starship** as the prompt
- **tmux-og** (tmux with the `§` key as prefix on Mac ISO keyboards)
- **nvim** (LazyVim, all plugins and language servers from Nix)
- **OmniWM** tiling window manager (Hyper = Option+Command chords)

Everything else in `nix-config` stays off until you opt in.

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
     `nix-config.checkoutPath` if you keep your clone of `nix-config`
     outside `/Users/<username>/nix-config` (see "Clone nix-config" below).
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
light/dark changes, and the `omniwm` cask (its config files come from
`nix-config.omniwm.enable` in `host.nix`).

- `brew upgrade` still works by hand whenever you want to run it directly.
- Each switch also runs `brew bundle` and upgrades installed formulae and casks
  (`homebrew.onActivation.upgrade = true`).
- `homebrew.onActivation.cleanup = "none"` leaves packages installed manually
  or by MDM untouched.

## Clone nix-config

nvim keeps its spell dictionary (`~/.config/harper-ls/dictionary.txt`) as an
out-of-store link into a local clone of `nix-config`, so words you add survive
switches. Clone it once at the default path (or set `nix-config.checkoutPath`):

```sh
git clone https://github.com/noamsto/nix-config ~/nix-config
```

Without the clone the link dangles and activation prints a warning.

## OmniWM

After the first switch, grant OmniWM Accessibility access and enable
"Displays have separate Spaces" (System Settings > Desktop & Dock), then log
out and back in. OmniWM saves its settings atomically, so each switch *copies*
`~/.config/omniwm/settings.luau` from Nix; changes made in its Settings window
last only until the next switch. To keep them, point
`nix-config.omniwm.settings` at your own file (and `nix-config.omniwm.init` for
scripted keybindings) in `host.nix`.

## Adding more later

Import one group at a time under `home-manager.users.<username>.imports` in
`host.nix`, for example
`home-manager.users.${config.username}.imports = [inputs.nix-config.homeModules.git];`.
Available groups:

| Group | Module | Notes |
| --- | --- | --- |
| AI tooling | `homeModules.ai` | Claude Code, agents, MCP; also set `priors.enable` as you need it |
| git | `homeModules.git` | Identity comes from `username`/`email` |
| ssh | `homeModules.ssh` | |
| everything else | `homeModules.default` | The full personal profile; replace `homeBasics` with `home` in `flake.nix` |

Other opt-in pieces in `nix-config` (direnv, aerospace, karabiner,
chrome-claude, lemonade, firefox, ipython, nix-tools) are part of the full
profile and are not exported separately yet.

## Secrets

This template ships no secrets backend (`sops-nix`, `.sops.yaml`, or secret
files). Add one locally if needed and pass decrypted paths through
`nix-config.*` options.

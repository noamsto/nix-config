{applyKeyed, ...}: {
  pkgs,
  config,
  lib,
  ...
}: let
  inherit (config.machine) isLaptop serverMode;
  lidAction =
    if isLaptop && !serverMode
    then "suspend"
    else "ignore";
in {
  imports = [
    ./networking.nix
    (applyKeyed ./nix.nix)
    ./locale.nix
    ./bootloader.nix
    ./pc.nix
    ./users.nix
    ./nice-looking-console.nix
    ./auto-upgrade.nix
    (applyKeyed ./priors.nix)
  ];

  users.defaultUserShell = pkgs.fish;

  programs = {
    fish.enable = true;
    dconf.enable = true;
    ssh = {
      startAgent = false; # Explicitly disable to avoid conflicts with GCR SSH agent
      systemd-ssh-proxy.enable = false; # Nix store ownership (nobody:nogroup) breaks OpenSSH strict permissions
    };
    nix-ld = {
      enable = true;
      libraries = with pkgs; [libgit2 sqlite];
    };

    nh = {
      enable = true;
      # weekly cleanup
      clean = {
        enable = true;
        extraArgs = "--keep-since 14d";
      };
      flake = config.flakePath;
    };
  };

  security.polkit.enable = true;

  # NixOS creates pre-sleep.service even when powerDownCommands is empty,
  # causing "Service has no ExecStart" warnings on every suspend
  powerManagement.powerDownCommands = "true";

  # Workaround for Claude Code sandbox TMPDIR bug (#29329):
  # Sandbox sets TMPDIR=/tmp/claude but only creates /tmp/claude-{UID}.
  # Symlink bridges the gap so tools find a writable temp dir. The target is
  # created here first, owned by the user, so no other local user can claim
  # the path before the symlink points at it.
  systemd.tmpfiles.rules = let
    user = config.users.users.${config.username};
    target = "/tmp/claude-${toString user.uid}";
  in [
    "d ${target} 0700 ${config.username} ${user.group} -"
    "L /tmp/claude - - - - ${target}"
  ];

  # Increase inotify limits for file-watching tools (Claude Code, VS Code, etc.)
  # With 2M watches (~2GB max memory if all used), plenty of headroom
  boot.kernel.sysctl = {
    "fs.inotify.max_user_watches" = 2097152;
    "fs.inotify.max_user_instances" = 8192;
    "fs.inotify.max_queued_events" = 65536;
  };

  environment.shells = with pkgs; [fish];

  services = {
    dbus.implementation = "broker";

    # Firmware updates
    fwupd.enable = true;

    # Trim SSD
    fstrim.enable = true;
    fstrim.interval = "daily";

    # logind suspends on lid close unless docked, an external display is
    # connected, or a handle-lid-switch inhibitor (system-awake) is held; it
    # re-checks while the lid stays shut. serverMode laptops stay awake.
    logind.settings.Login = {
      HandleLidSwitch = lidAction;
      HandleLidSwitchExternalPower = lidAction;
      HandleLidSwitchDocked = "ignore";
      HandleSuspendKey = "ignore";
      # systemd 259: Sleep() D-Bus method defaults to suspend-then-hibernate,
      # which resolves to hybrid-sleep. Override to plain suspend to prevent
      # unexpected hibernation when anything calls Sleep() instead of Suspend().
      SleepOperation = "suspend";
    };
  };

  system = {
    # Runs before nixpkgs' binsh, which exchanges /bin with a /bin -> usr/bin
    # link and then rmdirs the old /bin; a leftover bash there makes that fail.
    activationScripts.binbashPre = ''
      if [ -d /bin ] && [ ! -L /bin ]; then
        rm -f /bin/bash
      fi
      # A failed binsh leaves the old directory (or a link inside it) behind.
      if [ -d /.bin.tmp ] && [ ! -L /.bin.tmp ] &&
        [ -z "$(${pkgs.findutils}/bin/find /.bin.tmp -mindepth 1 ! -type l -print -quit)" ]; then
        rm -rf /.bin.tmp
      fi
    '';
    activationScripts.binsh.deps = ["binbashPre"];
    activationScripts.binbash = {
      deps = ["binsh"];
      text = ''
        [ -e /bin/bash ] || ln -s sh /bin/bash
      '';
    };
    nixos.tags = [config.desktop.mode];
    name = lib.removePrefix "thinkpad-" config.networking.hostName;
    stateVersion = "23.05";
  };
}

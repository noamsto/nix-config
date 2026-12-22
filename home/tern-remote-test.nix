# The Tern remote service on a headless host, with Home Manager's real unit and
# the real firewall rules. `tailscale0` is a plain interface under that name, so
# nothing here proves Tailscale itself. The peer logs in with `tern remote
# doctor`; pairing needs the phone app, so only its code is checked.
{
  pkgs,
  inputs,
}: let
  tern = inputs.self.packages.x86_64-linux.tern;
in
  pkgs.testers.runNixOSTest {
    name = "tern-remote";

    # eth1 is the LAN, eth2 becomes tailscale0, eth3 is trusted like a
    # container bridge.
    nodes.host = {lib, ...}: {
      imports = [
        ../options.nix
        ../nixos/services/tern-remote.nix
        inputs.home-manager.nixosModules.home-manager
      ];

      username = "alice";
      hostname = "host";
      nix-config.tern.remote.enable = true;

      virtualisation.vlans = [1 2 3];
      networking = {
        interfaces.eth2.ipv4.addresses = lib.mkForce [];
        firewall.trustedInterfaces = ["eth3"];
      };
      services.tailscale.enable = true;
      systemd.services.tailscaled.enable = false;

      users.users.alice = {
        isNormalUser = true;
        uid = 1000;
        linger = true;
      };

      home-manager = {
        useUserPackages = true;
        useGlobalPkgs = true;
        backupFileExtension = "bak";
        users.alice = {
          imports = [(import ./tern-remote.nix {inherit inputs;})];
          home.stateVersion = "23.05";
        };
      };
    };

    nodes.peer = {lib, ...}: {
      virtualisation.vlans = [1 2 3];
      networking.interfaces.eth2.ipv4.addresses = lib.mkForce [
        {
          address = "100.64.0.9";
          prefixLength = 24;
        }
      ];
      users.users.alice.isNormalUser = true;
      environment.systemPackages = [tern];
    };

    testScript = ''
      import json

      unit = "/home/alice/.config/systemd/user/tern-remote.service"
      keys = "/home/alice/.config/tern/authorized_keys"
      flags = "remote serve --user --relay none --no-stun --no-portmap"


      def alice(cmd):
          return f"su - alice -c 'XDG_RUNTIME_DIR=/run/user/1000 {cmd}'"


      def listeners():
          out = host.succeed("ss -Hlnptu | grep tern || true")
          return sorted((line.split()[0], line.split()[4]) for line in out.splitlines())


      def wait_listening(address):
          host.wait_until_succeeds(f"ss -Hlnu | grep -F '{address}:8376'", timeout=60)
          assert listeners() == [("udp", f"{address}:8376")], listeners()


      def show(prop):
          return host.succeed(
              alice(f"systemctl --user show -P {prop} tern-remote.service")
          ).strip()


      def check_private():
          cmdline = host.succeed(f"tr '\\0' ' ' < /proc/{show('MainPID')}/cmdline")
          assert flags in cmdline, cmdline
          assert f"--authorized-keys {keys}" in cmdline, cmdline
          assert show("Environment") == "TERN_CRASH_REPORTS=0"


      def doctor(address):
          _, out = peer.execute(alice(f"timeout 25 tern remote doctor alice@{address} 2>&1"))
          print(out)
          return out


      def auth(address):
          return next(line for line in doctor(address).splitlines() if " auth " in line)


      def refused():
          out = host.succeed("iptables -nvxL nixos-fw | grep 'dpt:8376' | grep log-refuse")
          return int(out.split()[0])


      start_all()
      host.wait_for_unit("multi-user.target")
      peer.wait_for_unit("multi-user.target")

      with subtest("waits for Tailscale without listening"):
          host.wait_until_succeeds(alice("systemctl --user is-active tern-remote.service"))
          assert listeners() == [], listeners()

      with subtest("listens on the tailnet address only"):
          host.succeed("ip link set eth2 down && ip link set eth2 name tailscale0")
          host.succeed("ip link set tailscale0 up && ip addr add 100.64.0.1/24 dev tailscale0")
          wait_listening("100.64.0.1")
          check_private()

      with subtest("the firewall opens the port on tailscale0 only"):
          rules = host.succeed("iptables-save | grep 'dport 8376'").splitlines()
          print(rules)
          assert [r for r in rules if "accept" in r] == [
              "-A nixos-fw -i lo -p udp -m udp --dport 8376 -j nixos-fw-accept",
              "-A nixos-fw -i tailscale0 -p udp -m udp --dport 8376 -j nixos-fw-accept",
          ], rules
          assert "! -i tailscale0" in rules[1] and "log-refuse" in rules[1], rules

      with subtest("the pairing code names the tailnet address only"):
          code = host.succeed(alice("tern remote pair"))
          print(code)
          assert "addr=100.64.0.1%3A8376" in code and "alt=" not in code, code

      with subtest("logs in with a key from Tern's own file only"):
          key = json.loads(host.succeed(alice("tern remote host-key --user")))
          peer.succeed(alice("mkdir -m 700 .ssh"))
          peer.succeed(alice("ssh-keygen -q -t ed25519 -N \"\" -f .ssh/id_ed25519"))
          public = peer.succeed("cat /home/alice/.ssh/id_ed25519.pub").strip()
          for address in ["100.64.0.1", "100.64.0.7", "192.168.1.1", "192.168.3.1"]:
              peer.succeed(alice(f"tern remote trust {address} {key['fingerprint']}"))

          host.succeed(alice("mkdir -p -m 700 .ssh"))
          host.succeed(f"echo '{public}' > /home/alice/.ssh/authorized_keys")
          assert auth("100.64.0.1").startswith("FAIL")

          host.succeed("rm /home/alice/.ssh/authorized_keys")
          host.succeed(f"echo '{public}' > {keys} && chown alice {keys}")
          assert auth("100.64.0.1").startswith("ok")

      with subtest("unreachable from the LAN and from a trusted interface"):
          for address, dev in [("192.168.1.1", "eth1"), ("192.168.3.1", "eth3")]:
              before = refused()
              assert "ok   auth" not in doctor(address)
              assert refused() > before
              # The tailnet address itself, aimed at the other interface.
              before = refused()
              peer.succeed(f"ip route add 100.64.0.1/32 via {address} dev {dev}")
              assert "ok   auth" not in doctor("100.64.0.1")
              assert refused() > before
              peer.succeed("ip route del 100.64.0.1/32")
          assert auth("100.64.0.1").startswith("ok")

      with subtest("what the app's button runs keeps this service"):
          target = host.succeed(f"readlink -f {unit}")
          pid = show("MainPID")
          print(host.succeed(alice("tern remote install --user --start 2>&1")))
          assert host.succeed(f"readlink -f {unit}") == target
          assert show("MainPID") == pid
          wait_listening("100.64.0.1")
          # Home Manager can still switch after it.
          host.succeed("systemctl restart home-manager-alice.service")
          assert show("MainPID") == pid

      with subtest("follows a changed address"):
          host.succeed("ip addr del 100.64.0.1/24 dev tailscale0")
          host.succeed("ip addr add 100.64.0.7/24 dev tailscale0")
          wait_listening("100.64.0.7")
          check_private()
          assert auth("100.64.0.7").startswith("ok")

      with subtest("a removed key is refused at once"):
          host.succeed(f": > {keys}")
          assert auth("100.64.0.7").startswith("FAIL")

      with subtest("a stop ends Tern and the address watch"):
          host.succeed(alice("systemctl --user stop tern-remote.service"))
          host.wait_until_fails("pgrep -f [t]ern-remote-serve", timeout=30)
          assert listeners() == [], listeners()

      with subtest("activation replaces a service Tern installed itself"):
          host.succeed(f"rm {unit} /home/alice/.config/systemd/user/default.target.wants/tern-remote.service")
          host.succeed(alice("tern remote install --user --start 2>&1"))
          host.wait_until_succeeds("ss -Hlnu | grep -F '*:8376'")
          host.succeed("systemctl restart home-manager-alice.service")
          wait_listening("100.64.0.7")
          check_private()
    '';
  }

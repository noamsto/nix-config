# Prints the IPv4 address of Tailscale's utun from macOS `ifconfig` output: the
# one that also holds a tailnet IPv6 address, as Tern itself tells it apart.
# The range alone would match other VPNs.
function finish() {
  if (name ~ /^utun/ && tailnet && v4 != "" && !printed) {
    print v4
    printed = 1
  }
}
/^[^ \t]/ { finish(); name = $1; v4 = ""; tailnet = 0 }
$1 == "inet" && v4 == "" { v4 = $2 }
$1 == "inet6" && $2 ~ /^fd7a:115c:a1e0:/ { tailnet = 1 }
END { finish() }

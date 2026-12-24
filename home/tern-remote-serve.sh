# shellcheck shell=bash
# Usage: tern-remote-serve UTUN_AWK TERN ARG...
# Runs `TERN ARG...` listening on this Mac's tailnet IPv4 address, whatever it
# is and whenever it appears. PATH stays launchd's, as every remote shell
# inherits it, so only macOS's own tools are used.
utun_awk=$1
shift

tailnet_address() {
  ifconfig | awk -f "$utun_awk" || true
}

address=$(tailnet_address)
if [[ -z $address ]]; then
  echo "waiting for a tailnet address" >&2
  until [[ -n $address ]]; do
    sleep 2
    address=$(tailnet_address)
  done
fi

# Tern keeps a socket on an address that is gone (`tailscale switch`), so stop
# it then; launchd starts this again. The parent check ends the watch with the
# service and keeps it off a reused pid.
service=$$
(
  watch=$BASHPID
  while sleep 5; do
    [[ $(ps -o ppid= -p "$watch" | tr -d ' ') == "$service" ]] || exit 0
    if [[ $(tailnet_address) != "$address" ]]; then
      echo "the tailnet address changed, restarting" >&2
      kill -TERM "$service"
      exit 0
    fi
  done
) &

# exec: a stop has to signal Tern itself.
exec "$@" --listen "$address:8376"

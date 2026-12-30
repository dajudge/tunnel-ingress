#!/bin/sh
set -eu

forwarding_rules() {
  operation=$1
  for port in $(printf '%s' "$PORTS" | tr ',' ' '); do
    ingress_port=${port%%:*}
    protocol=${port##*:}
    iptables -w -t nat "$operation" TUNNEL-PREROUTING -p "$protocol" --dport "$ingress_port" \
      -j DNAT --to-destination "$INTERNAL_PRIVATE_IP:$ingress_port" || return
    iptables -w -t nat "$operation" TUNNEL-POSTROUTING -p "$protocol" -d "$INTERNAL_PRIVATE_IP" --dport "$ingress_port" \
      -j SNAT --to-source "$EXTERNAL_PRIVATE_IP" || return
  done
}

check_tunnel() {
  [ "$(cat /proc/sys/net/ipv4/ip_forward)" = 1 ] &&
    [ -n "$(ip -4 -o addr show dev wg0 up to "$EXTERNAL_PRIVATE_IP/32")" ] &&
    [ "$(wg show wg0 public-key)" = "$EXTERNAL_PUBKEY" ] &&
    [ "$(wg show wg0 allowed-ips)" = "$(printf '%s\t%s/32' "$INTERNAL_PUBKEY" "$INTERNAL_PRIVATE_IP")" ] &&
    [ "$(wg show wg0 listen-port)" = 51820 ] &&
    iptables -w -t nat -C PREROUTING -j TUNNEL-PREROUTING &&
    iptables -w -t nat -C POSTROUTING -j TUNNEL-POSTROUTING &&
    forwarding_rules -C
}

if [ "$1" = check ]; then
  check_tunnel >/dev/null || exit 42
  exit 0
fi
[ "$1" = setup ] || exit 2

for tool in wg ip iptables; do
  case "$tool" in
    wg) package=wireguard-tools ;;
    ip) package=iproute2 ;;
    iptables) package=iptables ;;
  esac
  command -v "$tool" >/dev/null || (apt update && apt install -y "$package")
done

echo "Configuring external WireGuard"
if ip link show dev wg0 >/dev/null 2>&1; then
  ip link delete dev wg0
fi
umask 077
rm -rf /tmp/wg/
mkdir -p /tmp/wg/
wg genkey > /tmp/wg/private-key
wg pubkey < /tmp/wg/private-key > /tmp/wg/public-key
ip link add dev wg0 type wireguard
ip address add dev wg0 "$EXTERNAL_PRIVATE_IP/24"
wg set wg0 listen-port 51820 private-key /tmp/wg/private-key
wg set wg0 peer "$INTERNAL_PUBKEY" allowed-ips "$INTERNAL_PRIVATE_IP/32"
ip link set up dev wg0

echo "Configuring external forwarding"
for path in PREROUTING POSTROUTING; do
  chain=TUNNEL-$path
  iptables -w -t nat -N "$chain" 2>/dev/null || iptables -w -t nat -F "$chain"
done
forwarding_rules -A
for path in PREROUTING POSTROUTING; do
  chain=TUNNEL-$path
  iptables -w -t nat -C "$path" -j "$chain" 2>/dev/null || iptables -w -t nat -I "$path" -j "$chain"
done
printf '1\n' > /proc/sys/net/ipv4/ip_forward

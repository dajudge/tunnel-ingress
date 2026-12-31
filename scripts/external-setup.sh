#! /bin/sh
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

if [ "${1:-setup}" = check ]; then
  check_tunnel >/dev/null || exit 42
  exit 0
fi
[ "${1:-setup}" = setup ] || exit 2

echo "Installing external wireguard..."
which wg > /dev/null 2>&1 || (apt update && apt install -y wireguard-tools)
which ip > /dev/null 2>&1 || (apt update && apt install -y iproute2)
which iptables > /dev/null 2>&1 || (apt update && apt install -y iptables)

if ip link show wg0 > /dev/null 2>&1; then
  ip link delete dev wg0
fi

echo "Configuring external wireguard..."
umask 077
rm -rf /tmp/wg/
mkdir -p /tmp/wg/
wg genkey > /tmp/wg/private-key
wg pubkey < /tmp/wg/private-key > /tmp/wg/public-key
ip link add dev wg0 type wireguard
ip address add dev wg0 "${EXTERNAL_PRIVATE_IP}/24"
wg set wg0 listen-port 51820
wg set wg0 private-key /tmp/wg/private-key
wg set wg0 peer "$INTERNAL_PUBKEY" allowed-ips ${INTERNAL_PRIVATE_IP}/32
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
echo "Enabling external ip forwarding..."
echo 1 > /proc/sys/net/ipv4/ip_forward

#! /bin/bash
set -euo pipefail

umask 077

echo "Config:"
echo "  INTERNAL_PRIVATE_IP: ${INTERNAL_PRIVATE_IP}"
echo "  EXTERNAL_PRIVATE_IP: ${EXTERNAL_PRIVATE_IP}"
echo "  HOST: ${HOST}"
echo "  PORTS: ${PORTS}"

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "${SCRIPT_DIR}/ssh-access.sh"

rm -rf /tmp/wg/
mkdir -p /tmp/wg/
wg genkey > /tmp/wg/private-key
wg pubkey < /tmp/wg/private-key > /tmp/wg/public-key
INTERNAL_PUBKEY="$(cat /tmp/wg/public-key)"

printf -v config 'PORTS=%q INTERNAL_PRIVATE_IP=%q EXTERNAL_PRIVATE_IP=%q INTERNAL_PUBKEY=%q' \
  "$PORTS" "$INTERNAL_PRIVATE_IP" "$EXTERNAL_PRIVATE_IP" "$INTERNAL_PUBKEY"
remote "$config sh -s -- setup" < "$SCRIPT_DIR/external-setup.sh"

EXTERNAL_PUBKEY="$(remote "cat /tmp/wg/public-key")"

echo "Configuring internal wireguard..."
if ip link show dev wg0 >/dev/null 2>&1; then
  ip link delete dev wg0
fi
ip link add dev wg0 type wireguard
ip address add dev wg0 "${INTERNAL_PRIVATE_IP}/24"
wg set wg0 listen-port 51820
wg set wg0 private-key /tmp/wg/private-key
wg set wg0 peer "$EXTERNAL_PUBKEY" allowed-ips "${EXTERNAL_PRIVATE_IP}/32" endpoint "${HOST}:51820" persistent-keepalive 5
ip link set up dev wg0

POD_IFACE="eth0"
POD_IP="$(ip -4 addr show "${POD_IFACE}" | grep -oP '(?<=inet\s)\d+(\.\d+){3}')"

echo "Configuring internal iptables..."
for PORT in $(echo "${PORTS}" | tr ',' '\n'); do
  PORT_INPUT="$(echo "${PORT}" | awk -F ':' '{print $1}')"
  IP_OUTPUT="$(echo "${PORT}" | awk -F ':' '{print $2}')"
  PORT_OUTPUT="$(echo "${PORT}" | awk -F ':' '{print $3}')"
  PROTOCOL="$(echo "${PORT}" | awk -F ':' '{print $4}')"
  echo "${PROTOCOL} ${PORT_INPUT} --> ${IP_OUTPUT}:${PORT_OUTPUT}"
  dnat=(-p "$PROTOCOL" --dport "$PORT_INPUT" -j DNAT --to-destination "$IP_OUTPUT:$PORT_OUTPUT")
  snat=(-p "$PROTOCOL" -d "$IP_OUTPUT" --dport "$PORT_OUTPUT" -j SNAT --to-source "$POD_IP")
  iptables -w -t nat -C PREROUTING "${dnat[@]}" 2>/dev/null || iptables -w -t nat -A PREROUTING "${dnat[@]}"
  iptables -w -t nat -C POSTROUTING "${snat[@]}" 2>/dev/null || iptables -w -t nat -A POSTROUTING "${snat[@]}"
done

echo "Done."

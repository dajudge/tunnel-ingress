#!/bin/bash
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ready_file=/tmp/tunnel-ready
rm -f "$ready_file"
source "$SCRIPT_DIR/ssh-access.sh"

check_tunnel() {
  local local_key remote_key config
  local_key=$(wg show wg0 public-key) || return 42
  remote_key=$(wg show wg0 peers) || return 42
  [[ -n "$local_key" && -n "$remote_key" ]] || return 42
  printf -v config 'PORTS=%q INTERNAL_PRIVATE_IP=%q EXTERNAL_PRIVATE_IP=%q INTERNAL_PUBKEY=%q EXTERNAL_PUBKEY=%q' \
    "$PORTS" "$INTERNAL_PRIVATE_IP" "$EXTERNAL_PRIVATE_IP" "$local_key" "$remote_key"
  remote "$config timeout 15s sh -s -- check" < "$SCRIPT_DIR/external-setup.sh"
}

while :; do
  echo "Configuring tunnel"
  until "$SCRIPT_DIR/tunnel-setup.sh"; do
    echo "Tunnel setup failed, retrying in 30 seconds" >&2
    sleep 30
  done

  while :; do
    if check_tunnel; then
      touch "$ready_file"
    else
      status=$?
      rm -f "$ready_file"
      if [[ "$status" == 42 ]]; then
        echo "Tunnel configuration is missing or changed, rebuilding" >&2
        sleep 30
        break
      fi
      echo "Unable to check tunnel configuration (exit $status), retrying" >&2
    fi
    sleep 30
  done
done

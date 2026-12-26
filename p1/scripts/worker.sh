#!/usr/bin/env bash
set -euo pipefail

TOKEN="$1"

# Wait for the server, which is installed at the same time.
timeout 900 bash -c 'until curl -skf --max-time 5 https://192.168.56.110:6443/cacerts >/dev/null; do sleep 5; done' || {
  echo "K3s server 192.168.56.110 is not reachable." >&2
  exit 1
}

curl -sfL --retry 5 https://get.k3s.io | \
  INSTALL_K3S_VERSION="v1.36.8+k3s1" \
  INSTALL_K3S_EXEC="agent --node-ip=192.168.56.111 --kube-proxy-arg=proxy-mode=nftables" \
  K3S_URL="https://192.168.56.110:6443" \
  K3S_TOKEN="$TOKEN" sh -

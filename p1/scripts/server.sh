#!/usr/bin/env bash
set -euo pipefail

TOKEN="$1"

curl -sfL --retry 5 https://get.k3s.io | \
  INSTALL_K3S_VERSION="v1.36.8+k3s1" \
  INSTALL_K3S_EXEC="server --node-ip=192.168.56.110 --disable=traefik --kube-proxy-arg=proxy-mode=nftables" \
  K3S_TOKEN="$TOKEN" sh -

# Let the vagrant user run kubectl without sudo.
install -d -m 700 -o vagrant -g vagrant /home/vagrant/.kube
install -m 600 -o vagrant -g vagrant /etc/rancher/k3s/k3s.yaml /home/vagrant/.kube/config
grep -q '^export KUBECONFIG=' /home/vagrant/.bashrc || \
  echo 'export KUBECONFIG="$HOME/.kube/config"' >> /home/vagrant/.bashrc

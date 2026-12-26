#!/usr/bin/env bash
# Runs on both machines before K3s. Vagrant reboots the machine afterwards.
set -euo pipefail

PRIVATE_IP="$1"

# Vagrant cannot set static IPs on AlmaLinux 10, so apply it here (eth1 = private network).
nmcli connection delete iot-private >/dev/null 2>&1 || true
nmcli connection add type ethernet con-name iot-private ifname eth1 \
  connection.autoconnect-priority 100 ipv4.method manual \
  ipv4.addresses "$PRIVATE_IP/24" ipv4.never-default yes ipv6.method disabled
nmcli connection up iot-private

# K3s networking needs netfilter modules that the box does not include.
# This may also install a newer kernel, which the reboot activates.
dnf install -y curl iptables-nft kernel-modules kernel-modules-extra
printf 'overlay\nbr_netfilter\n' > /etc/modules-load.d/k3s.conf

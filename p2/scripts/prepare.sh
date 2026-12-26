#!/usr/bin/env bash
set -euo pipefail
# AlmaLinux 10 uses NetworkManager keyfiles; configure only the dedicated NIC.
vm_hostname=$1
private_ip=$2
printf '%s\n' "$vm_hostname" > /etc/hostname
hostname "$vm_hostname"
# eth1 is always the private network. Looking it up from the routes failed at random.
nmcli connection delete iot-private >/dev/null 2>&1 || true
nmcli connection add type ethernet con-name iot-private ifname eth1 \
  connection.autoconnect-priority 100 ipv4.method manual \
  ipv4.addresses "$private_ip/24" ipv4.never-default yes ipv6.method disabled
nmcli connection up iot-private
dnf install -y curl iproute iptables-nft kernel-modules kernel-modules-extra
printf 'overlay\nbr_netfilter\n' > /etc/modules-load.d/iot-k3s.conf

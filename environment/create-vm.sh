#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
state="$PWD/.state"
name=iot-evaluation
uri=qemu:///session
# Sizing applies only when the VM is created.
host_cpus=$(nproc)
vm_cpus=${IOT_VM_CPUS:-$(( host_cpus < 6 ? host_cpus : 6 ))}
vm_ram=${IOT_VM_RAM:-4096}
for value in "$vm_cpus" "$vm_ram"; do
  [[ $value =~ ^[1-9][0-9]*$ ]] || { echo 'IOT_VM_CPUS and IOT_VM_RAM (MiB) must be positive integers.' >&2; exit 1; }
done
for tool in virsh qemu-img curl ssh ssh-keygen tar python3; do
  command -v "$tool" >/dev/null || { echo "Missing host tool: $tool" >&2; exit 1; }
done
if command -v genisoimage >/dev/null; then
  iso_tool=(genisoimage)
elif command -v xorriso >/dev/null; then
  iso_tool=(xorriso -as mkisofs)
else
  echo "Install genisoimage or xorriso to build the cloud-init ISO." >&2
  exit 1
fi
[[ -r /dev/kvm && -w /dev/kvm ]] || { echo 'KVM device access is required.' >&2; exit 1; }
grep -Eq '(^| )(vmx|svm)( |$)' /proc/cpuinfo || { echo 'Hardware virtualization unavailable.' >&2; exit 1; }
nested=$(cat /sys/module/kvm_intel/parameters/nested 2>/dev/null || cat /sys/module/kvm_amd/parameters/nested)
[[ $nested == Y || $nested == 1 ]] || { echo 'Enable nested KVM on the physical machine.' >&2; exit 1; }

mkdir -p "$state"
chmod 700 "$state"
source ./libvirt-session.sh

# A failed connection must not be mistaken for a missing VM.
domains=$(virsh -c "$uri" list --all --name)
if grep -Fxq "$name" <<< "$domains"; then
  if [[ $(virsh -c "$uri" domstate "$name") != running ]]; then
    virsh -c "$uri" start "$name"
  fi
else
  if [[ ! -f "$state/debian.qcow2" ]]; then
    base=https://cloud.debian.org/images/cloud/trixie/latest
    image=debian-13-genericcloud-amd64.qcow2
    curl -fLsS --retry 5 "$base/$image" -o "$state/$image.part"
    curl -fsSL --retry 5 "$base/SHA512SUMS" -o "$state/SHA512SUMS"
    checksum=$(awk -v image="$image" '$2 == image || $2 == "*" image {print $1}' "$state/SHA512SUMS")
    printf '%s  %s\n' "$checksum" "$state/$image.part" | sha512sum --check
    mv "$state/$image.part" "$state/debian.qcow2"
    qemu-img resize "$state/debian.qcow2" 50G
  fi
  if [[ ! -f "$state/id_ed25519" ]]; then
    ssh-keygen -q -t ed25519 -N '' -f "$state/id_ed25519"
  fi
  cat > "$state/user-data" <<CLOUD
#cloud-config
hostname: iot-evaluation
users:
  - name: iot
    groups: [sudo]
    shell: /bin/bash
    sudo: ALL=(ALL) NOPASSWD:ALL
    ssh_authorized_keys:
      - $(cat "$state/id_ed25519.pub")
package_update: true
packages:
  - qemu-system-x86
  - linux-image-amd64
  - libvirt-daemon-system
  - libvirt-clients
  - vagrant
  - vagrant-libvirt
  - git
  - curl
  - openssh-server
  - jq
  - rsync
runcmd:
  - [systemctl, enable, --now, libvirtd]
  - [usermod, -aG, "libvirt,kvm", iot]
CLOUD
  printf 'instance-id: iot-evaluation\nlocal-hostname: iot-evaluation\n' > "$state/meta-data"
  "${iso_tool[@]}" -quiet -output "$state/seed.iso" -volid cidata -joliet -rock "$state/user-data" "$state/meta-data"
  python3 - "$state" "$vm_cpus" "$vm_ram" > "$state/domain.xml" <<'PY'
import sys
from xml.sax.saxutils import escape
path = escape(sys.argv[1])
cpus, ram = map(int, sys.argv[2:])
print(f"""<domain type='kvm' xmlns:qemu='http://libvirt.org/schemas/domain/qemu/1.0'>
  <name>iot-evaluation</name>
  <memory unit='MiB'>{ram}</memory>
  <vcpu>{cpus}</vcpu>
  <os firmware='efi'><type arch='x86_64' machine='q35'>hvm</type><firmware><feature enabled='no' name='secure-boot'/></firmware></os>
  <features><acpi/><apic/></features>
  <cpu mode='host-passthrough' check='none'/>
  <devices>
    <disk type='file' device='disk'>
      <driver name='qemu' type='qcow2'/>
      <source file='{path}/debian.qcow2'/>
      <target dev='vda' bus='virtio'/>
    </disk>
    <disk type='file' device='cdrom'>
      <driver name='qemu' type='raw'/>
      <source file='{path}/seed.iso'/>
      <target dev='sda' bus='sata'/>
      <readonly/>
    </disk>
    <console type='pty'/>
  </devices>
  <qemu:commandline>
    <qemu:arg value='-netdev'/>
    <qemu:arg value='user,id=iotnet,hostfwd=tcp:127.0.0.1:2222-:22'/>
    <qemu:arg value='-device'/>
    <qemu:arg value='virtio-net-pci,netdev=iotnet,bus=pcie.0,addr=0x10'/>
  </qemu:commandline>
</domain>""")
PY
  virsh -c "$uri" define "$state/domain.xml"
  virsh -c "$uri" start "$name"
fi

guest=iot@127.0.0.1
[[ -r .state/id_ed25519 ]] || { echo "Missing VM key: $state/id_ed25519" >&2; exit 1; }
ssh_cmd=(ssh -i .state/id_ed25519 -p 2222 -o BatchMode=yes -o IdentitiesOnly=yes
  -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=.state/known_hosts)

echo "Waiting for SSH on $name..."
deadline=$((SECONDS + 300))
until "${ssh_cmd[@]}" "$guest" true 2>/dev/null; do
  if (( SECONDS >= deadline )); then
    echo "Timed out waiting for SSH on $name." >&2
    "${ssh_cmd[@]}" "$guest" true || exit 1
    break
  fi
  sleep 3
done
echo "Waiting for package installation on $name (15 minutes or more on first boot)..."
rc=0
"${ssh_cmd[@]}" "$guest" sudo cloud-init status --wait || rc=$?
# Exit code 2 means cloud-init finished with recoverable errors.
if (( rc == 2 )); then
  echo "Warning: cloud-init reported recoverable errors. Check: sudo cloud-init status --long" >&2
elif (( rc != 0 )); then
  echo "Waiting for cloud-init failed (exit $rc). Run this script again to resume." >&2
  exit "$rc"
fi

# Docker, K3d, kubectl, Argo CD CLI and gh share one installer with Part 3.
# Only the installer is streamed, to a temporary directory. No source code stays on the VM.
tools=(install-tools.sh versions.sh)
stamp=$(cd ../p3/scripts && cat "${tools[@]}" | sha256sum | cut -d' ' -f1)
if [[ $("${ssh_cmd[@]}" "$guest" 'cat ~/.iot-tools 2>/dev/null || true') != "$stamp" ]]; then
  echo "Installing Docker, K3d, kubectl and Argo CD tools on $name..."
  tar -C ../p3/scripts -cf - "${tools[@]}" | "${ssh_cmd[@]}" "$guest" "set -e
    dir=\$(mktemp -d)
    trap 'rm -rf \"\$dir\"' EXIT
    tar -C \"\$dir\" -xf -
    bash \"\$dir/install-tools.sh\" </dev/null
    echo $stamp > ~/.iot-tools"
fi
echo "Environment ready. The project source is not copied to the VM."
echo "Connect using: ssh -i $state/id_ed25519 -p 2222 -o UserKnownHostsFile=$state/known_hosts $guest"

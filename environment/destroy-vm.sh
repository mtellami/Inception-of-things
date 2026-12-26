#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
cd "$(dirname "$0")"
state="$PWD/.state"
name=iot-evaluation
uri=qemu:///session
mode=${1:-}
if (( $# > 1 )) || [[ -n $mode && $mode != --dry-run && $mode != --yes ]]; then
  echo "Usage: $0 [--dry-run | --yes]" >&2
  exit 2
fi
if [[ -L $state ]]; then
  echo "Refusing to delete a linked state directory: $state" >&2
  exit 1
fi
source ./libvirt-session.sh
domains=$(virsh -c "$uri" list --all --name)
uuid=
if grep -Fxq "$name" <<< "$domains"; then
  uuid=$(virsh -c "$uri" domuuid "$name")
  # Verify the disk belongs to this checkout before stopping the domain.
  for config in --inactive ''; do
    disk=$(virsh -c "$uri" dumpxml "$uuid" ${config:+"$config"} | python3 -c '
import sys
import xml.etree.ElementTree as ET
root = ET.parse(sys.stdin)
print(root.find("./devices/disk/target[@dev=\"vda\"]/../source").get("file", ""))
')
    if [[ ! "$disk" -ef "$state/debian.qcow2" ]]; then
      echo "Refusing to remove $name. Expected $state/debian.qcow2, found $disk." >&2
      exit 1
    fi
  done
elif [[ ! -e $state/debian.qcow2 && ! -e $state/domain.xml ]]; then
  echo "$name is already absent."
  exit 0
fi

echo "This will permanently delete $name, its nested VMs, and the generated keys in $state."
echo "Disk: $state/debian.qcow2"
[[ $mode != --dry-run ]] || exit 0
if [[ $mode != --yes ]]; then
  read -r -p "Type yes to continue: " answer
  [[ $answer == yes ]] || { echo "Cancelled."; exit 0; }
fi

if [[ -n $uuid ]]; then
  status() { virsh -c "$uri" domstate "$uuid"; }
  if [[ $(status) != 'shut off' ]]; then
    virsh -c "$uri" shutdown "$uuid" || echo "Graceful shutdown failed." >&2
    for ((i=0; i<30; i++)); do
      [[ $(status) == 'shut off' ]] && break
      sleep 1
    done
    if [[ $(status) != 'shut off' ]]; then
      virsh -c "$uri" destroy "$uuid"
    fi
  fi
  virsh -c "$uri" undefine "$uuid" --nvram
fi

# Keep the host's NSS helper cache and any unrelated files.
rm -f -- "$state"/{debian.qcow2,debian-13-genericcloud-amd64.qcow2.part,SHA512SUMS,domain.xml,seed.iso,user-data,meta-data,id_ed25519,id_ed25519.pub,known_hosts}
echo "Removed $name. Run ./environment/create-vm.sh from the project root to recreate it."

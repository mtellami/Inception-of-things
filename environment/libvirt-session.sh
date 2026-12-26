# Shared by create-vm.sh and destroy-vm.sh after setting state.
# Some directory-managed hosts expose a numeric primary GID without a group record.
gid=$(id -g)
if ! getent group "$gid" >/dev/null; then
  nss="$state/nss"
  lib="$nss/usr/lib/x86_64-linux-gnu/libnss_wrapper.so"
  if [[ ! -f "$lib" ]]; then
    mkdir -p "$nss"
    (cd "$nss" && apt-get download libnss-wrapper && dpkg-deb -x libnss-wrapper_*.deb .)
  fi
  { cat /etc/passwd; getent passwd "$(id -u)"; } > "$nss/passwd"
  { cat /etc/group; printf 'iot-local:x:%s:\n' "$gid"; } > "$nss/group"
  session_env=(env "NSS_WRAPPER_PASSWD=$nss/passwd" "NSS_WRAPPER_GROUP=$nss/group" "LD_PRELOAD=$lib")
  # Daemons started while the group lookup worked have no wrapper and refuse connections.
  # Restarting libvirtd leaves VMs running. virtlogd holds their logs, so it needs them off.
  ensure_daemon() {
    local daemon=$1 pid i
    pid=$(cat "${XDG_RUNTIME_DIR:-$HOME/.cache}/libvirt/$daemon.pid" 2>/dev/null || true)
    if [[ -n $pid && $(ps -o comm= -p "$pid") == "$daemon" ]]; then
      if grep -qz '^NSS_WRAPPER_GROUP=' "/proc/$pid/environ"; then return; fi
      if [[ $daemon == virtlogd ]] && pgrep -u "$(id -u)" -f '^[^ ]*qemu-system' >/dev/null; then return; fi
      kill "$pid"
      for ((i=0; i<30; i++)); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 1
      done
    fi
    "${session_env[@]}" "/usr/sbin/$daemon" --daemon --timeout=120
  }
  ensure_daemon virtlogd
  ensure_daemon libvirtd
  virsh() { "${session_env[@]}" virsh "$@"; }
fi

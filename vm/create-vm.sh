#!/usr/bin/env bash
# R1 - Create the project VM and install Ubuntu Server from the ISO, unattended.
#
# Usage:
#   vm/create-vm.sh [virtualbox|qemu] [--wait]
#   vm/create-vm.sh destroy [virtualbox|qemu]
#
# virtualbox (default): bridged adapter (VM_NETWORK=nat for the fallback),
#                       VM window shown (VBOX_START_TYPE=headless to hide it).
# qemu: for testing on a Linux host only (user-mode NAT, ports forwarded).
# --wait blocks until GET /health answers (up to WAIT_SECONDS).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=vm/vm.conf
. "${SCRIPT_DIR}/vm.conf"

BUILD_DIR="${BUILD_DIR:-${SCRIPT_DIR}/build}"
INSTALL_ISO="${BUILD_DIR}/${VM_HOSTNAME}-autoinstall.iso"
CONSOLE_LOG="${BUILD_DIR}/${VM_HOSTNAME}-console.log"
QEMU_DISK="${BUILD_DIR}/${VM_HOSTNAME}.qcow2"
QEMU_PID="${BUILD_DIR}/${VM_HOSTNAME}.pid"
VBOX_DISK="${BUILD_DIR}/${VM_HOSTNAME}.vdi"
VBOX_START_TYPE="${VBOX_START_TYPE:-gui}"
WAIT_SECONDS="${WAIT_SECONDS:-3600}"

log() { echo "[R1] $*"; }
die() { echo "[R1] ERROR: $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "'$1' is required ($2)"; }

# --- argument parsing --------------------------------------------------------
ACTION=create
WAIT=false
PROVIDER="${PROVIDER:-virtualbox}"
for arg in "$@"; do
    case "$arg" in
        destroy) ACTION=destroy ;;
        qemu|virtualbox) PROVIDER="$arg" ;;
        --wait) WAIT=true ;;
        -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
        *) die "unknown argument: $arg" ;;
    esac
done
case "$VM_NETWORK" in bridged|nat) ;; *) die "VM_NETWORK must be bridged or nat" ;; esac

# --- destroy -----------------------------------------------------------------
destroy_vm() {
    case "$PROVIDER" in
        qemu)
            if [ -f "$QEMU_PID" ] && kill -0 "$(cat "$QEMU_PID")" 2>/dev/null; then
                kill "$(cat "$QEMU_PID")"
                log "stopped qemu VM"
            fi
            rm -f "$QEMU_PID" "$QEMU_DISK"
            ;;
        virtualbox)
            need VBoxManage "install VirtualBox"
            VBoxManage controlvm "$VM_HOSTNAME" poweroff >/dev/null 2>&1 || true
            sleep 2
            # Detach the ISO first so that --delete removes only the VM's disk.
            VBoxManage storageattach "$VM_HOSTNAME" --storagectl SATA --port 1 --device 0 \
                --type dvddrive --medium emptydrive >/dev/null 2>&1 || true
            VBoxManage closemedium dvd "$INSTALL_ISO" >/dev/null 2>&1 || true
            VBoxManage unregistervm "$VM_HOSTNAME" --delete >/dev/null 2>&1 || true
            rm -f "$VBOX_DISK"
            log "removed VirtualBox VM ${VM_HOSTNAME}"
            ;;
    esac
    rm -f "$CONSOLE_LOG"
}

if [ "$ACTION" = destroy ]; then
    destroy_vm
    exit 0
fi

# --- helpers -----------------------------------------------------------------
# Host adapter for the bridged network: VM_BRIDGE_IF, else the adapter of the
# host's default route, else the first adapter VirtualBox reports as Up.
detect_bridge_if() {
    local names default_if name
    names="$(VBoxManage list bridgedifs | awk '
        /^Name:/   { sub(/^Name:[ \t]+/, ""); name = $0 }
        /^Status:/ { if ($2 == "Up") print name }')"
    [ -n "$names" ] || return 1
    default_if=""
    if command -v ip >/dev/null 2>&1; then
        default_if="$(ip route show default 2>/dev/null | awk '{print $5; exit}')"
    elif command -v route >/dev/null 2>&1; then
        default_if="$(route -n get default 2>/dev/null | awk '/interface:/ {print $2}')"
    fi
    if [ -n "$default_if" ]; then
        # macOS lists "en0: Wi-Fi", Linux lists "enp3s0".
        name="$(printf '%s\n' "$names" | awk -v d="$default_if" '$0 == d || index($0, d ":") == 1 {print; exit}')"
        [ -n "$name" ] && { printf '%s\n' "$name"; return 0; }
    fi
    printf '%s\n' "$names" | head -n 1
}

# The installed VM prints "[R1] VM_IP=a.b.c.d" on its serial port each boot.
vm_ip_from_log() {
    [ -f "$CONSOLE_LOG" ] || return 0
    tr -d '\r' < "$CONSOLE_LOG" | grep -a -o '\[R1\] VM_IP=[0-9.]*' | tail -n 1 | cut -d= -f2
}

# --- 1. installer ISO ----------------------------------------------------------
"${SCRIPT_DIR}/build-iso.sh"
rm -f "$CONSOLE_LOG"

# --- 2. create and boot the VM -------------------------------------------------
# Boot order: disk first, then DVD. The empty disk cannot boot, so the first
# start runs the installer from the ISO; after the installer reboots, the VM
# starts the installed system from the disk.
case "$PROVIDER" in
    qemu)
        need qemu-system-x86_64 "sudo apt install qemu-system-x86"
        need qemu-img "sudo apt install qemu-utils"
        [ ! -f "$QEMU_DISK" ] || die "${QEMU_DISK} exists; run '$0 destroy qemu' first"
        qemu-img create -q -f qcow2 "$QEMU_DISK" "${VM_DISK_GB}G"
        accel=(-machine accel=tcg)
        if [ -w /dev/kvm ]; then accel=(-enable-kvm -cpu host); else log "WARNING: /dev/kvm not usable, falling back to slow emulation"; fi
        qemu-system-x86_64 \
            -name "$VM_HOSTNAME" "${accel[@]}" \
            -smp "$VM_CPUS" -m "$VM_RAM_MB" \
            -drive "file=${QEMU_DISK},if=virtio,format=qcow2" \
            -drive "file=${INSTALL_ISO},media=cdrom,readonly=on" \
            -boot order=cd \
            -nic "user,model=virtio-net-pci,hostfwd=tcp::${HOST_APP_PORT}-:8080,hostfwd=tcp::${HOST_SSH_PORT}-:22" \
            -display none -serial "file:${CONSOLE_LOG}" \
            -daemonize -pidfile "$QEMU_PID"
        NET_MODE=nat
        log "qemu VM started, disk ${QEMU_DISK} (${VM_DISK_GB} GB)"
        ;;

    virtualbox)
        need VBoxManage "install VirtualBox"
        if VBoxManage showvminfo "$VM_HOSTNAME" >/dev/null 2>&1; then
            die "VirtualBox VM ${VM_HOSTNAME} exists; run '$0 destroy virtualbox' first"
        fi
        rm -f "$VBOX_DISK"
        VBoxManage createvm --name "$VM_HOSTNAME" --ostype Ubuntu_64 --register >/dev/null
        VBoxManage modifyvm "$VM_HOSTNAME" \
            --cpus "$VM_CPUS" --memory "$VM_RAM_MB" --vram 16 \
            --graphicscontroller vmsvga --ioapic on --rtc-use-utc on \
            --boot1 disk --boot2 dvd --boot3 none --boot4 none \
            --uart1 0x3F8 4 --uartmode1 file "$CONSOLE_LOG"
        if [ "$VM_NETWORK" = bridged ]; then
            BRIDGE_IF="${VM_BRIDGE_IF:-$(detect_bridge_if || true)}"
            [ -n "$BRIDGE_IF" ] || die "no host network adapter found for bridging; set VM_BRIDGE_IF (see 'VBoxManage list bridgedifs') or VM_NETWORK=nat"
            VBoxManage modifyvm "$VM_HOSTNAME" --nic1 bridged --bridgeadapter1 "$BRIDGE_IF" --nictype1 82540EM
            log "network: bridged to host adapter '${BRIDGE_IF}'"
        else
            VBoxManage modifyvm "$VM_HOSTNAME" --nic1 nat --nictype1 82540EM \
                --natpf1 "app,tcp,,${HOST_APP_PORT},,8080" \
                --natpf1 "ssh,tcp,,${HOST_SSH_PORT},,22"
            log "network: NAT, host ports ${HOST_APP_PORT}->8080 and ${HOST_SSH_PORT}->22"
        fi
        VBoxManage createmedium disk --filename "$VBOX_DISK" --size $((VM_DISK_GB * 1024)) --format VDI >/dev/null
        VBoxManage storagectl "$VM_HOSTNAME" --name SATA --add sata --controller IntelAhci --portcount 2
        VBoxManage storageattach "$VM_HOSTNAME" --storagectl SATA --port 0 --device 0 --type hdd --medium "$VBOX_DISK"
        VBoxManage storageattach "$VM_HOSTNAME" --storagectl SATA --port 1 --device 0 --type dvddrive --medium "$INSTALL_ISO"
        VBoxManage startvm "$VM_HOSTNAME" --type "$VBOX_START_TYPE" >/dev/null
        NET_MODE="$VM_NETWORK"
        log "VirtualBox VM ${VM_HOSTNAME} started, disk ${VBOX_DISK} (${VM_DISK_GB} GB)"
        ;;
esac

log "the Ubuntu Server installer runs now, then the VM reboots and"
log "cloud-init runs setup.sh; all together this takes 15-30 minutes"
log "serial log: ${CONSOLE_LOG}"
if [ "$NET_MODE" = nat ]; then
    log "check: curl http://localhost:${HOST_APP_PORT}/health   ssh: ssh -p ${HOST_SSH_PORT} ${VM_USER}@localhost"
else
    log "the VM's IP is shown on its login screen and in the serial log"
fi

# --- 3. optional: wait for the success criterion -------------------------------
[ "$WAIT" = true ] || exit 0

deadline=$((SECONDS + WAIT_SECONDS))
if [ "$NET_MODE" = nat ]; then
    APP_URL="http://localhost:${HOST_APP_PORT}"
else
    log "waiting for the installed VM to report its IP address"
    ip=""
    until ip="$(vm_ip_from_log)"; [ -n "$ip" ] && [ "$ip" != unknown ]; do
        [ "$SECONDS" -lt "$deadline" ] || die "the VM did not report an IP within ${WAIT_SECONDS}s"
        sleep 15
    done
    APP_URL="http://${ip}:8080"
    log "VM address ${ip}; ssh: ssh ${VM_USER}@${ip}"
fi

log "waiting for ${APP_URL}/health"
until curl -fsS --max-time 5 "${APP_URL}/health" 2>/dev/null; do
    if grep -a -q 'PROVISION_FAILED' "$CONSOLE_LOG" 2>/dev/null; then
        die "provisioning failed in the VM; see /var/log/vm-provision.log there"
    fi
    [ "$SECONDS" -lt "$deadline" ] || die "/health did not answer within ${WAIT_SECONDS}s"
    sleep 15
done
echo
log "/health OK at ${APP_URL}"

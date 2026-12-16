#!/usr/bin/env bash
# R1 - Create and boot the project VM from the Ubuntu cloud image + seed ISO.
#
# Usage:
#   vm/create-vm.sh [qemu|libvirt|virtualbox] [--wait]
#   vm/create-vm.sh destroy [qemu|libvirt|virtualbox]
#
# Default provider: libvirt if virt-install is installed, otherwise qemu.
# --wait blocks until GET /health on port 8080 answers (up to WAIT_SECONDS).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=vm/vm.conf
. "${SCRIPT_DIR}/vm.conf"

BUILD_DIR="${BUILD_DIR:-${SCRIPT_DIR}/build}"
IMAGE_DIR="${BUILD_DIR}/images"
BASE_IMAGE="${IMAGE_DIR}/${IMAGE_FILE}"
DISK="${BUILD_DIR}/${VM_HOSTNAME}.qcow2"
SEED_ISO="${BUILD_DIR}/seed.iso"
QEMU_PID="${BUILD_DIR}/${VM_HOSTNAME}.pid"
CONSOLE_LOG="${BUILD_DIR}/${VM_HOSTNAME}-console.log"
WAIT_SECONDS="${WAIT_SECONDS:-1200}"

log() { echo "[R1] $*"; }
die() { echo "[R1] ERROR: $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "'$1' is required ($2)"; }

default_provider() {
    if command -v virt-install >/dev/null 2>&1; then echo libvirt; else echo qemu; fi
}

# --- argument parsing --------------------------------------------------------
ACTION=create
WAIT=false
PROVIDER="${PROVIDER:-}"
for arg in "$@"; do
    case "$arg" in
        destroy) ACTION=destroy ;;
        qemu|libvirt|virtualbox) PROVIDER="$arg" ;;
        --wait) WAIT=true ;;
        -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
        *) die "unknown argument: $arg" ;;
    esac
done
PROVIDER="${PROVIDER:-$(default_provider)}"

# --- destroy -----------------------------------------------------------------
destroy_vm() {
    case "$PROVIDER" in
        qemu)
            if [ -f "$QEMU_PID" ] && kill -0 "$(cat "$QEMU_PID")" 2>/dev/null; then
                kill "$(cat "$QEMU_PID")"
                log "stopped qemu VM"
            fi
            rm -f "$QEMU_PID"
            ;;
        libvirt)
            virsh destroy "$VM_HOSTNAME" >/dev/null 2>&1 || true
            virsh undefine "$VM_HOSTNAME" >/dev/null 2>&1 || true
            log "removed libvirt domain ${VM_HOSTNAME}"
            ;;
        virtualbox)
            VBoxManage controlvm "$VM_HOSTNAME" poweroff >/dev/null 2>&1 || true
            sleep 2
            VBoxManage unregistervm "$VM_HOSTNAME" --delete >/dev/null 2>&1 || true
            log "removed VirtualBox VM ${VM_HOSTNAME}"
            ;;
    esac
    rm -f "$DISK" "${BUILD_DIR}/${VM_HOSTNAME}.vdi" "$SEED_ISO" "$CONSOLE_LOG"
}

if [ "$ACTION" = destroy ]; then
    destroy_vm
    exit 0
fi

# --- 1. Ubuntu cloud image (downloaded once, checksum verified) --------------
need curl "to download the Ubuntu cloud image"
need qemu-img "sudo apt install qemu-utils"
need sha256sum "coreutils"

mkdir -p "$IMAGE_DIR"
if [ ! -f "$BASE_IMAGE" ]; then
    log "downloading ${IMAGE_BASE_URL}/${IMAGE_FILE}"
    curl -fL --progress-bar --retry 3 -o "${BASE_IMAGE}.part" "${IMAGE_BASE_URL}/${IMAGE_FILE}"
    curl -fsSL --retry 3 -o "${IMAGE_DIR}/SHA256SUMS" "${IMAGE_BASE_URL}/SHA256SUMS"
    expected="$(awk -v f="*${IMAGE_FILE}" '$2 == f || $2 == substr(f, 2) {print $1}' "${IMAGE_DIR}/SHA256SUMS")"
    [ -n "$expected" ] || die "${IMAGE_FILE} is not listed in SHA256SUMS"
    actual="$(sha256sum "${BASE_IMAGE}.part" | awk '{print $1}')"
    [ "$expected" = "$actual" ] || die "checksum mismatch for ${IMAGE_FILE}"
    mv "${BASE_IMAGE}.part" "$BASE_IMAGE"
    log "image verified (sha256 ${actual})"
else
    log "using cached image ${BASE_IMAGE}"
fi

# --- 2. seed ISO ---------------------------------------------------------------
OUT_DIR="$BUILD_DIR" SEED_ISO="$SEED_ISO" "${SCRIPT_DIR}/build-seed.sh"

# --- 3. VM disk ----------------------------------------------------------------
if [ -f "$DISK" ]; then
    die "${DISK} already exists; run '$0 destroy ${PROVIDER}' first for a clean VM"
fi
# Copy-on-write overlay on top of the pristine cloud image, grown to VM_DISK_GB.
# The cloud image grows its root partition to fill the disk on first boot.
qemu-img create -q -f qcow2 -F qcow2 -b "$BASE_IMAGE" "$DISK" "${VM_DISK_GB}G"
log "disk ${DISK} (${VM_DISK_GB} GB)"

# --- 4. boot -------------------------------------------------------------------
case "$PROVIDER" in
    qemu)
        need qemu-system-x86_64 "sudo apt install qemu-system-x86"
        accel=(-machine accel=tcg)
        if [ -w /dev/kvm ]; then accel=(-enable-kvm -cpu host); else log "WARNING: /dev/kvm not usable, falling back to slow emulation"; fi
        # User-mode networking; host ports forward to the guest.
        qemu-system-x86_64 \
            -name "$VM_HOSTNAME" "${accel[@]}" \
            -smp "$VM_CPUS" -m "$VM_RAM_MB" \
            -drive "file=${DISK},if=virtio,format=qcow2" \
            -drive "file=${SEED_ISO},media=cdrom,readonly=on" \
            -nic "user,model=virtio-net-pci,hostfwd=tcp::${HOST_APP_PORT}-:8080,hostfwd=tcp::${HOST_SSH_PORT}-:22" \
            -display none -serial "file:${CONSOLE_LOG}" \
            -daemonize -pidfile "$QEMU_PID"
        APP_URL="http://localhost:${HOST_APP_PORT}"
        log "qemu VM started (console log: ${CONSOLE_LOG})"
        log "ssh: ssh -p ${HOST_SSH_PORT} ${VM_USER}@localhost"
        ;;

    libvirt)
        need virt-install "sudo apt install virtinst libvirt-daemon-system"
        need virsh "sudo apt install libvirt-clients"
        # The VM gets an address on libvirt's 'default' NAT network, which
        # the host can reach directly, so port 8080 needs no forwarding.
        virt-install \
            --name "$VM_HOSTNAME" \
            --vcpus "$VM_CPUS" --memory "$VM_RAM_MB" \
            --disk "path=${DISK},format=qcow2,bus=virtio" \
            --disk "path=${SEED_ISO},device=cdrom" \
            --os-variant "${OS_VARIANT:-ubuntu24.04}" \
            --network network=default,model=virtio \
            --import --graphics none --noautoconsole
        log "libvirt domain ${VM_HOSTNAME} started (console: virsh console ${VM_HOSTNAME})"
        ip=""
        for _ in $(seq 1 60); do
            ip="$(virsh domifaddr "$VM_HOSTNAME" 2>/dev/null | awk '/ipv4/ {split($4, a, "/"); print a[1]; exit}')"
            [ -n "$ip" ] && break
            sleep 5
        done
        [ -n "$ip" ] || die "VM did not get an IP address; check 'virsh net-list --all'"
        APP_URL="http://${ip}:8080"
        log "VM address ${ip}; ssh: ssh ${VM_USER}@${ip}"
        ;;

    virtualbox)
        need VBoxManage "install VirtualBox"
        VDI="${BUILD_DIR}/${VM_HOSTNAME}.vdi"
        qemu-img convert -O vdi "$DISK" "$VDI"
        rm -f "$DISK"
        VBoxManage createvm --name "$VM_HOSTNAME" --ostype Ubuntu_64 --register >/dev/null
        VBoxManage modifyvm "$VM_HOSTNAME" \
            --cpus "$VM_CPUS" --memory "$VM_RAM_MB" \
            --nic1 nat \
            --natpf1 "app,tcp,,${HOST_APP_PORT},,8080" \
            --natpf1 "ssh,tcp,,${HOST_SSH_PORT},,22" \
            --uart1 0x3F8 4 --uartmode1 file "$CONSOLE_LOG"
        VBoxManage storagectl "$VM_HOSTNAME" --name SATA --add sata --controller IntelAhci
        VBoxManage storageattach "$VM_HOSTNAME" --storagectl SATA --port 0 --device 0 --type hdd --medium "$VDI"
        VBoxManage storageattach "$VM_HOSTNAME" --storagectl SATA --port 1 --device 0 --type dvddrive --medium "$SEED_ISO"
        VBoxManage startvm "$VM_HOSTNAME" --type headless >/dev/null
        APP_URL="http://localhost:${HOST_APP_PORT}"
        log "VirtualBox VM started headless (console log: ${CONSOLE_LOG})"
        log "ssh: ssh -p ${HOST_SSH_PORT} ${VM_USER}@localhost"
        ;;
esac

log "first boot runs cloud-init and setup.sh; this takes several minutes"
log "check: curl ${APP_URL}/health"

# --- 5. optional: wait for the success criterion -------------------------------
if [ "$WAIT" = true ]; then
    log "waiting up to ${WAIT_SECONDS}s for ${APP_URL}/health"
    deadline=$((SECONDS + WAIT_SECONDS))
    until curl -fsS --max-time 5 "${APP_URL}/health" 2>/dev/null; do
        [ "$SECONDS" -lt "$deadline" ] || die "/health did not answer within ${WAIT_SECONDS}s"
        sleep 10
    done
    echo
    log "/health OK at ${APP_URL}"
fi

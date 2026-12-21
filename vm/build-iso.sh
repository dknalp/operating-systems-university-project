#!/usr/bin/env bash
# R1 - Build the unattended installer ISO from the official Ubuntu Server ISO.
#
#   1. downloads ubuntu-24.04.x-live-server-amd64.iso once (SHA-256 checked)
#      or uses ISO_PATH,
#   2. renders the autoinstall config (build-seed.sh),
#   3. writes vm/build/<hostname>-autoinstall.iso: the same ISO plus
#      /nocloud/{user-data,meta-data}, with "autoinstall" added to the boot
#      menu so the installer runs without questions. Boot records (BIOS and
#      UEFI) are copied unchanged from the original ISO.
#
# The resulting ISO can also be attached by hand to a VirtualBox VM.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=vm/vm.conf
. "${SCRIPT_DIR}/vm.conf"

BUILD_DIR="${BUILD_DIR:-${SCRIPT_DIR}/build}"
IMAGE_DIR="${BUILD_DIR}/images"
OUT_ISO="${OUT_ISO:-${BUILD_DIR}/${VM_HOSTNAME}-autoinstall.iso}"

log() { echo "[R1] $*"; }
die() { echo "[R1] ERROR: $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "'$1' is required ($2)"; }

need xorriso "sudo apt install xorriso"
need sha256sum "coreutils"
mkdir -p "$IMAGE_DIR"

# --- 1. Ubuntu Server ISO ------------------------------------------------------
if [ -n "$ISO_PATH" ]; then
    [ -f "$ISO_PATH" ] || die "ISO_PATH not found: ${ISO_PATH}"
    SRC_ISO="$ISO_PATH"
    log "using ${SRC_ISO} (sha256 $(sha256sum "$SRC_ISO" | awk '{print $1}'))"
else
    need curl "to download the Ubuntu Server ISO"
    sums="${IMAGE_DIR}/SHA256SUMS-${UBUNTU_VERSION}"
    curl -fsSL --retry 3 -o "$sums" "${ISO_BASE_URL}/SHA256SUMS" \
        || die "cannot download ${ISO_BASE_URL}/SHA256SUMS"
    if [ -z "$ISO_FILE" ]; then
        ISO_FILE="$(awk '{sub(/^\*/, "", $2); print $2}' "$sums" \
            | grep -E "^ubuntu-${UBUNTU_VERSION//./\\.}(\.[0-9]+)*-live-server-amd64\.iso$" \
            | sort -V | tail -n 1 || true)"
        [ -n "$ISO_FILE" ] || die "no live-server ISO listed in ${ISO_BASE_URL}/SHA256SUMS"
    fi
    expected="$(awk -v f="$ISO_FILE" '{n = $2; sub(/^\*/, "", n)} n == f {print $1}' "$sums")"
    [ -n "$expected" ] || die "${ISO_FILE} is not listed in SHA256SUMS"
    SRC_ISO="${IMAGE_DIR}/${ISO_FILE}"
    if [ -f "$SRC_ISO" ]; then
        log "using cached ${SRC_ISO}"
    else
        log "downloading ${ISO_BASE_URL}/${ISO_FILE} (about 3 GB)"
        curl -fL --progress-bar --retry 3 -C - -o "${SRC_ISO}.part" "${ISO_BASE_URL}/${ISO_FILE}"
        mv "${SRC_ISO}.part" "$SRC_ISO"
    fi
    actual="$(sha256sum "$SRC_ISO" | awk '{print $1}')"
    if [ "$expected" != "$actual" ]; then
        rm -f "$SRC_ISO"
        die "checksum mismatch for ${ISO_FILE}; the file was deleted, run again"
    fi
    log "ISO verified (sha256 ${actual})"
fi

# --- 2. autoinstall config -----------------------------------------------------
OUT_DIR="$BUILD_DIR" SEED_ISO="${BUILD_DIR}/seed.iso" "${SCRIPT_DIR}/build-seed.sh"

# --- 3. boot menu: add "autoinstall" and the config location -------------------
# The same grub.cfg is used for BIOS and UEFI boot of the Ubuntu ISO.
work="${BUILD_DIR}/iso-work"
rm -rf "$work"
mkdir -p "$work/nocloud"
cp "${BUILD_DIR}/user-data" "${BUILD_DIR}/meta-data" "$work/nocloud/"

xorriso -osirrox on -indev "$SRC_ISO" -extract /boot/grub/grub.cfg "$work/grub.cfg" >/dev/null 2>&1 \
    || die "cannot read /boot/grub/grub.cfg from ${SRC_ISO}; is it an Ubuntu Server ISO?"
chmod u+w "$work/grub.cfg"
# "linux /casper/vmlinuz ---" -> "linux /casper/vmlinuz autoinstall ds=... ---"
# (in grub.cfg the ';' must be escaped as '\;')
sed -E -i \
    -e 's#^([[:space:]]*linux[[:space:]]+/casper/[^[:space:]]+)[[:space:]]+---#\1 autoinstall ds=nocloud\\;s=/cdrom/nocloud/ ---#' \
    -e 's#^set timeout=.*#set timeout=5#' \
    "$work/grub.cfg"
grep -q 'autoinstall ds=nocloud' "$work/grub.cfg" \
    || die "boot menu format not recognised; no 'linux /casper/...' line in grub.cfg"

# --- 4. write the new ISO ------------------------------------------------------
rm -f "$OUT_ISO"
log "writing ${OUT_ISO}"
xorriso -indev "$SRC_ISO" -outdev "$OUT_ISO" \
    -map "$work/nocloud" /nocloud \
    -map "$work/grub.cfg" /boot/grub/grub.cfg \
    -boot_image any replay >/dev/null 2>&1 \
    || die "xorriso failed to write ${OUT_ISO}"
chmod 600 "$OUT_ISO"   # contains the password hash, if VM_PASSWORD was set
rm -rf "$work"
log "installer ISO ready: ${OUT_ISO}"

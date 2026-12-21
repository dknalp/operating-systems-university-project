#!/usr/bin/env bash
# R1 - Render the autoinstall config and build a seed ISO (label "cidata").
#
# Renders vm/cloud-init/{user-data,meta-data} into vm/build/. build-iso.sh
# puts these files into the Ubuntu Server ISO. vm/build/seed.iso is only
# for Plan B: attach it next to the unmodified Ubuntu ISO; the installer
# then asks "Continue with autoinstall? (yes|no)" once.
#
# Login options (at least one is required):
#   SSH_PUBKEY_FILE=~/.ssh/id_ed25519.pub   default: first ~/.ssh/id_*.pub found
#   VM_PASSWORD=secret                      console/sudo password (optional)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=vm/vm.conf
. "${SCRIPT_DIR}/vm.conf"

TEMPLATE_DIR="${SCRIPT_DIR}/cloud-init"
OUT_DIR="${OUT_DIR:-${SCRIPT_DIR}/build}"
SEED_ISO="${SEED_ISO:-${OUT_DIR}/seed.iso}"

log() { echo "[R1] $*"; }
die() { echo "[R1] ERROR: $*" >&2; exit 1; }

# --- login credentials -------------------------------------------------------
if [ -z "${SSH_PUBKEY_FILE:-}" ]; then
    for f in "${HOME}/.ssh/id_ed25519.pub" "${HOME}/.ssh/id_ecdsa.pub" "${HOME}/.ssh/id_rsa.pub"; do
        if [ -f "$f" ]; then SSH_PUBKEY_FILE="$f"; break; fi
    done
fi

ssh_keys_block="        ssh_authorized_keys: []"
if [ -n "${SSH_PUBKEY_FILE:-}" ]; then
    [ -f "${SSH_PUBKEY_FILE}" ] || die "SSH key file not found: ${SSH_PUBKEY_FILE}"
    ssh_keys_block="        ssh_authorized_keys:"
    key_count=0
    while IFS= read -r key || [ -n "$key" ]; do
        case "$key" in ''|'#'*) continue ;; esac
        [[ "$key" == *'"'* ]] && die "unexpected quote character in ${SSH_PUBKEY_FILE}"
        ssh_keys_block+=$'\n'"          - \"${key}\""
        key_count=$((key_count + 1))
    done < "${SSH_PUBKEY_FILE}"
    [ "$key_count" -gt 0 ] || die "no key found in ${SSH_PUBKEY_FILE}"
    log "SSH key: ${SSH_PUBKEY_FILE}"
fi

lock_passwd="true"
passwd_line=""
if [ -n "${VM_PASSWORD:-}" ]; then
    command -v openssl >/dev/null || die "openssl is needed to hash VM_PASSWORD"
    hash="$(printf '%s' "${VM_PASSWORD}" | openssl passwd -6 -stdin)"
    lock_passwd="false"
    passwd_line="        passwd: \"${hash}\""
    log "console password: set (stored hashed)"
fi

if [ -z "${SSH_PUBKEY_FILE:-}" ] && [ -z "${VM_PASSWORD:-}" ]; then
    die "no way to log in: create an SSH key (ssh-keygen -t ed25519) or set VM_PASSWORD"
fi

# --- render templates --------------------------------------------------------
# Bash >= 5.2 would expand '&' in replacement strings; keep them literal.
shopt -u patsub_replacement 2>/dev/null || true

render() {
    local text
    text="$(<"$1")"
    text="${text//@@HOSTNAME@@/${VM_HOSTNAME}}"
    text="${text//@@VM_USER@@/${VM_USER}}"
    text="${text//@@KEYBOARD@@/${VM_KEYBOARD}}"
    text="${text//@@INSTANCE_ID@@/${INSTANCE_ID}}"
    text="${text//@@REPO_URL@@/${REPO_URL}}"
    text="${text//@@REPO_REF@@/${REPO_REF}}"
    text="${text//@@PROJECT_DIR@@/${PROJECT_DIR}}"
    text="${text//@@LOCK_PASSWD@@/${lock_passwd}}"
    text="${text//@@PASSWD_LINE@@/${passwd_line}}"
    text="${text//@@SSH_KEYS_BLOCK@@/${ssh_keys_block}}"
    if [[ "$text" =~ @@[A-Z_]+@@ ]]; then
        die "unreplaced placeholder in $1"
    fi
    printf '%s\n' "$text" > "$2"
}

# A new instance-id per build: cloud-init treats the VM as a fresh instance.
INSTANCE_ID="${INSTANCE_ID:-${VM_HOSTNAME}-$(date +%Y%m%d%H%M%S)}"

mkdir -p "${OUT_DIR}"
render "${TEMPLATE_DIR}/user-data" "${OUT_DIR}/user-data"
render "${TEMPLATE_DIR}/meta-data" "${OUT_DIR}/meta-data"
chmod 600 "${OUT_DIR}/user-data"
log "rendered ${OUT_DIR}/user-data and meta-data (instance-id ${INSTANCE_ID})"

# Optional schema check when cloud-init is installed on the host.
if command -v cloud-init >/dev/null 2>&1; then
    if cloud-init schema --config-file "${OUT_DIR}/user-data" >/dev/null 2>&1; then
        log "user-data passed 'cloud-init schema'"
    else
        cloud-init schema --config-file "${OUT_DIR}/user-data" || true
        die "user-data failed the cloud-init schema check"
    fi
fi

# --- build the ISO -----------------------------------------------------------
rm -f "${SEED_ISO}"
if command -v cloud-localds >/dev/null 2>&1; then
    cloud-localds "${SEED_ISO}" "${OUT_DIR}/user-data" "${OUT_DIR}/meta-data"
elif command -v genisoimage >/dev/null 2>&1; then
    genisoimage -quiet -output "${SEED_ISO}" -volid cidata -joliet -rock \
        "${OUT_DIR}/user-data" "${OUT_DIR}/meta-data"
elif command -v mkisofs >/dev/null 2>&1; then
    mkisofs -quiet -output "${SEED_ISO}" -volid cidata -joliet -rock \
        "${OUT_DIR}/user-data" "${OUT_DIR}/meta-data"
elif command -v xorriso >/dev/null 2>&1; then
    xorriso -as mkisofs -quiet -output "${SEED_ISO}" -volid cidata -joliet -rock \
        "${OUT_DIR}/user-data" "${OUT_DIR}/meta-data"
else
    die "no ISO tool found; install one: sudo apt install cloud-image-utils (or genisoimage / xorriso)"
fi

log "seed ISO ready: ${SEED_ISO} (label cidata)"

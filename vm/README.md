# R1 — Installation automation (Ubuntu Server ISO + autoinstall)

Owner: Doğukan Alp Turgut (26MY37008). Backup: R2.

This folder turns a blank VirtualBox VM into `groupNN-srv` without manual steps.
The VM installs Ubuntu Server 24.04 LTS from the official ISO. The installer
(Subiquity) runs unattended because the ISO carries an autoinstall config.
On the first boot of the installed system, cloud-init creates the admin user,
sets the hostname, clones this repository and runs `setup.sh` (R2).

```
Ubuntu Server ISO + autoinstall → install to 25 GB disk → reboot
  → cloud-init: user + hostname → clone repo to /opt/project
  → setup.sh (R2) → Docker Compose up → /health OK on http://VM_IP:8080
```

## Files

| File | Purpose |
|---|---|
| `vm.conf` | VM settings: hostname, user, CPU/RAM/disk, ISO, network, repository |
| `cloud-init/user-data` | Autoinstall template: installer answers + first-boot cloud-init config |
| `cloud-init/meta-data` | NoCloud metadata template (`instance-id`, `local-hostname`) |
| `build-seed.sh` | Renders the templates into `build/` (and `build/seed.iso` for Plan B) |
| `build-iso.sh` | Downloads and verifies the Ubuntu Server ISO, writes `build/groupNN-srv-autoinstall.iso` |
| `create-vm.sh` | Builds the ISO, creates the VirtualBox VM (25 GB disk, bridged) and starts it |

`build/` is created by the scripts and is not committed (see `.gitignore`).

## VM settings (`vm.conf`)

| Setting | Default |
|---|---|
| Hostname | `groupNN-srv` (set the group number: `VM_HOSTNAME=group07-srv`) |
| Admin user | `vmadmin`, member of `sudo` and `docker`, passwordless sudo |
| CPU / RAM / disk | 2 vCPU / 4096 MB / **25 GB** (LVM, root volume uses the whole disk) |
| Installer | Ubuntu Server 24.04.x LTS `live-server-amd64` ISO from releases.ubuntu.com, SHA-256 checked |
| Network | **Bridged adapter**: the VM gets its own IP on the local network |
| Project path in VM | `/opt/project` (cloned from `REPO_URL`, branch `REPO_REF`, default `main`) |
| Published port | `8080` (API) on the VM's IP |

Every value can be overridden from the environment, for example
`VM_HOSTNAME=group07-srv VM_KEYBOARD=tr vm/create-vm.sh`.

The admin user is not called `admin` because Ubuntu already has an `admin`
group, which makes `useradd admin` fail.

### Why bridged and not NAT

With NAT the VM is hidden behind the host: other computers cannot reach
`VM_IP:8080`, which the network test needs. With a bridged adapter the VM is
one more computer on the LAN, with an address from the router's DHCP. The
login screen of the VM shows this address (`groupNN-srv - IP address: ...`).

`VM_NETWORK=nat` is only a fallback for networks that block bridging (for
example some university Wi-Fi). Then the host forwards port 8080 → 8080 and
2222 → 22, and the API is only reachable through the host.

## Requirements on the host

- VirtualBox 7 with `VBoxManage` on the `PATH`
- `curl`, `xorriso` (`sudo apt install xorriso`)
- About 7 GB free in `vm/build/` (original ISO, new ISO, VM disk grows as it is used)
- A login: an SSH key in `~/.ssh/id_ed25519.pub` (or set `SSH_PUBKEY_FILE`), and/or
  `VM_PASSWORD` for console login. Only the password hash goes into the ISO.
  Set `VM_PASSWORD` for the presentation, so that you can log in on the VirtualBox window.

## Usage

```bash
# Create the VM, install Ubuntu Server, wait until GET /health answers
VM_PASSWORD='choose-one' vm/create-vm.sh virtualbox --wait

# Use an ISO you already downloaded
ISO_PATH=~/Downloads/ubuntu-24.04.5-live-server-amd64.iso vm/create-vm.sh

# Bridge a specific host adapter (names: VBoxManage list bridgedifs)
VM_BRIDGE_IF=wlp2s0 vm/create-vm.sh

# Only build the installer ISO (to use in a VM made by hand)
vm/build-iso.sh

# Remove the VM and its disk (the downloaded ISO is kept)
vm/create-vm.sh destroy virtualbox
```

`create-vm.sh` shows the VM window, so the installation can be followed on
screen. `VBOX_START_TYPE=headless` hides it.

The `qemu` provider (`vm/create-vm.sh qemu --wait`) uses the same ISO. It is
only for testing on a Linux host. It uses NAT with port forwards
(`http://localhost:8080`, `ssh -p 2222 vmadmin@localhost`).

### What happens in the VM

1. The VM starts from the ISO (the empty disk cannot boot). GRUB starts
   "Try or Install Ubuntu Server" after 5 seconds with `autoinstall`.
2. The installer partitions the 25 GB disk (LVM), installs Ubuntu Server,
   OpenSSH, git, curl, jq, `docker.io` and `docker-compose-v2`, then reboots.
3. The VM now starts from the disk. cloud-init creates `vmadmin`, sets the
   hostname, runs `vm-provision`: clone to `/opt/project`, run `setup.sh`.
4. `setup.sh` (R2) creates `.env`, runs `docker compose up -d --build` and
   checks `/health`, `/api/games` and `/api/report`.

### Installer ISO in a VM made by hand (VirtualBox GUI)

1. Run `vm/build-iso.sh` (with `VM_PASSWORD` set).
2. New VM: Type Linux, Ubuntu (64-bit), 2 CPUs, 4096 MB, new 25 GB VDI disk.
   Leave "Unattended installation" off.
3. Settings → Network → Adapter 1: **Bridged Adapter**, the host's active adapter.
4. Settings → Storage: attach `vm/build/groupNN-srv-autoinstall.iso` as the optical drive.
5. Settings → System → Boot order: Hard Disk first, then Optical.
6. Start. No input is needed.

## Checking a VM

```bash
ls /var/lib/vm-provision.done          # exists when first-boot provisioning finished
hostname                               # groupNN-srv
id                                     # ... groups=...sudo,docker
lsblk; df -h /                         # 25 GB disk, root about 23 GB
ip -4 -brief addr show                 # LAN address (bridged)
cat /var/log/vm-provision.log          # clone + setup.sh output
docker compose -f /opt/project/compose.yaml ps
```

From another computer on the same network: `bash scripts/test.sh VM_IP`
(or `curl.exe http://VM_IP:8080/health` on Windows).

`/usr/local/sbin/vm-provision` is the first-boot script. It is safe to run
again (`sudo vm-provision`): it updates `/opt/project` to `REPO_REF`, keeps
untracked files such as `.env`, and runs `setup.sh` again.

## Plan B

| Problem | What to do |
|---|---|
| The installer stops at a language screen | The autoinstall config was not found: check that the boot entry has `autoinstall ds=nocloud;s=/cdrom/nocloud/` (press `e` in GRUB). |
| `build-iso.sh` cannot be used (no `xorriso`) | Attach the **unmodified** Ubuntu ISO and `vm/build/seed.iso` (from `vm/build-seed.sh`) as two optical drives. The installer asks `Continue with autoinstall? (yes\|no)`: type `yes`. |
| The installer starts again after the reboot | The boot order is wrong: Hard Disk must come before Optical, or remove the ISO. |
| Bridging does not work on this network | `VM_NETWORK=nat vm/create-vm.sh` and use `http://HOST_IP:8080`. |
| `setup.sh` failed (e.g. no internet) | Fix the cause, then `sudo vm-provision`. |

## Tested

On 2026-12-21 with the `qemu` provider (KVM) and
`ubuntu-24.04.5-live-server-amd64.iso`, from an empty 25 GB disk:

- the installer ran without input from the remastered ISO, rebooted, and the
  VM started from the disk (the ISO stayed attached)
- disk 25 GB, LVM root volume 23 GB; hostname `groupNN-srv`; `vmadmin` in `sudo` and `docker`
- Docker 29.1.3 and Compose 2.40.3 from the Ubuntu archive
- first boot: clone + `setup.sh` finished in about 1 minute; about 7 minutes
  from the start of the VM to `/health` 200
- `/health`, `/api/games`, `/api/games/1`, `/api/report` → 200; `/api/games/999` → 404
- `sudo vm-provision` ran again with exit code 0
- the first test run failed with git's "dubious ownership" error (the
  checkout belongs to `vmadmin`, `setup.sh` runs git as root); fixed with
  `safe.directory` in `vm-provision`, then the clean run above passed

Not tested yet: the `virtualbox` provider (bridged adapter) and the LAN test
from a second computer. Run them on a team laptop with VirtualBox before the
submission. After the first boot the installer turns cloud-init off, so
`cloud-init status` shows `disabled`; this is expected.

# R1 — Installation automation (VM + cloud-init)

Owner: Doğukan Alp Turgut (26MY37008). Backup: R2.

This folder turns a blank machine into `groupNN-srv` without manual steps.
An Ubuntu Server cloud image boots with a seed ISO (volume label `cidata`).
cloud-init reads it on first boot, creates the admin user, sets the hostname,
installs base packages, clones this repository and runs `setup.sh` (R2).

```
first boot → cloud-init reads seed ISO → user + hostname → packages
           → clone repo to /opt/project → setup.sh (R2) → Docker + compose up → /health OK
```

## Files

| File | Purpose |
|---|---|
| `vm.conf` | VM settings: hostname, user, CPU/RAM/disk, image, repository, ports |
| `cloud-init/user-data` | cloud-init config template (user, SSH key, packages, provisioning script) |
| `cloud-init/meta-data` | NoCloud metadata template (`instance-id`, `local-hostname`) |
| `build-seed.sh` | Renders the templates into `build/` and builds `build/seed.iso` (label `cidata`) |
| `create-vm.sh` | Downloads and verifies the Ubuntu image, builds the seed, creates the disk, boots the VM |

`build/` is created by the scripts and is not committed (see `.gitignore`).

## VM settings (`vm.conf`)

| Setting | Default |
|---|---|
| Hostname | `groupNN-srv` (replace `NN` with the group number: `VM_HOSTNAME=group07-srv`) |
| Admin user | `vmadmin`, member of `sudo` and `docker`, passwordless sudo |
| CPU / RAM / disk | 2 vCPU / 4096 MB / 20 GB |
| Image | Ubuntu Server 24.04 LTS (`noble`) cloud image, SHA-256 checked |
| Project path in VM | `/opt/project` (cloned from `REPO_URL`, branch `REPO_REF`, default `main`) |
| Published ports | `8080` (API); SSH on `2222` with the qemu and VirtualBox providers |

Every value can be overridden from the environment, for example
`VM_HOSTNAME=group07-srv VM_RAM_MB=2048 vm/create-vm.sh`.

The admin user is not called `admin` because Ubuntu cloud images already
have an `admin` group, which makes cloud-init's `useradd admin` fail.

## Requirements on the host

- Linux with KVM (`/dev/kvm`), or VirtualBox
- `curl`, `qemu-img` (`sudo apt install qemu-utils`)
- An ISO tool: `sudo apt install cloud-image-utils` (or `genisoimage` / `xorriso`)
- A provider:
  - `qemu`: `sudo apt install qemu-system-x86`
  - `libvirt`: `sudo apt install virtinst libvirt-daemon-system`
  - `virtualbox`: VirtualBox with `VBoxManage` on the `PATH`
- A login: an SSH key in `~/.ssh/id_ed25519.pub` (or set `SSH_PUBKEY_FILE`), and/or
  `VM_PASSWORD` for console login. Only the password hash goes into the ISO.

## Usage

```bash
# Build only the seed ISO (to attach to a VM made by hand)
vm/build-seed.sh

# Create and boot the VM, then wait until GET /health answers
vm/create-vm.sh qemu --wait          # or: libvirt | virtualbox

# Remove the VM, its disk and the seed ISO (the downloaded image is kept)
vm/create-vm.sh destroy qemu
```

Where the API answers:

| Provider | URL | SSH |
|---|---|---|
| `qemu` | `http://localhost:8080` (host port forward) | `ssh -p 2222 vmadmin@localhost` |
| `virtualbox` | `http://localhost:8080` (NAT port forward) | `ssh -p 2222 vmadmin@localhost` |
| `libvirt` | `http://<vm-ip>:8080` (the script prints the IP) | `ssh vmadmin@<vm-ip>` |

To reach the API from another computer, use a bridged network instead of NAT,
or forward the host's port 8080.

With libvirt (`qemu:///system`), the `libvirt-qemu` user must be able to read
`vm/build/`. If the repository is in your home folder, give it access, for
example `setfacl -m u:libvirt-qemu:x ~`.

### Seed ISO on a VM made by hand

1. Create a VM with the settings above from the Ubuntu cloud image
   (`noble-server-cloudimg-amd64.img`; convert it with `qemu-img convert -O vdi`
   for VirtualBox) and grow its disk to 20 GB.
2. Run `vm/build-seed.sh` and attach `vm/build/seed.iso` as a CD-ROM.
3. Forward or expose port 8080 and boot.

## Checking a VM

```bash
cloud-init status --wait --long        # done, datasource NoCloud [seed=/dev/sr0]
hostname                               # groupNN-srv
id                                     # ... groups=...sudo,docker
cat /var/log/vm-provision.log          # clone + setup.sh output
sudo cat /var/log/cloud-init-output.log
```

`/usr/local/sbin/vm-provision` is the first-boot script. It is safe to run
again (`sudo vm-provision`): it updates `/opt/project` to `REPO_REF`, keeps
untracked files such as `.env`, and runs `setup.sh` again.

## Plan B

| Problem | What to do |
|---|---|
| cloud-init does not read the seed | `blkid` in the VM must show `LABEL="cidata"`; the files must be named exactly `user-data` and `meta-data`. Otherwise log in on the console (`VM_PASSWORD`), clone the repository and run `sudo bash setup.sh`. |
| A disk is reused with a new seed | Each `build-seed.sh` run writes a new `instance-id`, so cloud-init runs again. |
| `setup.sh` failed (e.g. no internet) | Fix the cause, then `sudo vm-provision`. |

## Tested

On 2026-12-16 with the `qemu` provider (KVM, Ubuntu 24.04 cloud image):

- `cloud-init status`: `done`, no errors, datasource `NoCloud [seed=/dev/sr0]`
- hostname `groupNN-srv`, user `vmadmin` in `sudo` and `docker`, root disk 19 GB usable
- repository cloned to `/opt/project`; `setup.sh` (R2) installed Docker 29.10.2 and Compose v5.8.1
- `docker ps` works for `vmadmin` without sudo
- `sudo vm-provision` ran again with exit code 0
- port 8080 inside the VM was reachable from the host (test container, HTTP 200)

The API `/health` check could not be run yet, because `compose.yaml` and
`db/init.sql` (R4) and the compose step of `setup.sh` (R2) are not in `main` yet.
The libvirt and VirtualBox providers were not tested.

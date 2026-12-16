# R2 — Environment Provisioning & Automation (`setup.sh`)

This document describes the R2 infrastructure setup, Docker environment configuration, and idempotent deployment automation implemented in `setup.sh` for the Ubuntu VM.

## Overview

`setup.sh` automates the full host-to-application setup flow so the project can be deployed reliably on a clean Ubuntu server or re-run safely during updates:

- **R1 (Repository Sync):** Installs `git` if missing and clones or fast-forward pulls the repository into `/opt/project`.
- **R2 (Docker & Environment):** Installs `docker.io` and `docker-compose-plugin`, enables and starts the `docker` systemd service, adds the target user to the `docker` group, and generates `.env` with `DB_PASSWORD` if not already present.
- **R3 / R4 Integration:** Detects upstream `compose.yaml` and `db/init.sql` files if merged into the repository (falling back to local R4-compatible configurations when absent), builds and launches the `db` (PostgreSQL 17) and `app` (.NET 10 Minimal API) containers, and verifies HTTP `200` on `/health` as well as `/api/games` and `/api/report`.

## Key Files & Paths

| Path | Purpose |
|---|---|
| `/opt/project/setup.sh` | Idempotent provisioning and deployment script |
| `/opt/project/.env` | Local environment variables (`DB_PASSWORD`, excluded from Git) |
| `/opt/project/compose.yaml` | Docker Compose definition for `db` and `app` services |
| `/var/log/project-setup.log` | Persistent execution log appended on every run |

## Usage

Run the setup script with root privileges from `/opt/project`:

```bash
chmod +x /opt/project/setup.sh
sudo bash /opt/project/setup.sh

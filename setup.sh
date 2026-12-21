#!/usr/bin/env bash
set -euo pipefail

REPO_URL="https://github.com/dknalp/operating-systems-university-project.git"
PROJECT_DIR="/opt/project"
APP_DIR="$PROJECT_DIR/app"
DB_DIR="$PROJECT_DIR/db"
COMPOSE_FILE="$PROJECT_DIR/compose.yaml"
ENV_FILE="$PROJECT_DIR/.env"
LOG_FILE="/var/log/project-setup.log"

if [ "${EUID}" -ne 0 ]; then
  echo "ERROR: Please run this script as root or with sudo." >&2
  exit 1
fi

mkdir -p "$(dirname "$LOG_FILE")"
exec > >(tee -a "$LOG_FILE") 2>&1

echo "=== [$(date -u +"%Y-%m-%dT%H:%M:%SZ")] Starting project setup ==="

TARGET_USER="${SUDO_USER:-${USER:-root}}"
DEFAULT_DB_PASSWORD="ProjectDbPass123"

# Helper to run apt-get only when needed
APT_UPDATED=0
ensure_packages() {
  local missing=()
  for pair in "$@"; do
    local cmd="${pair%%:*}"
    local pkg="${pair##*:}"
    if ! command -v "$cmd" >/dev/null 2>&1; then
      missing+=("$pkg")
    fi
  done

  if [ "${#missing[@]}" -gt 0 ]; then
    if [ "$APT_UPDATED" -eq 0 ]; then
      apt-get update -y
      APT_UPDATED=1
    fi
    apt-get install -y --no-install-recommends "${missing[@]}"
  fi
}

# --- R1: Repository provisioning (idempotent) ---
echo "[R1] Ensuring git, curl, and ca-certificates are installed..."
ensure_packages "git:git" "curl:curl" "update-ca-certificates:ca-certificates"

echo "[R1] Syncing repository at $PROJECT_DIR..."
if [ ! -d "$PROJECT_DIR/.git" ]; then
  git clone "$REPO_URL" "$PROJECT_DIR"
else
  # Remove untracked fallback files before pulling so future R4 commits never collide
  for rel_path in compose.yaml db/init.sql; do
    if [ -e "$PROJECT_DIR/$rel_path" ] && ! git -c safe.directory="$PROJECT_DIR" -C "$PROJECT_DIR" ls-files --error-unmatch "$rel_path" >/dev/null 2>&1; then
      rm -f "$PROJECT_DIR/$rel_path"
    fi
  done

  git -c safe.directory="$PROJECT_DIR" -C "$PROJECT_DIR" fetch --all --prune
  git -c safe.directory="$PROJECT_DIR" -C "$PROJECT_DIR" pull --ff-only origin main \
    || git -c safe.directory="$PROJECT_DIR" -C "$PROJECT_DIR" pull --ff-only
fi

# --- R2: Docker & Compose setup + .env creation (idempotent) ---
install_docker_repo() {
  ensure_packages "curl:curl" "gpg:gnupg" "update-ca-certificates:ca-certificates"

  . /etc/os-release
  local repo_id=""
  local repo_codename=""

  case "${ID:-}" in
    ubuntu|debian)
      repo_id="$ID"
      repo_codename="${VERSION_CODENAME:-}"
      ;;
    *)
      if [[ "${ID_LIKE:-}" == *ubuntu* ]] && [ -n "${UBUNTU_CODENAME:-}" ]; then
        repo_id="ubuntu"
        repo_codename="$UBUNTU_CODENAME"
      elif [[ "${ID_LIKE:-}" == *debian* ]] && [ -n "${DEBIAN_CODENAME:-}" ]; then
        repo_id="debian"
        repo_codename="$DEBIAN_CODENAME"
      else
        echo "[R2] ERROR: Unsupported OS for automatic Docker apt install (ID=${ID:-unknown}). Please install Docker & Compose manually." >&2
        exit 1
      fi
      ;;
  esac

  if [ -z "$repo_codename" ]; then
    echo "[R2] ERROR: Could not determine OS codename from /etc/os-release." >&2
    exit 1
  fi

  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL "https://download.docker.com/linux/${repo_id}/gpg" -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc

  cat <<EOF > /etc/apt/sources.list.d/docker.list
deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/${repo_id} ${repo_codename} stable
EOF

  apt-get update -y
  APT_UPDATED=1
}

echo "[R2] Checking Docker and Compose installation..."
if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  echo "[R2] Docker and Compose v2 are already installed; skipping installation."
elif command -v docker >/dev/null 2>&1; then
  echo "[R2] Docker is installed, but 'docker compose' v2 is missing; installing Compose plugin..."
  if [ "$APT_UPDATED" -eq 0 ]; then
    apt-get update -y
    APT_UPDATED=1
  fi
  if ! apt-get install -y --no-install-recommends docker-compose-plugin >/dev/null 2>&1 \
     && ! apt-get install -y --no-install-recommends docker-compose-v2 >/dev/null 2>&1; then
    install_docker_repo
    apt-get install -y --no-install-recommends docker-compose-plugin
  fi
else
  echo "[R2] Docker missing; installing via Docker's official apt repository..."
  install_docker_repo
  apt-get install -y --no-install-recommends docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi

echo "[R2] Ensuring docker service is running..."
if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
  systemctl enable --now docker
elif command -v service >/dev/null 2>&1; then
  service docker start || true
fi

if ! docker info >/dev/null 2>&1; then
  echo "[R2] ERROR: Docker daemon is not running or not reachable." >&2
  exit 1
fi

if id "$TARGET_USER" >/dev/null 2>&1 && [ "$TARGET_USER" != "root" ]; then
  usermod -aG docker "$TARGET_USER" || true
fi

echo "[R2] Ensuring .env exists with DB_PASSWORD..."
if [ ! -f "$ENV_FILE" ]; then
  if [ -f "$PROJECT_DIR/.env.example" ]; then
    cp "$PROJECT_DIR/.env.example" "$ENV_FILE"
    if grep -q '^DB_PASSWORD=' "$ENV_FILE"; then
      sed -i "s/^DB_PASSWORD=.*/DB_PASSWORD=${DEFAULT_DB_PASSWORD}/" "$ENV_FILE"
    else
      printf '\nDB_PASSWORD=%s\n' "$DEFAULT_DB_PASSWORD" >> "$ENV_FILE"
    fi
  else
    printf 'DB_PASSWORD=%s\n' "$DEFAULT_DB_PASSWORD" > "$ENV_FILE"
  fi
elif ! grep -qE '^DB_PASSWORD=.+$' "$ENV_FILE"; then
  if grep -q '^DB_PASSWORD=' "$ENV_FILE"; then
    sed -i "s/^DB_PASSWORD=.*/DB_PASSWORD=${DEFAULT_DB_PASSWORD}/" "$ENV_FILE"
  else
    printf '\nDB_PASSWORD=%s\n' "$DEFAULT_DB_PASSWORD" >> "$ENV_FILE"
  fi
fi
chmod 600 "$ENV_FILE"

# --- R3 / R4: Use R4's compose.yaml & db/init.sql if present, else fallback ---
mkdir -p "$DB_DIR"

if [ -f "$DB_DIR/init.sql" ]; then
  echo "[R4] Found db/init.sql in repo; using it."
else
  echo "[Fallback] db/init.sql not found; creating local fallback."
  cat <<'EOF' > "$DB_DIR/init.sql"
CREATE TABLE IF NOT EXISTS developers (
    id INTEGER PRIMARY KEY,
    name VARCHAR(100) NOT NULL
);

CREATE TABLE IF NOT EXISTS games (
    id INTEGER PRIMARY KEY,
    name VARCHAR(100) NOT NULL,
    price DECIMAL(10,2) NOT NULL,
    developer_id INTEGER NOT NULL REFERENCES developers(id)
);

INSERT INTO developers (id, name) VALUES
    (1, 'Aetherworks'),
    (2, 'Ironclad Foundry'),
    (3, 'Starlight Interactive'),
    (4, 'Cinder & Pine'),
    (5, 'Cobalt Horizon'),
    (6, 'Kestrel Forge'),
    (7, 'Velvet Pixel'),
    (8, 'Northwind Digital'),
    (9, 'Obsidian Loom'),
    (10, 'Sunburst Mechanics')
ON CONFLICT (id) DO NOTHING;

INSERT INTO games (id, name, price, developer_id) VALUES
    (1, 'Skyward Drift', 19.99, 1),
    (2, 'Bastion Protocol', 29.99, 2),
    (3, 'Astral Courier', 14.99, 3),
    (4, 'Timberline Echo', 24.99, 4),
    (5, 'Cobalt Vanguard', 39.99, 5),
    (6, 'Kestrel Gambit', 12.99, 6),
    (7, 'Neon Nocturne', 17.99, 7),
    (8, 'Frostbound Harbor', 34.99, 8),
    (9, 'Loom of Tides', 22.99, 9),
    (10, 'Solstice Relay', 9.99, 10)
ON CONFLICT (id) DO NOTHING;
EOF
fi

if [ -f "$COMPOSE_FILE" ]; then
  echo "[R4] Found compose.yaml in repo; using it."
else
  echo "[Fallback] compose.yaml not found; creating local fallback matching R4 spec."
  cat <<'EOF' > "$COMPOSE_FILE"
services:
  db:
    image: postgres:17
    environment:
      POSTGRES_DB: projectdb
      POSTGRES_USER: project
      POSTGRES_PASSWORD: ${DB_PASSWORD:?DB_PASSWORD is missing, create the .env file}
    volumes:
      - pgdata:/var/lib/postgresql/data
      - ./db/init.sql:/docker-entrypoint-initdb.d/init.sql:ro
    healthcheck:
      test: ["CMD", "pg_isready", "-h", "127.0.0.1", "-U", "project", "-d", "projectdb"]
      interval: 5s
      timeout: 3s
      retries: 10
      start_period: 10s
    restart: unless-stopped

  app:
    build: ./app
    environment:
      ConnectionStrings__Main: "Host=db;Database=projectdb;Username=project;Password=${DB_PASSWORD}"
    ports:
      - "8080:8080"
    depends_on:
      db:
        condition: service_healthy
    restart: unless-stopped

volumes:
  pgdata:
EOF
fi

if [ -d "$APP_DIR" ] && [ -f "$APP_DIR/Dockerfile" ]; then
  echo "[R3] Building and starting services with $COMPOSE_FILE..."
  docker compose -f "$COMPOSE_FILE" up -d --build

  echo "[R3] Waiting for http://localhost:8080/health to return HTTP 200..."
  READY=0
  for _ in $(seq 1 30); do
    STATUS=$(curl -s -o /dev/null -w "%{http_code}" http://localhost:8080/health || true)
    if [ "$STATUS" = "200" ]; then
      READY=1
      break
    fi
    sleep 2
  done

  if [ "$READY" -ne 1 ]; then
    echo "[R3] ERROR: /health did not return 200. Container status and logs:"
    docker compose -f "$COMPOSE_FILE" ps
    docker compose -f "$COMPOSE_FILE" logs --tail=50
    exit 1
  fi

  echo "[R3] /health is 200. Checking /api/games and /api/report..."
  curl -sf http://localhost:8080/api/games >/dev/null
  curl -sf http://localhost:8080/api/report >/dev/null
else
  echo "[R3] WARNING: $APP_DIR/Dockerfile not found; skipping compose up."
fi

if id "$TARGET_USER" >/dev/null 2>&1; then
  chown -R "$TARGET_USER:$TARGET_USER" "$PROJECT_DIR" || true
fi

echo "=== [$(date -u +"%Y-%m-%dT%H:%M:%SZ")] Setup completed cleanly ==="

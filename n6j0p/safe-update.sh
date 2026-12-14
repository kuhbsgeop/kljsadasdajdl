#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="${INSTALL_DIR:-}"
if [ -z "$ROOT_DIR" ] || [ ! -f "$ROOT_DIR/.env" ]; then
  ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fi
if [ ! -f "$ROOT_DIR/.env" ] && [ -f /opt/3xui-selfhost-kit/.env ]; then
  ROOT_DIR=/opt/3xui-selfhost-kit
fi
cd "$ROOT_DIR"

[ -f .env ] || { echo ".env not found. Run install.sh first." >&2; exit 1; }

mkdir -p runtime data/backups
chmod 700 runtime data/backups
exec 9>runtime/auto-maintenance.lock
flock -n 9 || { echo "Another maintenance/update is active; retry later." >&2; exit 1; }

ts="$(date +%Y%m%d-%H%M%S)"
log_file="$ROOT_DIR/runtime/safe-update.log"
run_file="$ROOT_DIR/runtime/safe-update-run.sh"

if [ -f data/db/x-ui.db ]; then
  (umask 077; python3 - "data/backups/x-ui-before-update-${ts}.db" <<'PYBACKUP'
import sqlite3, sys
with sqlite3.connect("file:data/db/x-ui.db?mode=ro", uri=True) as src:
    with sqlite3.connect(sys.argv[1]) as dst:
        src.backup(dst)
        if dst.execute("PRAGMA integrity_check").fetchone()[0] != "ok":
            raise RuntimeError("database backup failed integrity check")
PYBACKUP
  )
fi
cp -p .env "data/backups/env-before-update-${ts}.txt"
if [ -s site/sub/config/3.5.yaml ]; then
  cp -p site/sub/config/3.5.yaml "data/backups/rules-before-update-${ts}.yaml"
fi
chmod 600 data/backups/*"${ts}"* 2>/dev/null || true

cat > "$run_file" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$0")/.."
REPO_RAW_BASE="${REPO_RAW_BASE:-https://raw.githubusercontent.com/kuhbsgeop/kljsadasdajdl/main}"
[ -f .env ] && {
  set -a
  . ./.env
  set +a
}

repo_source_path() {
  case "$1" in
    scripts/*) printf 'n6j0p/%s' "${1#scripts/}" ;;
    site/*) printf 'k4q8c/%s' "${1#site/}" ;;
    caddy/*) printf 'a9f2x/%s' "${1#caddy/}" ;;
    subconfig-api/*) printf 'u3t7w/%s' "${1#subconfig-api/}" ;;
    *) printf '%s' "$1" ;;
  esac
}

download_kit_file() {
  local src="$1"
  local dst="$2"
  local tmp
  mkdir -p "$(dirname "$dst")"
  tmp="$(mktemp)"
  if ! curl -fsSL "${REPO_RAW_BASE}/$(repo_source_path "$src")" -o "$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  mv "$tmp" "$dst"
}

sync_kit_files() {
  local files=(
    "one-click.sh"
    "compose.yaml"
    "scripts/manage.sh"
    "scripts/apply-presets.sh"
    "scripts/domain-cert.sh"
    "scripts/subscription.sh"
    "scripts/xui-builtin-subscription.sh"
    "scripts/mask-site.sh"
    "scripts/protocol-guard.sh"
    "scripts/security-check.sh"
    "scripts/docker-supervisor.sh"
    "scripts/docker-rc-service.sh"
    "scripts/docker-rc-update.sh"
    "scripts/open-ports.sh"
    "scripts/amazon-global.sh"
    "scripts/amazon-global.py"
    "scripts/rustdesk.sh"
    "scripts/network-check.sh"
    "scripts/reconcile.sh"
    "scripts/safe-update.sh"
    "scripts/auto-maintenance.sh"
    "scripts/host-health.sh"
    "scripts/host-cleanup.sh"
    "scripts/cleanup-backups.py"
    "scripts/upgrade-clash-rules.py"
    "scripts/subconfig-api.py"
    "scripts/sync_rules_names.py"
    "subconfig-api/Dockerfile"
    "subconfig-api/requirements.txt"
    "scripts/start-services.sh"
    "scripts/menu.sh"
    "caddy/Caddyfile"
    "site/index.html"
    "site/forward/index.html"
    "README.md"
    "SECURITY.md"
  )
  local f
  for f in "${files[@]}"; do
    download_kit_file "$f" "$f" || return 1
  done
  echo "Preserving uploaded subscription rules: site/sub/config/3.5.yaml"
  chmod +x one-click.sh scripts/*.sh
}

{
  echo "===== safe update started $(date -u +%FT%TZ) ====="
  echo "Current containers:"
  docker compose ps || true
  echo
  echo "Syncing latest 3xui-selfhost-kit scripts..."
  if ! sync_kit_files; then
    echo "Kit script sync failed; aborting before container recreation."
    exit 1
  fi
  for required in scripts/docker-supervisor.sh scripts/docker-rc-service.sh scripts/docker-rc-update.sh; do
    if [ ! -s "$required" ] || [ ! -x "$required" ]; then
      echo "Required Docker panel-updater compatibility file is missing: $required"
      exit 1
    fi
  done
  ./scripts/host-health.sh --install || echo "WARNING: host resource protection not fully configured."
  ./scripts/host-cleanup.sh --install || echo "WARNING: automatic housekeeping not fully configured."
  mkdir -p runtime/docker-init
  if [ ! -f runtime/docker-init/x-ui ]; then
    cat > runtime/docker-init/x-ui <<'INIT_EOF'
#!/bin/sh
# Placeholder required by the upstream Docker web updater's Alpine check.
exit 0
INIT_EOF
  fi
  chmod 700 runtime/docker-init runtime/docker-init/x-ui
  echo
  echo "Pulling latest official 3X-UI image..."
  docker compose pull 3xui
  echo
  echo "Starting/recreating 3X-UI..."
  docker compose up -d 3xui || docker start "${XUI_CONTAINER:-3xui}" || true
  sleep 8
  container="${XUI_CONTAINER:-3xui}"
  if ! docker inspect -f '{{.State.Running}}' "$container" 2>/dev/null | grep -qx true; then
    echo "3x-ui container is not running after the update; recent logs follow:"
    docker logs --tail=100 "$container" 2>&1 || true
    exit 1
  fi
  entrypoint="$(docker inspect -f '{{json .Config.Entrypoint}}' "$container" 2>/dev/null || true)"
  if [[ "$entrypoint" != *3xui-supervisor* ]] || ! docker exec "$container" sh -c 'test -x /usr/local/bin/rc-service && test -x /usr/local/bin/rc-update && test -f /etc/init.d/x-ui'; then
    echo "The new Docker updater compatibility layer was not applied; refusing to report success."
    echo "Check compose.yaml, the runtime/docker-init mount, and the 3x-ui container logs."
    docker logs --tail=100 "$container" 2>&1 || true
    exit 1
  fi
  echo "Docker panel-update compatibility is active (no host Docker socket is mounted)."
  echo
  echo "Reconciling local hardening, domains, subscriptions, and protocols..."
  ./scripts/reconcile.sh
  echo
  echo "Running security self-check (report only; warnings do not block the update)..."
  ./scripts/security-check.sh || true
  ./scripts/auto-maintenance.sh --install || true
  echo "===== safe update completed $(date -u +%FT%TZ) ====="
} >> runtime/safe-update.log 2>&1
EOF
chmod +x "$run_file"

nohup "$run_file" >/dev/null 2>&1 &

echo "Safe update started in background."
echo "Backup:"
echo "  data/backups/x-ui-before-update-${ts}.db"
echo "  data/backups/env-before-update-${ts}.txt"
echo "  data/backups/rules-before-update-${ts}.yaml"
echo "Log:"
echo "  $log_file"
echo
echo "Watch:"
echo "  tail -f $log_file"

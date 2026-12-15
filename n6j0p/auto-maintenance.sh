#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"
[ -f .env ] || { echo "Missing installation .env" >&2; exit 1; }
set -a
. ./.env
set +a
log() { printf '[maintenance] %s %s\n' "$(date -u +%FT%TZ)" "$*"; }

if [ "${1:-}" = "--install" ]; then
  if [ "${ENABLE_AUTO_MAINTENANCE:-1}" != "1" ]; then
    systemctl disable --now 3xui-auto-maintenance.timer 2>/dev/null || true
    exit 0
  fi
  command -v systemctl >/dev/null || { log "systemd unavailable; maintenance timer not installed"; exit 1; }
  [[ "$ROOT_DIR" =~ ^/[a-zA-Z0-9_./-]+$ ]] || { log "Unsupported installation path"; exit 1; }
  cat > /etc/systemd/system/3xui-auto-maintenance.service <<EOF
[Unit]
Description=3x-ui managed image and security maintenance
After=network-online.target docker.service
Wants=network-online.target
[Service]
Type=oneshot
ExecStart=/bin/bash $ROOT_DIR/scripts/auto-maintenance.sh
TimeoutStartSec=900
EOF
  cat > /etc/systemd/system/3xui-auto-maintenance.timer <<'EOF'
[Unit]
Description=Daily 3x-ui maintenance
[Timer]
OnCalendar=*-*-* 04:30:00
RandomizedDelaySec=30m
Persistent=true
[Install]
WantedBy=timers.target
EOF
  systemctl daemon-reload
  systemctl enable --now 3xui-auto-maintenance.timer
  if [ "${ENABLE_UNATTENDED_UPGRADES:-1}" = "1" ] && command -v apt-get >/dev/null; then
    systemctl enable --now apt-daily.timer apt-daily-upgrade.timer
  fi
  log "Daily maintenance enabled; kernel/security packages use the OS unattended-upgrades service. No automatic reboot is requested."
  exit 0
fi

[ "${ENABLE_AUTO_MAINTENANCE:-1}" = "1" ] || exit 0
mkdir -p runtime data/backups
chmod 700 runtime data/backups
exec 9>runtime/auto-maintenance.lock
flock -n 9 || { log "Maintenance already running"; exit 0; }

if [ "${1:-}" != "--check" ] && [ -f scripts/upgrade-clash-rules.py ]; then
  log "Refreshing managed Clash app/geosite, CN/GFW rule data (subscription config only; no panel/core restart)."
  if ! timeout 300 python3 scripts/upgrade-clash-rules.py --refresh; then
    log "Clash rule refresh did not complete; last-known-good data/config remain in place where available."
  fi
fi

container="${XUI_CONTAINER:-3xui}"
image="${XUI_IMAGE:-ghcr.io/mhsanaei/3x-ui:latest}"
# Do not replace a custom or pinned image with a different release channel.
if [ "$image" != "ghcr.io/mhsanaei/3x-ui:latest" ]; then
  log "Custom/pinned image: automatic panel image replacement skipped."
  exit 0
fi

health() {
  local token base
  token="${XUI_API_TOKEN:-}"
  [ -n "$token" ] || return 1
  base="http://127.0.0.1:${PANEL_PORT:-2053}/${WEB_BASE_PATH:-panel}"
  base="${base%/}"
  docker inspect -f '{{.State.Running}}' "$container" 2>/dev/null | grep -qx true || return 1
  curl -fsS --connect-timeout 3 --max-time 8 -H "Authorization: Bearer $token" "$base/panel/api/server/status" | jq -e '.success == true' >/dev/null || return 1
  docker exec "$container" sh -c 'cd /app && for b in bin/xray-*; do if [ -x "$b" ] && [ -f "$b" ]; then "$b" run -test -config bin/config.json >/dev/null 2>&1 && exit 0; fi; done; exit 1' || return 1
  docker top "$container" | grep -q '[x]ray-'
}

wait_health() {
  local i
  for i in $(seq 1 24); do
    if health; then return 0; fi
    sleep 3
  done
  return 1
}

if [ -f /var/run/reboot-required ]; then
  log "OS security updates require a reboot; schedule a maintenance window."
fi
if [ "${1:-}" != "--check" ] && [ -x scripts/security-check.sh ]; then
  log "Running the security audit (report only)."
  timeout 60 scripts/security-check.sh || log "Security audit reported warnings or did not finish."
fi
# An existing healthy installation is a prerequisite, not something to repair blindly.
health || { log "Current panel/core health check failed; no image changes made."; exit 1; }
old_id="$(docker inspect -f '{{.Image}}' "$container")"
log "Checking the configured official container image."
if ! timeout 240 docker pull "$image"; then
  log "Image pull failed or timed out; leaving the running panel untouched."
  exit 1
fi
new_id="$(docker image inspect -f '{{.Id}}' "$image")"
if [ "$old_id" = "$new_id" ]; then
  log "Panel container image is current; no restart."
  exit 0
fi
if [ "${1:-}" = "--check" ]; then
  log "New official image detected; check-only mode, running container unchanged."
  exit 0
fi
if [ -f runtime/auto-maintenance-rejected-image ] && [ "$(cat runtime/auto-maintenance-rejected-image)" = "$new_id" ]; then
  log "This image failed a previous health check; manual review required."
  exit 1
fi
# A writable-layer web update cannot safely be rolled back with only the old image.
if docker diff "$container" | grep -E '^[ACD] /app/(x-ui$|bin/xray-[^/]+$)' >/dev/null; then
  log "Panel/core executable differs from the original image; skipping unattended replacement. Use a supervised update."
  exit 1
fi
stamp="$(date -u +%Y%m%dT%H%M%S)"
backup="data/backups/auto-update-${stamp}.db"
rollback="local/3xui-maintenance-rollback:${stamp}"
docker image tag "$old_id" "$rollback"
python3 - "$backup" <<'PY'
import sqlite3, sys
src = sqlite3.connect('file:data/db/x-ui.db?mode=ro', uri=True)
dst = sqlite3.connect(sys.argv[1])
src.backup(dst)
assert dst.execute('PRAGMA integrity_check').fetchone()[0] == 'ok'
dst.close()
src.close()
PY
cp -p .env "data/backups/auto-update-${stamp}.env"
chmod 600 "$backup" "data/backups/auto-update-${stamp}.env"
log "New image available; database backup created. Recreating only the panel container."
if docker compose up -d --no-deps --force-recreate 3xui && wait_health; then
  log "Panel and bundled core are healthy after update."
  rm -f runtime/auto-maintenance-rejected-image
  exit 0
fi
log "New image failed health checks. Restoring prior image and database."
printf '%s\n' "$new_id" > runtime/auto-maintenance-rejected-image
docker compose stop 3xui
# Preserve the failed database too; never replace a running database.
cp -p data/db/x-ui.db "data/backups/auto-update-failed-${stamp}.db"
rm -f data/db/x-ui.db-wal data/db/x-ui.db-shm
cp -p "$backup" data/db/x-ui.db
XUI_IMAGE="$rollback" docker compose up -d --no-deps --force-recreate 3xui
if wait_health; then
  log "Rollback health check passed. Failed candidate will not be retried automatically."
else
  log "Rollback health check FAILED. Manual recovery required; backups retained."
fi
exit 1

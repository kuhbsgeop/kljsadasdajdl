#!/usr/bin/env bash
# Bounded housekeeping. Never delete live data, volumes, tagged images or keys.
set -Eeuo pipefail
umask 077
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"
log() { printf '[host-cleanup] %s %s\n' "$(date -u +%FT%TZ)" "$*"; }
mode="${1:---daily}"
[[ "$mode" == --install || "$mode" == --daily || "$mode" == --weekly ]] || exit 2
(( EUID == 0 )) || { log "Root required"; exit 1; }
[[ -f .env ]] || { log "Missing installation .env"; exit 1; }
mkdir -p -m 700 runtime data/backups runtime/tmp
chmod 700 runtime data/backups runtime/tmp

if [[ "$mode" == --install ]]; then
  script="$(realpath "$0")"
  [[ "$script" =~ ^/[a-zA-Z0-9_./-]+$ && "$ROOT_DIR" =~ ^/[a-zA-Z0-9_./-]+$ ]] || exit 1
  if command -v logrotate >/dev/null; then
    cat > /etc/logrotate.d/3xui-kit-runtime <<EOF
$ROOT_DIR/runtime/*.log {
    daily
    rotate 7
    maxage 7
    maxsize 5M
    missingok
    notifempty
    compress
    delaycompress
    copytruncate
    su root root
}
EOF
    chmod 644 /etc/logrotate.d/3xui-kit-runtime
    logrotate -d /etc/logrotate.d/3xui-kit-runtime >/dev/null 2>&1 || { log "Invalid project logrotate configuration"; exit 1; }
  else
    log "WARNING: logrotate unavailable; project log rotation not configured"
  fi
  if command -v journalctl >/dev/null && [[ -d /run/systemd/system ]]; then
    mkdir -p /etc/systemd/journald.conf.d
    cat > /etc/systemd/journald.conf.d/90-3xui-retention.conf <<'EOF'
[Journal]
SystemMaxUse=50M
RuntimeMaxUse=50M
MaxRetentionSec=7day
EOF
    chmod 644 /etc/systemd/journald.conf.d/90-3xui-retention.conf
  fi
  if command -v systemctl >/dev/null && [[ -d /run/systemd/system ]]; then
    for cadence in daily weekly; do
      cat > "/etc/systemd/system/3xui-host-cleanup-${cadence}.service" <<EOF
[Unit]
Description=3x-ui ${cadence} housekeeping
[Service]
Type=oneshot
ExecStart=/bin/bash $script --$cadence
TimeoutStartSec=300
Nice=10
IOSchedulingClass=idle
EOF
      if [[ "$cadence" == daily ]]; then calendar='*-*-* 03:15:00'; else calendar='Sun *-*-* 03:00:00'; fi
      cat > "/etc/systemd/system/3xui-host-cleanup-${cadence}.timer" <<EOF
[Unit]
Description=3x-ui ${cadence} housekeeping timer
[Timer]
OnCalendar=$calendar
RandomizedDelaySec=10m
Persistent=true
[Install]
WantedBy=timers.target
EOF
    done
    systemctl daemon-reload
    if systemctl cat logrotate.timer >/dev/null 2>&1; then systemctl enable --now logrotate.timer; fi
    systemctl enable --now 3xui-host-cleanup-daily.timer 3xui-host-cleanup-weekly.timer
  else
    log "WARNING: systemd unavailable; automatic cleanup timer not installed"
  fi
  log "Housekeeping configured; no running services restarted."
  exit 0
fi

# Share the update lock with automatic and manual updates. Skip, don't interrupt.
exec 9>runtime/auto-maintenance.lock
flock -n 9 || { log "Maintenance/update active; cleanup skipped"; exit 0; }
if [[ "$mode" == --weekly ]]; then
  if command -v docker >/dev/null && docker info >/dev/null 2>&1; then
    # Docker protects container-referenced images; tagged rollback images are excluded.
    docker image prune --force --filter 'until=168h'
  fi
  exit 0
fi
if command -v journalctl >/dev/null; then
  # Archived logs only; no forced rotation or restart of journald.
  journalctl --vacuum-time=7d --vacuum-size=50M || log "WARNING: journal vacuum failed"
fi
if command -v apt-get >/dev/null; then
  # apt-get acquires its own cache lock. Never delete lock files.
  timeout 90 apt-get -o DPkg::Lock::Timeout=5 clean || log "APT cache busy or cleanup failed; skipped"
fi
# Only explicitly designated project scratch files; leave arbitrary runtime data alone.
find runtime/tmp -xdev -type f -mtime +3 -delete
python3 scripts/cleanup-backups.py data/backups
log "Daily housekeeping complete."

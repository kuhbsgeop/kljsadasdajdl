#!/usr/bin/env bash
# Non-disruptive host resource protection; no connection flush or service restart.
set -Eeuo pipefail
umask 077
log() { printf '[host-health] %s %s\n' "$(date -u +%FT%TZ)" "$*"; }
capacity() {
  local mem_kib="$1" target
  # Conservative allowance on small VPSes, scaling with available physical RAM.
  if (( mem_kib < 1048576 )); then target=32768
  elif (( mem_kib < 2097152 )); then target=65536
  elif (( mem_kib < 4194304 )); then target=131072
  else target=262144
  fi
  printf '%s\n' "$target"
}
case "${1:---check}" in
  --capacity) [[ "${2:-}" =~ ^[0-9]+$ ]] || exit 2; capacity "$2"; exit ;;
  --install|--check) ;;
  *) exit 2 ;;
esac
ct=/proc/sys/net/netfilter
if [[ "${1:-}" = --install ]]; then
  (( EUID == 0 )) || { log "Root required"; exit 1; }
  if [[ ! -r "$ct/nf_conntrack_max" ]]; then
    modprobe nf_conntrack 2>/dev/null || true
  fi
  if [[ -r "$ct/nf_conntrack_max" ]]; then
    mem="$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)"
    target="$(capacity "$mem")"
    current="$(cat "$ct/nf_conntrack_max")"
    # Never lower an administrator's current or persistent capacity.
    (( current <= target )) || target="$current"
    f=/etc/sysctl.d/99-local-conntrack-capacity.conf
    if [[ -f "$f" ]]; then
      previous="$(awk '$1=="net.netfilter.nf_conntrack_max" && $2=="=" && $3~/^[0-9]+$/ {print $3}' "$f" | sort -n | tail -1)"
      if [[ -n "$previous" ]] && (( previous > target )); then target="$previous"; fi
    fi
    sysctl -w "net.netfilter.nf_conntrack_max=$target" >/dev/null
    tmp="$(mktemp /etc/sysctl.d/.3xui-conntrack.XXXXXX)"
    trap 'rm -f "$tmp"' EXIT
    printf '# Managed connection tracking capacity.\nnet.netfilter.nf_conntrack_max = %s\n' "$target" > "$tmp"
    chmod 644 "$tmp"
    mv "$tmp" "$f"
    trap - EXIT
    log "Connection tracking capacity: $target (no flush)"
  else
    log "WARNING: connection tracking sysctl unavailable; host capacity not configured"
  fi
  if command -v systemctl >/dev/null && [[ -d /run/systemd/system ]]; then
    script="$(realpath "$0")"
    [[ "$script" =~ ^/[a-zA-Z0-9_./-]+$ ]] || exit 1
    cat > /etc/systemd/system/3xui-host-health.service <<EOF
[Unit]
Description=3x-ui host resource checks
[Service]
Type=oneshot
ExecStart=/bin/bash $script --check
TimeoutStartSec=30
EOF
    cat > /etc/systemd/system/3xui-host-health.timer <<'EOF'
[Unit]
Description=Periodic host resource checks
[Timer]
OnBootSec=2min
OnUnitActiveSec=5min
[Install]
WantedBy=timers.target
EOF
    systemctl daemon-reload
    systemctl enable --now 3xui-host-health.timer
  fi
fi
if [[ -r "$ct/nf_conntrack_count" && -r "$ct/nf_conntrack_max" ]]; then
  count="$(cat "$ct/nf_conntrack_count")"; max="$(cat "$ct/nf_conntrack_max")"
  if (( max > 0 )); then
    pct=$((count * 100 / max))
    if (( pct >= 80 )); then log "WARNING: conntrack $count/$max ($pct%)"; else log "conntrack $count/$max ($pct%)"; fi
  fi
fi
awk '/^MemTotal:/ {t=$2} /^MemAvailable:/ {a=$2} END {if(t>0 && a*100/t<10) printf "[host-health] WARNING: available RAM %.1f%%\n", a*100/t}' /proc/meminfo
for flag in -P -Pi; do
  df "$flag" / | awk 'NR==2 {p=$5; sub(/%$/,"",p); if(p>=85) print "[host-health] WARNING: root filesystem block/inode utilization " p "%"}'
done
if command -v journalctl >/dev/null; then
  # Report counts only; never emit source addresses, credentials or traffic logs.
  drops="$(journalctl -k --since '6 minutes ago' --no-pager --grep 'nf_conntrack.*table full' -o cat 2>/dev/null | grep -c 'table full' || true)"
  if (( drops > 0 )); then log "WARNING: $drops recent conntrack exhaustion messages"; fi
  oom="$(journalctl -k --since '6 minutes ago' --no-pager --grep 'Out of memory|oom-kill' -o cat 2>/dev/null | grep -cE 'Out of memory|oom-kill' || true)"
  if (( oom > 0 )); then log "WARNING: $oom recent kernel OOM messages"; fi
fi

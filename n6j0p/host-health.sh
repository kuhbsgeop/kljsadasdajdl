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

ensure_sysctl_minimum() {
  local key="$1" minimum="$2" current
  current="$(sysctl -n "$key" 2>/dev/null || printf 0)"
  [[ "$current" =~ ^[0-9]+$ ]] || { log "WARNING: $key unavailable"; return 1; }
  if (( current < minimum )); then
    sysctl -w "$key=$minimum" >/dev/null || return 1
    current="$minimum"
  fi
  printf '%s = %s\n' "$key" "$current"
}

configure_udp_buffers() {
  local file=/etc/sysctl.d/99-3xui-udp-buffers.conf tmp
  tmp="$(mktemp /etc/sysctl.d/.3xui-udp-buffers.XXXXXX)" || return 1
  if ! {
    printf '# Moderate UDP buffers for bursty Hysteria2 and other UDP traffic.\n'
    ensure_sysctl_minimum net.core.rmem_default 524288
    ensure_sysctl_minimum net.core.rmem_max 16777216
    ensure_sysctl_minimum net.core.wmem_default 524288
    ensure_sysctl_minimum net.core.wmem_max 16777216
    ensure_sysctl_minimum net.core.netdev_max_backlog 4096
  } > "$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  chmod 644 "$tmp"
  mv -f "$tmp" "$file"
  log "UDP socket buffer/backlog minima configured; existing higher values preserved"
}

network_counter_deltas() {
  command -v nstat >/dev/null || return 0
  local state_dir="${HOST_HEALTH_STATE_DIR:-/var/lib/3xui-host-health}"
  local current_file previous_file name value previous delta
  mkdir -p "$state_dir" 2>/dev/null || { log "WARNING: network counter state directory unavailable"; return 0; }
  chmod 700 "$state_dir" 2>/dev/null || true
  current_file="$(mktemp "$state_dir/.nstat.XXXXXX" 2>/dev/null)" || { log "WARNING: network counter snapshot unavailable"; return 0; }
  nstat -az 2>/dev/null | awk '$1 ~ /^(TcpRetransSegs|TcpExtListenDrops|TcpExtListenOverflows|UdpRcvbufErrors|UdpSndbufErrors|IpInDiscards|IpOutDiscards)$/ {print $1, $2}' > "$current_file" || true
  if [[ ! -s "$current_file" ]]; then rm -f "$current_file"; return 0; fi
  previous_file="$state_dir/nstat.previous"
  if [[ -s "$previous_file" ]]; then
    while read -r name value; do
      [[ "$value" =~ ^[0-9]+$ ]] || continue
      previous="$(awk -v key="$name" '$1==key {print $2; exit}' "$previous_file")"
      if [[ "$previous" =~ ^[0-9]+$ ]] && (( value >= previous )); then
        delta=$((value - previous))
      else
        delta="$value"
      fi
      log "network_counter_delta $name=$delta"
      case "$name" in
        UdpRcvbufErrors|UdpSndbufErrors)
          if (( delta >= 50 )); then log "WARNING: $name increased by $delta since previous check"; fi
          ;;
        TcpRetransSegs)
          if (( delta >= 1000 )); then log "WARNING: TCP retransmissions increased by $delta since previous check"; fi
          ;;
        TcpExtListenDrops|TcpExtListenOverflows|IpInDiscards|IpOutDiscards)
          if (( delta >= 10 )); then log "WARNING: $name increased by $delta since previous check"; fi
          ;;
      esac
    done < "$current_file"
  else
    log "network_counter_delta=baseline"
  fi
  mv -f "$current_file" "$previous_file"
  chmod 600 "$previous_file"
}
check_domain_remap_xray_ports() {
  command -v ss >/dev/null || return 0
  local script_dir env_file remaps domain_node_mode entry target from
  local -a mappings
  script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
  env_file="${HOST_HEALTH_ENV_FILE:-$(dirname "$script_dir")/.env}"
  remaps="${DOMAIN_PORT_REMAP:-}"
  domain_node_mode="${DOMAIN_NODE_MODE:-}"
  if [[ -r "$env_file" ]]; then
    if [[ -z "$remaps" ]]; then
      remaps="$(awk -F= '$1=="DOMAIN_PORT_REMAP" {value=substr($0,index($0,"=")+1)} END {print value}' "$env_file" | tr -d '"' | tr -d '[:space:]')"
    fi
    if [[ -z "$domain_node_mode" ]]; then
      domain_node_mode="$(awk -F= '$1=="DOMAIN_NODE_MODE" {value=$2} END {print value}' "$env_file" | tr -d '[:space:]"')"
    fi
  fi
  [[ -n "$remaps" ]] || return 0
  [[ "$domain_node_mode" != 0 ]] || return 0
  IFS=',' read -r -a mappings <<< "$remaps"
  for entry in "${mappings[@]}"; do
    [[ "$entry" == *:* ]] || { log "WARNING: invalid DOMAIN_PORT_REMAP entry ignored"; continue; }
    from="${entry%%:*}"
    target="${entry#*:}"
    if [[ ! "$from" =~ ^[0-9]+$ || ! "$target" =~ ^[0-9]+$ ]] || (( target < 1 || target > 65535 )); then
      log "WARNING: invalid DOMAIN_PORT_REMAP entry ignored"
      continue
    fi
    if ss -H -lntp 2>/dev/null | awk -v port="$target" '$4 ~ (":" port "$") && /xray/ {found=1} END {exit !found}'; then
      log "domain_remap_xray_listener port=$target present"
    else
      log "WARNING: DOMAIN_PORT_REMAP target TCP port $target has no local Xray listener"
    fi
  done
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
  if ! configure_udp_buffers; then
    log "WARNING: UDP socket buffer tuning could not be fully configured"
  fi
  # Enable Linux TCP PLPMTUD black-hole recovery. This only changes TCP
  # packet sizing when path-MTU black-hole symptoms are detected; it does not
  # redirect traffic, open ports, flush conntrack, or restart services.
  mtu_probe="$(sysctl -n net.ipv4.tcp_mtu_probing 2>/dev/null || true)"
  mtu_file=/etc/sysctl.d/99-3xui-tcp-mtu-probing.conf
  if [[ "$mtu_probe" == 0 ]]; then
    sysctl -w net.ipv4.tcp_mtu_probing=1 >/dev/null
    mtu_probe=1
  fi
  if [[ "$mtu_probe" == 1 && ! -f "$mtu_file" ]]; then
    tmp="$(mktemp /etc/sysctl.d/.3xui-tcp-mtu-probing.XXXXXX)"
    printf '# Recover TCP connections from path-MTU black holes.\nnet.ipv4.tcp_mtu_probing = 1\n' > "$tmp"
    chmod 644 "$tmp"
    mv "$tmp" "$mtu_file"
  elif [[ "$mtu_probe" == 1 && -f "$mtu_file" ]]; then
    if ! grep -Eq '^[[:space:]]*net\.ipv4\.tcp_mtu_probing[[:space:]]*=[[:space:]]*1([[:space:]]*(#.*)?)?$' "$mtu_file"; then
      tmp="$(mktemp /etc/sysctl.d/.3xui-tcp-mtu-probing.XXXXXX)"
      printf '# Recover TCP connections from path-MTU black holes.\nnet.ipv4.tcp_mtu_probing = 1\n' > "$tmp"
      chmod 644 "$tmp"
      mv "$tmp" "$mtu_file"
    fi
  fi
  if [[ "$mtu_probe" =~ ^[012]$ ]]; then
    log "TCP path-MTU probing mode: $mtu_probe"
  else
    log "WARNING: net.ipv4.tcp_mtu_probing unavailable"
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
OnUnitActiveSec=1min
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
# Lightweight timestamped diagnostics, without packet payloads or client IPs.
# Record actual core PID so a core restart can be distinguished from a host reboot.
core_pids="$(ps -eo pid=,comm= | awk '$2 ~ /^xray(-|$)/ {printf "%s%s",sep,$1; sep=","}')"
boot_id="$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || printf unknown)"
uptime_s="$(awk '{print int($1)}' /proc/uptime)"
available_kib="$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)"
log "snapshot boot=$boot_id uptime_s=$uptime_s core_pids=${core_pids:-none} available_kib=$available_kib"
# Network checks stay local: do not probe public services or send test traffic to third parties.
log "network_watchdog=local-only"
if command -v ip >/dev/null; then
  default_route="$(ip -4 route show default 2>/dev/null | head -n1)"
  if [[ -n "$default_route" ]]; then
    log "default_route=present"
    iface="$(ip -4 route show default 2>/dev/null | awk 'NR==1 {for(i=1;i<NF;i++) if($i=="dev") {print $(i+1); exit}}')"
    if [[ "$iface" =~ ^[a-zA-Z0-9_.:-]+$ ]] && [ -d "/sys/class/net/$iface/statistics" ]; then
      stats=""
      for key in rx_errors tx_errors rx_dropped tx_dropped; do
        stats+=" $key=$(cat "/sys/class/net/$iface/statistics/$key" 2>/dev/null || printf unknown)"
      done
      carrier="$(cat "/sys/class/net/$iface/carrier" 2>/dev/null || printf unknown)"
      log "network iface=$iface carrier=$carrier$stats"
      [[ "$carrier" != 0 ]] || log "WARNING: default network interface carrier is down"
    else
      log "WARNING: default route exists but its interface could not be identified"
    fi
  else
    log "WARNING: default IPv4 route is missing; no automatic route or firewall changes attempted"
  fi
fi
if command -v ss >/dev/null; then
  xray_tcp_listeners="$(ss -H -lntp 2>/dev/null | grep -ci 'xray' || true)"
  [[ "$xray_tcp_listeners" =~ ^[0-9]+$ ]] || xray_tcp_listeners=0
  log "xray_tcp_listeners=$xray_tcp_listeners"
  if (( xray_tcp_listeners == 0 )); then
    log "WARNING: no Xray TCP listener detected; inspect panel/core state (no blind restart attempted)"
  fi
fi
check_domain_remap_xray_ports

if command -v sysctl >/dev/null; then
  mtu_probe="$(sysctl -n net.ipv4.tcp_mtu_probing 2>/dev/null || printf unavailable)"
  log "tcp_mtu_probing=$mtu_probe"
  udp_buffers=""
  for key in net.core.rmem_default net.core.rmem_max net.core.wmem_default net.core.wmem_max net.core.netdev_max_backlog; do
    value="$(sysctl -n "$key" 2>/dev/null || printf unavailable)"
    udp_buffers+=" ${key##*.}=$value"
  done
  log "udp_buffers${udp_buffers}"
fi
if command -v nstat >/dev/null; then
  counters="$(nstat -az 2>/dev/null | awk '$1 ~ /^(TcpRetransSegs|TcpExtListenDrops|TcpExtListenOverflows|UdpRcvbufErrors|UdpSndbufErrors|IpInDiscards|IpOutDiscards)$/ {printf "%s%s=%s",sep,$1,$2;sep=" "}' || true)"
  log "network_counters ${counters:-unavailable}"
  network_counter_deltas
fi
if command -v journalctl >/dev/null; then
  # Report counts only; never emit source addresses, credentials or traffic logs.
  drops="$(journalctl -k --since '6 minutes ago' --no-pager --grep 'nf_conntrack.*table full' -o cat 2>/dev/null | grep -c 'table full' || true)"
  if (( drops > 0 )); then log "WARNING: $drops recent conntrack exhaustion messages"; fi
  oom="$(journalctl -k --since '6 minutes ago' --no-pager --grep 'Out of memory|oom-kill' -o cat 2>/dev/null | grep -cE 'Out of memory|oom-kill' || true)"
  if (( oom > 0 )); then log "WARNING: $oom recent kernel OOM messages"; fi
fi

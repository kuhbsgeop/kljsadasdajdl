#!/bin/sh
# Minimal x-ui-only rc-service compatibility shim for the Docker updater.
set -eu

[ "${1:-}" = "x-ui" ] || exit 1
action="${2:-}"
supervisor_pid="${XUI_SUPERVISOR_PID:-1}"
state_file="${XUI_SUPERVISOR_STATE_FILE:-/run/3xui-panel-state}"
update_lock="${XUI_SUPERVISOR_UPDATE_LOCK:-/run/3xui-panel-update.lock}"

wait_for_state() {
  wanted="$1"
  attempts="${2:-300}"
  i=0
  while [ "$i" -lt "$attempts" ]; do
    current="$(cat "$state_file" 2>/dev/null || true)"
    [ "$current" = "$wanted" ] && return 0
    sleep 0.1
    i=$((i + 1))
  done
  echo "Timed out waiting for 3x-ui supervisor state: $wanted" >&2
  return 1
}

start_panel() {
  rm -f "$update_lock"
  kill -USR1 "$supervisor_pid"
  wait_for_state running 300
}

stop_panel() {
  printf '%s\n' "$(date +%s)" > "$update_lock"
  kill -USR2 "$supervisor_pid"
  if wait_for_state stopped 450; then
    return 0
  fi
  rm -f "$update_lock"
  kill -USR1 "$supervisor_pid" 2>/dev/null || true
  return 1
}

case "$action" in
  stop)
    stop_panel
    ;;
  start)
    start_panel
    ;;
  restart)
    stop_panel
    start_panel
    ;;
  reload)
    start_panel
    ;;
  status)
    [ "$(cat "$state_file" 2>/dev/null || true)" = running ]
    ;;
  *)
    echo "Unsupported x-ui rc-service action: $action" >&2
    exit 2
    ;;
esac

#!/bin/sh
# PID 1 for the 3x-ui Docker container. The official web updater uses the
# Alpine rc-service lifecycle, while the official image normally runs x-ui
# directly as PID 1 and ships no OpenRC service manager. Keep the panel as a
# supervised child so the updater can stop it, replace /app, and start it
# again without granting the panel access to the host Docker socket.
set -eu

APP_DIR="${XUI_MAIN_FOLDER:-/app}"
PANEL_BINARY="${XUI_PANEL_BINARY:-${APP_DIR}/x-ui}"
DOCKER_ENTRYPOINT="${XUI_DOCKER_ENTRYPOINT:-${APP_DIR}/DockerEntrypoint.sh}"
RUN_DIR="${XUI_SUPERVISOR_RUN_DIR:-/run}"
ENTRYPOINT_MARKER="${XUI_ENTRYPOINT_MARKER:-${RUN_DIR}/3xui-entrypoint-initialized}"
STATE_FILE="${XUI_SUPERVISOR_STATE_FILE:-${RUN_DIR}/3xui-panel-state}"
UPDATE_LOCK="${XUI_SUPERVISOR_UPDATE_LOCK:-${RUN_DIR}/3xui-panel-update.lock}"
UPDATE_TIMEOUT="${XUI_SUPERVISOR_UPDATE_TIMEOUT_SECS:-1800}"

mkdir -p "$RUN_DIR"
export XUI_SUPERVISOR_STATE_FILE="$STATE_FILE"
export XUI_SUPERVISOR_UPDATE_LOCK="$UPDATE_LOCK"
export XUI_SUPERVISOR_PID="$$"
child_pid=""
desired_running=1

write_state() {
  printf '%s\n' "$1" > "${STATE_FILE}.tmp"
  mv -f "${STATE_FILE}.tmp" "$STATE_FILE"
}

start_panel() {
  [ "$desired_running" -eq 1 ] || return 0
  if [ -n "$child_pid" ] && kill -0 "$child_pid" 2>/dev/null; then
    write_state running
    return 0
  fi

  write_state starting
  if [ ! -e "$ENTRYPOINT_MARKER" ] && [ -x "$DOCKER_ENTRYPOINT" ]; then
    : > "$ENTRYPOINT_MARKER"
    "$DOCKER_ENTRYPOINT" &
  else
    [ -x "$PANEL_BINARY" ] || {
      write_state stopped
      echo "3x-ui binary is missing or not executable: $PANEL_BINARY" >&2
      return 1
    }
    "$PANEL_BINARY" &
  fi
  child_pid=$!
  write_state running
}

stop_panel() {
  local pid watchdog
  pid="$child_pid"
  child_pid=""
  write_state stopping
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    kill -TERM "$pid" 2>/dev/null || true
    # Do not let a hung panel block updates forever. It gets 30 seconds for a
    # graceful shutdown, then the supervisor reaps it before /app is changed.
    ( sleep 30; kill -KILL "$pid" 2>/dev/null || true ) &
    watchdog=$!
    wait "$pid" 2>/dev/null || true
    kill "$watchdog" 2>/dev/null || true
    wait "$watchdog" 2>/dev/null || true
  fi
  write_state stopped
}

on_stop() {
  desired_running=0
  stop_panel
}

on_start() {
  desired_running=1
  start_panel || true
}

on_shutdown() {
  desired_running=0
  rm -f "$UPDATE_LOCK"
  stop_panel
  exit 0
}

trap 'on_stop' USR2
trap 'on_start' USR1
trap 'on_shutdown' TERM INT

start_panel
while :; do
  if [ -n "$child_pid" ]; then
    pid="$child_pid"
    if wait "$pid"; then :; else :; fi
    if [ "$child_pid" = "$pid" ]; then
      child_pid=""
      write_state stopped
    fi
    if [ "$desired_running" -eq 1 ] && [ -z "$child_pid" ]; then
      sleep 1
      start_panel || sleep 5
    fi
  else
    if [ "$desired_running" -eq 0 ] && [ -f "$UPDATE_LOCK" ]; then
      update_started="$(cat "$UPDATE_LOCK" 2>/dev/null || echo 0)"
      now="$(date +%s)"
      case "$update_started" in *[!0-9]*|'') update_started=0 ;; esac
      case "$UPDATE_TIMEOUT" in *[!0-9]*|'') UPDATE_TIMEOUT=1800 ;; esac
      if [ "$update_started" -gt 0 ] && [ "$now" -ge "$update_started" ] && [ "$((now - update_started))" -ge "$UPDATE_TIMEOUT" ]; then
        echo "Panel update did not restart x-ui before the recovery timeout; attempting to bring the panel back." >&2
        rm -f "$UPDATE_LOCK"
        desired_running=1
        start_panel || true
      fi
    elif [ "$desired_running" -eq 1 ]; then
      start_panel || sleep 5
    fi
    sleep 1
  fi
done

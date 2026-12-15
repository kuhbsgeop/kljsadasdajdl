#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

[ -f .env ] || { echo ".env not found. Run install.sh first." >&2; exit 1; }

OVERRIDE_KEYS=(
  XUI_CONTAINER PANEL_PORT WEB_BASE_PATH SERVER_ADDR DOMAIN_NAMES SERVER_ALIASES DOMAIN_NODE_MODE
  DOMAIN_PORT_MODE DOMAIN_PORT_START DOMAIN_PORT_STEP DOMAIN_PORT_REMAP VLESS_NODE_COUNT ENABLE_BACKUP_NODES ENABLE_HYSTERIA_BACKUP_NODES
  REALITY_PORT REALITY_DEST_SITES REALITY_TARGET REALITY_SERVER_NAMES REALITY_SPIDER_X REALITY_MIN_CLIENT_VERSION
  ENABLE_HYSTERIA ENABLE_SHADOWSOCKS ALLOW_SELF_SIGNED_TLS
  HYSTERIA_PORT HYSTERIA_OBFS_TYPE HYSTERIA_OBFS_PASSWORD SHADOWSOCKS_PORT TLS_CERT_FILE TLS_KEY_FILE TLS_SERVER_NAME
  XUI_API_TOKEN
  ENABLE_DOKODEMO DOKODEMO_LISTEN DOKODEMO_PORT DOKODEMO_TARGET_ADDRESS DOKODEMO_TARGET_PORT
  DOKODEMO_NETWORK DOKODEMO_FOLLOW_REDIRECT DOKODEMO_TPROXY DOKODEMO_FORWARDS RECREATE_DOKODEMO_INBOUND
  ENABLE_ADSPOWER_PROXY ADSPOWER_PROXY_REMARK ADSPOWER_PROXY_LISTEN ADSPOWER_PROXY_PORT
  ADSPOWER_PROXY_USER ADSPOWER_PROXY_PASS ADSPOWER_PROXY_UDP
  CHAIN_ENABLED CHAIN_MODE CHAIN_TYPE CHAIN_ADDRESS CHAIN_PORT CHAIN_USER CHAIN_PASS
  CHAIN_SERVER_NAME CHAIN_ALLOW_INSECURE
  PRESET_CLIENT_SUFFIX ALL_NODES_SUB_ID DEFAULT_SUB_ID XUI_BUILTIN_ALL_NODES RECREATE_MANAGED_INBOUNDS
)

for key in "${OVERRIDE_KEYS[@]}"; do
  if [ "${!key+x}" = "x" ]; then
    printf -v "__override_${key}" '%s' "${!key}"
  fi
done

set -a
# shellcheck disable=SC1091
. ./.env
set +a

for key in "${OVERRIDE_KEYS[@]}"; do
  override_name="__override_${key}"
  if [ "${!override_name+x}" = "x" ]; then
    printf -v "$key" '%s' "${!override_name}"
    export "$key"
  fi
done

ENABLE_TROJAN=0
AUTO_ENABLE_TROJAN=0

XUI_CONTAINER="${XUI_CONTAINER:-3xui}"
PANEL_PORT="${PANEL_PORT:-2053}"
WEB_BASE_PATH="${WEB_BASE_PATH:-panel}"
SERVER_ADDR="${SERVER_ADDR:-}"
DOMAIN_NAMES="${DOMAIN_NAMES:-}"
SERVER_ALIASES="${SERVER_ALIASES:-}"
DOMAIN_NODE_MODE="${DOMAIN_NODE_MODE:-1}"
DOMAIN_PORT_MODE="${DOMAIN_PORT_MODE:-1}"
DOMAIN_PORT_START="${DOMAIN_PORT_START:-}"
DOMAIN_PORT_STEP="${DOMAIN_PORT_STEP:-1}"
DOMAIN_PORT_REMAP="${DOMAIN_PORT_REMAP:-445:8454,8447:8456}"
REALITY_MIN_CLIENT_VERSION="${REALITY_MIN_CLIENT_VERSION:-1.8.2}"
# Default REALITY dest/SNI rotation list: each node gets a different
# high-traffic site (dest is "<site>:443", SNI is the site) so nodes do not
# share one fingerprint. Keep in sync with install.sh.
DEFAULT_REALITY_DEST_SITES="www.intel.com,www.microsoft.com,www.apple.com,www.amazon.com,www.github.com,www.bing.com,www.adobe.com,www.mozilla.org,www.ubuntu.com,www.oracle.com"
REALITY_DEST_SITES="${REALITY_DEST_SITES:-$DEFAULT_REALITY_DEST_SITES}"
ENABLE_HYSTERIA_BACKUP_NODES="${ENABLE_HYSTERIA_BACKUP_NODES:-1}"
ENABLE_ADSPOWER_PROXY="${ENABLE_ADSPOWER_PROXY:-0}"
ADSPOWER_PROXY_PORT="${ADSPOWER_PROXY_PORT:-31081}"
ADSPOWER_PROXY_REMARK="${ADSPOWER_PROXY_REMARK:-auto-adspower-mixed-${ADSPOWER_PROXY_PORT}}"
ADSPOWER_PROXY_LISTEN="${ADSPOWER_PROXY_LISTEN:-0.0.0.0}"
ADSPOWER_PROXY_USER="${ADSPOWER_PROXY_USER:-}"
ADSPOWER_PROXY_PASS="${ADSPOWER_PROXY_PASS:-}"
ADSPOWER_PROXY_UDP="${ADSPOWER_PROXY_UDP:-0}"
API_BASE="http://127.0.0.1:${PANEL_PORT}/${WEB_BASE_PATH#/}"

mkdir -p runtime data/cert
chmod 700 runtime

need() {
  command -v "$1" >/dev/null 2>&1 || { echo "Missing command: $1" >&2; exit 1; }
}

need curl
need jq
need openssl

rand_hex() { openssl rand -hex "${1:-8}"; }
rand_b64() { openssl rand -base64 "${1:-24}" | tr -d '\n' | tr '/+' 'Aa'; }
b64_url_no_pad() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }

truthy() {
  case "${1:-}" in
    1|true|TRUE|yes|YES|y|Y|on|ON) printf 'true' ;;
    *) printf 'false' ;;
  esac
}

set_env_var() {
  local key="$1"
  local value="$2"
  local tmp
  tmp="$(mktemp)"
  awk -v k="$key" -v v="$value" '
    BEGIN { done = 0 }
    $0 ~ "^" k "=" { print k "=" v; done = 1; next }
    { print }
    END { if (!done) print k "=" v }
  ' .env > "$tmp"
  mv "$tmp" .env
  chmod 600 .env
}

validate_port() {
  local label="$1"
  local port="$2"
  [[ "$port" =~ ^[0-9]+$ ]] || { echo "${label} must be numeric: ${port}" >&2; exit 1; }
  [ "$port" -ge 1 ] && [ "$port" -le 65535 ] || { echo "${label} out of range: ${port}" >&2; exit 1; }
}

ensure_preset_client_suffix() {
  if [ -z "${PRESET_CLIENT_SUFFIX:-}" ]; then
    PRESET_CLIENT_SUFFIX="$(rand_hex 4)"
    set_env_var PRESET_CLIENT_SUFFIX "$PRESET_CLIENT_SUFFIX"
  fi
}

ensure_subscription_ids() {
  if [ -z "${ALL_NODES_SUB_ID:-}" ]; then
    ALL_NODES_SUB_ID="${DEFAULT_SUB_ID:-$(rand_hex 8)}"
    set_env_var ALL_NODES_SUB_ID "$ALL_NODES_SUB_ID"
  fi
  if [ -z "${DEFAULT_SUB_ID:-}" ]; then
    DEFAULT_SUB_ID="$ALL_NODES_SUB_ID"
    set_env_var DEFAULT_SUB_ID "$DEFAULT_SUB_ID"
  fi
}

ensure_preset_client_suffix
ensure_subscription_ids

new_uuid() {
  if [ -r /proc/sys/kernel/random/uuid ]; then
    cat /proc/sys/kernel/random/uuid
  else
    python3 - <<'PY'
import uuid
print(uuid.uuid4())
PY
  fi
}

api_token() {
  local out token existing="${XUI_API_TOKEN:-}" status=""
  if [ -n "$existing" ]; then
    # A fresh one-click reinstall can replace the panel database/token while
    # reusing an older .env. Never trust a saved token without checking it.
    status="$(curl --noproxy "*" -sS --connect-timeout 2 --max-time 5 \
      -o /dev/null -w "%{http_code}" -H "Authorization: Bearer ${existing}" \
      "$API_BASE/panel/api/server/status" 2>/dev/null || true)"
    if [ "$status" = "200" ]; then
      printf '%s' "$existing"
      return
    fi
    echo "Saved panel API token is stale or not ready; refreshing it from the local panel CLI." >&2
  fi

  out="$(docker exec "$XUI_CONTAINER" /app/x-ui setting -getApiToken true)"
  token="$(printf '%s\n' "$out" | awk '/apiToken:/ {print $2}' | tail -n1)"
  [ -n "$token" ] || { echo "Could not generate API token from 3x-ui CLI." >&2; exit 1; }
  set_env_var XUI_API_TOKEN "$token"
  XUI_API_TOKEN="$token"
  printf '%s' "$token"
}

TOKEN="$(api_token)"
CURL_RETRY=(--connect-timeout 3 --max-time 30 --retry 20 --retry-delay 2 --retry-connrefused)

wait_api() {
  local i
  echo "Waiting for 3x-ui API at ${API_BASE}/panel/api/server/status ..."
  for i in $(seq 1 90); do
    if curl -fsS --connect-timeout 2 --max-time 5 -H "Authorization: Bearer ${TOKEN}" \
      "$API_BASE/panel/api/server/status" >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  echo "3x-ui API did not become reachable in time." >&2
  return 1
}

api_get() {
  curl -fsS "${CURL_RETRY[@]}" -H "Authorization: Bearer ${TOKEN}" "$API_BASE$1"
}

# A per-invocation marker survives pipelines and command substitutions.
# Only successful configuration writes require an explicit core restart.
CORE_CHANGE_MARKER="$(mktemp runtime/.core-change.XXXXXX)"
trap 'rm -f "$CORE_CHANGE_MARKER"' EXIT
record_core_change() {
  local path="$1" response="$2"
  case "$path" in
    /panel/api/inbounds/add|/panel/api/inbounds/update/*|/panel/api/inbounds/del/*|/panel/api/clients/add|/panel/api/clients/update/*|/panel/api/xray/update)
      if jq -e '.success == true' <<< "$response" >/dev/null 2>&1; then
        printf 'changed\n' >> "$CORE_CHANGE_MARKER"
      fi ;;
  esac
}
restart_core_if_changed() {
  if [ ! -s "$CORE_CHANGE_MARKER" ]; then
    echo "No successful core configuration writes; skipping unnecessary Xray restart."
    return 0
  fi
  echo "Core configuration changed; requesting one Xray restart."
  api_post_form "/panel/api/server/restartXrayService" | jq -e '.success == true' >/dev/null || return 1
  : > "$CORE_CHANGE_MARKER"
}

api_post_json() {
  local path="$1"
  local file="$2" response
  response="$(curl -fsS "${CURL_RETRY[@]}" -X POST \
    -H "Authorization: Bearer ${TOKEN}" \
    -H "Content-Type: application/json" \
    --data-binary "@${file}" \
    "$API_BASE$path")" || return 1
  record_core_change "$path" "$response"
  printf '%s\n' "$response"
}

api_post_form() {
  local path="$1"
  shift
  local response
  response="$(curl -fsS "${CURL_RETRY[@]}" -X POST -H "Authorization: Bearer ${TOKEN}" "$@" "$API_BASE$path")" || return 1
  record_core_change "$path" "$response"
  printf '%s\n' "$response"
}

inbound_exists() {
  local remark="$1"
  api_get "/panel/api/inbounds/list" | jq -e --arg remark "$remark" '.obj[]? | select(.remark == $remark)' >/dev/null
}

delete_inbound_by_remark() {
  local remark="$1"
  local ids id
  ids="$(api_get "/panel/api/inbounds/list" | jq -r --arg remark "$remark" '.obj[]? | select(.remark == $remark) | .id')"
  [ -n "$ids" ] || return 0
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    echo "Deleting managed inbound before re-create: $remark ($id)"
    api_post_form "/panel/api/inbounds/del/${id}" | jq . || true
  done <<< "$ids"
}

inbound_id_by_remark() {
  local remark="$1"
  api_get "/panel/api/inbounds/list" | jq -r --arg remark "$remark" '.obj[]? | select(.remark == $remark) | .id' | awk 'NF { print; exit }'
}

recreate_inbound_if_requested() {
  local remark="$1"
  [ "${RECREATE_MANAGED_INBOUNDS:-0}" = "1" ] || return 0
  delete_inbound_by_remark "$remark"
}

add_inbound_if_missing() {
  local remark="$1"
  local file="$2"
  local resp
  if inbound_exists "$remark"; then
    echo "Inbound exists: $remark"
    return 2
  fi
  echo "Adding inbound: $remark"
  resp="$(api_post_json "/panel/api/inbounds/add" "$file")"
  printf '%s\n' "$resp" | jq .
  printf '%s\n' "$resp" | jq -e '.success == true' >/dev/null
}

update_inbound_by_remark() {
  local remark="$1"
  local file="$2"
  local id tmp
  id="$(inbound_id_by_remark "$remark")"
  [ -n "$id" ] || return 1
  tmp="runtime/inbound-update-${id}.json"
  jq --argjson id "$id" '.id = $id' "$file" > "$tmp"
  echo "Updating inbound: $remark ($id)"
  api_post_json "/panel/api/inbounds/update/${id}" "$tmp" | jq .
}

ensure_hysteria_obfs_password() {
  local remark="${1:-auto-hysteria2-${HYSTERIA_PORT:-8443}}" existing_password
  HYSTERIA_OBFS_TYPE="${HYSTERIA_OBFS_TYPE:-none}"
  case "$HYSTERIA_OBFS_TYPE" in
    none|off|0) HYSTERIA_OBFS_TYPE="none"; set_env_var HYSTERIA_OBFS_TYPE "$HYSTERIA_OBFS_TYPE"; return 0 ;;
    salamander) set_env_var HYSTERIA_OBFS_TYPE "$HYSTERIA_OBFS_TYPE" ;;
    *) echo "HYSTERIA_OBFS_TYPE must be none or salamander." >&2; return 1 ;;
  esac
  if [ -z "${HYSTERIA_OBFS_PASSWORD:-}" ]; then
    existing_password=""
    if inbound_exists "$remark"; then
      existing_password="$(api_get "/panel/api/inbounds/list" | jq -r --arg remark "$remark" '
        def obj: if type == "string" then (fromjson? // {}) else (. // {}) end;
        .obj[]? | select(.remark == $remark)
        | (.streamSettings | obj | .finalmask.udp // [])[]?
        | select(.type == "salamander") | .settings.password // empty
      ' | head -n 1)"
    fi
    HYSTERIA_OBFS_PASSWORD="${existing_password:-$(openssl rand -hex 32)}"
    set_env_var HYSTERIA_OBFS_PASSWORD "$HYSTERIA_OBFS_PASSWORD"
  fi
  [ "${#HYSTERIA_OBFS_PASSWORD}" -ge 32 ] || {
    echo "HYSTERIA_OBFS_PASSWORD must contain at least 32 characters." >&2
    return 1
  }
  set_env_var HYSTERIA_OBFS_PASSWORD "$HYSTERIA_OBFS_PASSWORD"
}

backup_xui_database() {
  local source="${ROOT_DIR}/data/db/x-ui.db" destination
  [ -s "$source" ] || { echo "Cannot find the 3x-ui database for backup: $source" >&2; return 1; }
  mkdir -p "${ROOT_DIR}/data/backups"
  destination="${ROOT_DIR}/data/backups/x-ui-before-hy2-$(date -u +%Y%m%d-%H%M%S).db"
  python3 - "$source" "$destination" <<'PY'
import sqlite3, sys
source = sqlite3.connect(sys.argv[1])
destination = sqlite3.connect(sys.argv[2])
source.backup(destination)
destination.close()
source.close()
PY
  chmod 600 "$destination"
  echo "3x-ui database backup saved: $destination"
}

update_existing_hysteria_obfs() {
  local remark="$1" id response payload before
  id="$(inbound_id_by_remark "$remark")"
  [ -n "$id" ] || { echo "HY2 inbound not found: $remark" >&2; return 1; }
  response="$(api_get "/panel/api/inbounds/list")"
  printf '%s' "$response" > "runtime/inbounds-before-hy2-${id}.json"
  chmod 600 "runtime/inbounds-before-hy2-${id}.json"
  payload="runtime/inbound-hy2-update-${id}.json"
  jq --arg remark "$remark" --arg password "$HYSTERIA_OBFS_PASSWORD" '
    def obj: if type == "string" then (fromjson? // {}) else (. // {}) end;
    .obj[]? | select(.remark == $remark) |
    {
      id: .id,
      enable: (.enable // true),
      remark: (.remark // ""),
      listen: (.listen // ""),
      port: (.port // 0),
      shareAddr: (.shareAddr // ""),
      shareAddrStrategy: (.shareAddrStrategy // "listen"),
      protocol: (.protocol // ""),
      expiryTime: (.expiryTime // 0),
      total: (.total // 0),
      trafficReset: (.trafficReset // "never"),
      settings: (.settings | obj),
      streamSettings: (.streamSettings | obj),
      sniffing: (.sniffing | obj)
    }
    | .streamSettings.finalmask = ((.streamSettings.finalmask // {})
        | .udp = (((.udp // []) | map(select(.type != "salamander")))
          + [{type: "salamander", settings: {password: $password}}]))
  ' <<< "$response" > "$payload"
  jq -e --argjson id "$id" --argjson port "${HYSTERIA_PORT:-8443}" \
    '.id == $id and .protocol == "hysteria" and .port == $port' "$payload" >/dev/null || {
    echo "Refusing to update an unexpected inbound payload (ID/protocol/port mismatch)." >&2
    return 1
  }
  before="$(jq -c '.streamSettings.finalmask // {}' "$payload")"
  echo "Updating only HY2 inbound ${remark} (${id}) with Salamander UDP mask."
  response="$(api_post_json "/panel/api/inbounds/update/${id}" "$payload")"
  printf '%s' "$response" | jq -e '.success == true' >/dev/null || {
    echo "3x-ui rejected the HY2-only update." >&2
    return 1
  }
  api_get "/panel/api/inbounds/list" | jq -e --arg remark "$remark" --argjson expected "$before" '
    def obj: if type == "string" then (fromjson? // {}) else (. // {}) end;
    .obj[]? | select(.remark == $remark)
    | select((.streamSettings | obj | .finalmask // {}) == $expected)
  ' >/dev/null || {
    echo "HY2 finalmask read-back did not match the requested update." >&2
    return 1
  }
}

first_csv() {
  printf '%s' "$1" | awk -F',' '{gsub(/^ +| +$/, "", $1); print $1}'
}

csv_to_json_array() {
  jq -Rn --arg s "$1" '$s | split(",") | map(gsub("^ +| +$"; "")) | map(select(length > 0))'
}

normalize_list_lines() {
  printf '%s' "$1" | tr ',，;； ' '\n' | awk 'NF && !seen[$0]++'
}

domain_node_values() {
  local values
  if [ "$(truthy "${DOMAIN_NODE_MODE:-1}")" = "true" ]; then
    values="${SERVER_ALIASES:-${DOMAIN_NAMES:-${SERVER_ADDR:-}}}"
  else
    values="${SERVER_ADDR:-}"
  fi
  normalize_list_lines "$values"
}

domain_node_count() {
  domain_node_values | awk 'NF { count++ } END { print count + 0 }'
}

domain_node_mode_active() {
  [ "$(truthy "${DOMAIN_NODE_MODE:-1}")" = "true" ] && [ "$(domain_node_count)" -gt 1 ]
}

domain_port_mode_active() {
  [ "$(truthy "${DOMAIN_NODE_MODE:-1}")" = "true" ] && [ "$(truthy "${DOMAIN_PORT_MODE:-1}")" = "true" ]
}

domain_port_base() {
  printf '%s' "${DOMAIN_PORT_START:-${REALITY_PORT:-443}}"
}

apply_domain_port_remap() {
  local port="$1" entry from to
  local remaps="${DOMAIN_PORT_REMAP:-445:8454,8447:8456}"
  [[ "$port" =~ ^[0-9]+$ ]] || { echo "Port remap input must be numeric: ${port}" >&2; return 1; }
  while IFS= read -r entry; do
    entry="${entry//[[:space:]]/}"
    [ -n "$entry" ] || continue
    [[ "$entry" == *:* ]] || { echo "Invalid DOMAIN_PORT_REMAP entry: ${entry}" >&2; return 1; }
    from="${entry%%:*}"
    to="${entry#*:}"
    [[ "$from" =~ ^[0-9]+$ && "$to" =~ ^[0-9]+$ ]] || { echo "Invalid DOMAIN_PORT_REMAP entry: ${entry}" >&2; return 1; }
    [ "$from" -ge 1 ] && [ "$from" -le 65535 ] && [ "$to" -ge 1 ] && [ "$to" -le 65535 ] || { echo "DOMAIN_PORT_REMAP ports must be between 1 and 65535: ${entry}" >&2; return 1; }
    if [ "$port" -eq "$from" ]; then port="$to"; fi
  done < <(printf '%s\n' "$remaps" | tr ',;' '\n')
  printf '%s' "$port"
}

domain_port_for_index() {
  local index="$1"
  local base step
  base="$(domain_port_base)"
  step="${DOMAIN_PORT_STEP:-1}"
  [[ "$base" =~ ^[0-9]+$ ]] || { echo "DOMAIN_PORT_START/REALITY_PORT must be numeric: ${base}" >&2; exit 1; }
  [[ "$step" =~ ^[0-9]+$ ]] || { echo "DOMAIN_PORT_STEP must be numeric: ${step}" >&2; exit 1; }
  [ "$step" -ge 1 ] || { echo "DOMAIN_PORT_STEP must be >= 1." >&2; exit 1; }
  apply_domain_port_remap "$((base + index * step))"
}

domain_trojan_port_for_index() {
  local index="$1"
  local base step
  base="${TROJAN_PORT:-9443}"
  step="${DOMAIN_PORT_STEP:-1}"
  [[ "$base" =~ ^[0-9]+$ ]] || { echo "TROJAN_PORT must be numeric: ${base}" >&2; exit 1; }
  [[ "$step" =~ ^[0-9]+$ ]] || { echo "DOMAIN_PORT_STEP must be numeric: ${step}" >&2; exit 1; }
  [ "$step" -ge 1 ] || { echo "DOMAIN_PORT_STEP must be >= 1." >&2; exit 1; }
  apply_domain_port_remap "$((base + index * step))"
}

safe_node_label() {
  printf '%s' "$1" | tr -c 'A-Za-z0-9_.-' '-' | sed 's/^-*//; s/-*$//; s/--*/-/g'
}

build_vless_domain_client_specs() {
  local tmp domain safe orig_safe email uuid sub_id idx port
  local -a domains=()
  local -A seen=()
  tmp="$(mktemp)"
  sub_id="${ALL_NODES_SUB_ID:-$DEFAULT_SUB_ID}"
  idx=0
  : > "$tmp"

  # Collect the domain values (one node per value).
  while IFS= read -r domain; do
    [ -n "$domain" ] || continue
    domains+=("$domain")
  done < <(domain_node_values)

  # Pad to VLESS_NODE_COUNT with the server IP so a no-domain install
  # still gets multiple nodes (each on its own port, distinct Reality dest).
  local want="${VLESS_NODE_COUNT:-10}"
  [[ "$want" =~ ^[0-9]+$ ]] || want=10
  [ "$want" -ge 1 ] || want=1
  while [ "${#domains[@]}" -lt "$want" ]; do
    domains+=("${SERVER_ADDR:-YOUR_SERVER_IP}")
  done

  local primary_count="${#domains[@]}" backup=false
  if [ "$(truthy "${ENABLE_BACKUP_NODES:-1}")" = "true" ]; then
    domains+=("${domains[0]}")
  fi
  for domain in "${domains[@]}"; do
    backup=false
    [ "$idx" -lt "$primary_count" ] || backup=true
    port="$(domain_port_for_index "$idx")"
    safe="$(safe_node_label "$domain")"
    [ -n "$safe" ] || safe="domain"
    orig_safe="$safe"
    if [ -n "${seen[$orig_safe]:-}" ]; then
      # Same address reused for another node (padded IP entries): make
      # the client email unique by appending the port.
      safe="${orig_safe}-${port}"
    fi
    seen[$orig_safe]=1
    email="me-vless-${safe}-${PRESET_CLIENT_SUFFIX}"
    uuid="$(new_uuid)"
    jq -n \
      --arg domain "$domain" \
      --arg email "$email" \
      --arg uuid "$uuid" \
      --argjson port "$port" \
      --argjson backup "$backup" \
      --arg subId "$sub_id" \
      '{domain:$domain,email:$email,uuid:$uuid,port:$port,subId:$subId,backup:$backup}' >> "$tmp"
    idx=$((idx + 1))
  done

  if [ ! -s "$tmp" ]; then
    email="me-vless-reality-${PRESET_CLIENT_SUFFIX}"
    jq -n \
      --arg domain "${SERVER_ADDR:-YOUR_SERVER_IP}" \
      --arg email "$email" \
      --arg uuid "$(new_uuid)" \
      --argjson port "$(domain_port_for_index 0)" \
      --arg subId "$sub_id" \
      '{domain:$domain,email:$email,uuid:$uuid,port:$port,subId:$subId}' >> "$tmp"
  fi

  jq -s '.' "$tmp"
  rm -f "$tmp"
}

build_trojan_domain_client_specs() {
  local tmp domain safe email password sub_id idx port
  tmp="$(mktemp)"
  sub_id="${ALL_NODES_SUB_ID:-$DEFAULT_SUB_ID}"
  idx=0
  : > "$tmp"

  local primary_count backup
  primary_count="$(domain_node_count)"
  while IFS= read -r domain; do
    [ -n "$domain" ] || continue
    backup=false
    [ "$idx" -lt "$primary_count" ] || backup=true
    port="$(domain_trojan_port_for_index "$idx")"
    idx=$((idx + 1))
    safe="$(safe_node_label "$domain")"
    [ -n "$safe" ] || safe="domain"
    if [ "$backup" = true ]; then safe="${safe}-${port}"; fi
    email="me-trojan-${safe}-${PRESET_CLIENT_SUFFIX}"
    password="$(rand_b64 24)"
    jq -n \
      --arg domain "$domain" \
      --arg email "$email" \
      --arg password "$password" \
      --argjson port "$port" \
      --argjson backup "$backup" \
      --arg subId "$sub_id" \
      '{domain:$domain,email:$email,password:$password,port:$port,subId:$subId,backup:$backup}' >> "$tmp"
  done < <(domain_node_values; if [ "$primary_count" -gt 0 ] && [ "$(truthy "${ENABLE_BACKUP_NODES:-1}")" = "true" ]; then domain_node_values | sed -n '1p'; fi)

  if [ ! -s "$tmp" ]; then
    email="me-trojan-${PRESET_CLIENT_SUFFIX}"
    jq -n \
      --arg domain "${SERVER_ADDR:-YOUR_SERVER_IP}" \
      --arg email "$email" \
      --arg password "$(rand_b64 24)" \
      --argjson port "$(domain_trojan_port_for_index 0)" \
      --arg subId "$sub_id" \
      '{domain:$domain,email:$email,password:$password,port:$port,subId:$subId}' >> "$tmp"
  fi

  jq -s '.' "$tmp"
  rm -f "$tmp"
}

update_vless_domain_clients() {
  local remark="$1"
  local clients_json="$2"
  local share_addr="${3:-${SERVER_ADDR:-}}"
  local resp payload id file

  resp="$(api_get "/panel/api/inbounds/list")"
  printf '%s\n' "$resp" > runtime/inbounds-before-vless-domain-sync.json

  payload="$(
    jq -c \
      --arg remark "$remark" \
      --arg shareAddr "$share_addr" \
      --argjson specs "$clients_json" '
      def obj:
        if type == "string" then (fromjson? // {}) else (. // {}) end;
      def generated_vless:
        (((.email // "") | startswith("me-vless-"))
        or ((.comment // "") | startswith("domain-node:"))
        or ((.comment // "") == "generated by 3xui-selfhost-kit"));
      .obj[]? as $inbound
      | select(($inbound.remark // "") == $remark)
      | ($inbound.settings | obj) as $settings
      | ($settings.clients // []) as $oldClients
      | def old_by_email($email): (($oldClients[]? | select((.email // "") == $email)) // {});
      ($specs | map(
          . as $spec
          | (old_by_email($spec.email)) as $old
          | {
              id: ($old.id // $spec.uuid),
              email: $spec.email,
              flow: ($old.flow // "xtls-rprx-vision"),
              limitIp: ($old.limitIp // 0),
              totalGB: ($old.totalGB // 0),
              expiryTime: ($old.expiryTime // 0),
              enable: ($old.enable // true),
              tgId: ($old.tgId // 0),
              subId: $spec.subId,
              comment: ("domain-node:" + $spec.domain + "; generated by 3xui-selfhost-kit"),
              reset: ($old.reset // 0)
            }
        )) as $domainClients
      | {
          id: $inbound.id,
          enable: ($inbound.enable // true),
          remark: ($inbound.remark // ""),
          listen: ($inbound.listen // ""),
          port: ($inbound.port // 0),
          shareAddr: $shareAddr,
          shareAddrStrategy: (if $shareAddr == "" then "listen" else "custom" end),
          protocol: ($inbound.protocol // "vless"),
          expiryTime: ($inbound.expiryTime // 0),
          total: ($inbound.total // 0),
          trafficReset: ($inbound.trafficReset // "never"),
          settings: ($settings | .clients = ((($oldClients // []) | map(select(generated_vless | not))) + $domainClients)),
          streamSettings: ($inbound.streamSettings | obj),
          sniffing: ($inbound.sniffing | obj)
        }
      ' runtime/inbounds-before-vless-domain-sync.json 2>/dev/null || true
  )"

  [ -n "$payload" ] || return 1
  id="$(printf '%s' "$payload" | jq -r '.id // empty')"
  [ -n "$id" ] || return 1
  file="runtime/vless-domain-clients-update-${id}.json"
  printf '%s\n' "$payload" > "$file"
  echo "Syncing VLESS domain clients for ${remark}"
  api_post_json "/panel/api/inbounds/update/${id}" "$file" | jq .
}

update_trojan_domain_clients() {
  local remark="$1"
  local clients_json="$2"
  local share_addr="${3:-${SERVER_ADDR:-}}"
  local resp payload id file

  resp="$(api_get "/panel/api/inbounds/list")"
  printf '%s\n' "$resp" > runtime/inbounds-before-trojan-domain-sync.json

  payload="$(
    jq -c \
      --arg remark "$remark" \
      --arg shareAddr "$share_addr" \
      --argjson specs "$clients_json" '
      def obj:
        if type == "string" then (fromjson? // {}) else (. // {}) end;
      def generated_trojan:
        (((.email // "") | startswith("me-trojan-"))
        or ((.comment // "") | startswith("domain-node:"))
        or ((.comment // "") == "generated by 3xui-selfhost-kit"));
      .obj[]? as $inbound
      | select(($inbound.remark // "") == $remark)
      | ($inbound.settings | obj) as $settings
      | ($settings.clients // []) as $oldClients
      | def old_by_email($email): (($oldClients[]? | select((.email // "") == $email)) // {});
      ($specs | map(
          . as $spec
          | (old_by_email($spec.email)) as $old
          | {
              password: ($old.password // $spec.password),
              email: $spec.email,
              limitIp: ($old.limitIp // 0),
              totalGB: ($old.totalGB // 0),
              expiryTime: ($old.expiryTime // 0),
              enable: ($old.enable // true),
              tgId: ($old.tgId // 0),
              subId: $spec.subId,
              comment: ("domain-node:" + $spec.domain + "; generated by 3xui-selfhost-kit"),
              reset: ($old.reset // 0)
            }
        )) as $domainClients
      | {
          id: $inbound.id,
          enable: ($inbound.enable // true),
          remark: ($inbound.remark // ""),
          listen: ($inbound.listen // ""),
          port: ($inbound.port // 0),
          shareAddr: $shareAddr,
          shareAddrStrategy: (if $shareAddr == "" then "listen" else "custom" end),
          protocol: ($inbound.protocol // "trojan"),
          expiryTime: ($inbound.expiryTime // 0),
          total: ($inbound.total // 0),
          trafficReset: ($inbound.trafficReset // "never"),
          settings: ($settings | .clients = ((($oldClients // []) | map(select(generated_trojan | not))) + $domainClients)),
          streamSettings: ($inbound.streamSettings | obj),
          sniffing: ($inbound.sniffing | obj)
        }
      ' runtime/inbounds-before-trojan-domain-sync.json 2>/dev/null || true
  )"

  [ -n "$payload" ] || return 1
  id="$(printf '%s' "$payload" | jq -r '.id // empty')"
  [ -n "$id" ] || return 1
  file="runtime/trojan-domain-clients-update-${id}.json"
  printf '%s\n' "$payload" > "$file"
  echo "Syncing Trojan domain clients for ${remark}"
  api_post_json "/panel/api/inbounds/update/${id}" "$file" | jq .
}

sync_reality_client_compatibility() {
  local resp updates payload id file remaining
  [[ "$REALITY_MIN_CLIENT_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
    echo "REALITY_MIN_CLIENT_VERSION must use x.y.z format: ${REALITY_MIN_CLIENT_VERSION}" >&2
    return 1
  }

  resp="$(api_get "/panel/api/inbounds/list")"
  printf '%s\n' "$resp" > runtime/inbounds-before-reality-compat-sync.json
  updates="$(
    printf '%s' "$resp" | jq -c --arg minClientVer "$REALITY_MIN_CLIENT_VERSION" '
      def obj:
        if type == "string" then (fromjson? // {}) else (. // {}) end;
      .obj[]? as $inbound
      | ($inbound.streamSettings | obj) as $stream
      | select(($inbound.protocol // "") == "vless")
      | select(($inbound.remark // "") | startswith("auto-vless-reality-"))
      | select(($stream.security // "") == "reality")
      | select(($stream.realitySettings.minClientVer // "") != $minClientVer)
      | {
          id: $inbound.id,
          enable: ($inbound.enable // true),
          remark: ($inbound.remark // ""),
          listen: ($inbound.listen // ""),
          port: ($inbound.port // 0),
          shareAddr: ($inbound.shareAddr // ""),
          shareAddrStrategy: ($inbound.shareAddrStrategy // "listen"),
          protocol: ($inbound.protocol // "vless"),
          expiryTime: ($inbound.expiryTime // 0),
          total: ($inbound.total // 0),
          trafficReset: ($inbound.trafficReset // "never"),
          settings: ($inbound.settings | obj),
          streamSettings: ($stream | .realitySettings.minClientVer = $minClientVer),
          sniffing: ($inbound.sniffing | obj)
        }
    '
  )"

  if [ -n "$updates" ]; then
    while IFS= read -r payload; do
      [ -n "$payload" ] || continue
      id="$(printf '%s' "$payload" | jq -r '.id // empty')"
      [ -n "$id" ] || continue
      file="runtime/reality-client-compat-${id}.json"
      printf '%s\n' "$payload" > "$file"
      echo "Setting Reality minClientVer=${REALITY_MIN_CLIENT_VERSION} for managed inbound ${id}"
      resp="$(api_post_json "/panel/api/inbounds/update/${id}" "$file")"
      printf '%s\n' "$resp" | jq .
      printf '%s\n' "$resp" | jq -e '.success == true' >/dev/null
    done <<< "$updates"
  fi

  remaining="$(
    api_get "/panel/api/inbounds/list" | jq -r --arg minClientVer "$REALITY_MIN_CLIENT_VERSION" '
      def obj:
        if type == "string" then (fromjson? // {}) else (. // {}) end;
      [
        .obj[]?
        | select((.protocol // "") == "vless")
        | select((.remark // "") | startswith("auto-vless-reality-"))
        | (.streamSettings | obj) as $stream
        | select(($stream.security // "") == "reality")
        | select(($stream.realitySettings.minClientVer // "") != $minClientVer)
      ]
      | length
    '
  )"
  [ "$remaining" = "0" ] || {
    echo "Reality compatibility update incomplete: ${remaining} managed inbound(s) still differ." >&2
    return 1
  }
}

csv_contains_site() {
  local csv="${1:-}" needle item
  local -a items=()
  needle="$(printf '%s' "${2:-}" | tr '[:upper:]' '[:lower:]')"
  IFS=',' read -r -a items <<< "$csv"
  for item in "${items[@]}"; do
    item="${item//[[:space:]]/}"
    item="$(printf '%s' "$item" | tr '[:upper:]' '[:lower:]')"
    [ -n "$item" ] && [ "$item" = "$needle" ] && return 0
  done
  return 1
}

normalize_reality_dest_sites() {
  local current="${REALITY_DEST_SITES:-$DEFAULT_REALITY_DEST_SITES}"
  local original="$current" site lower_site replacement candidate required=1 domain_count existing_count response lower_target lower_names
  local -a raw=() sites=()
  local -a candidates=(www.intel.com www.debian.org www.ibm.com www.redhat.com www.suse.com www.cisco.com www.nvidia.com www.samsung.com www.hp.com www.lenovo.com)

  if domain_port_mode_active; then
    domain_count="$(domain_node_count)"
    if [[ "${VLESS_NODE_COUNT:-1}" =~ ^[0-9]+$ ]] && [ "${VLESS_NODE_COUNT:-1}" -gt "$domain_count" ]; then
      domain_count="$VLESS_NODE_COUNT"
    fi
    required="$domain_count"
    if [ "${ENABLE_BACKUP_NODES:-1}" = "1" ]; then
      required=$((required + 1))
    fi
  fi

  response="$(api_get "/panel/api/inbounds/list" 2>/dev/null || true)"
  if jq -e '.success == true and (.obj | type == "array")' <<< "$response" >/dev/null 2>&1; then
    existing_count="$(jq '[.obj[]? | select(.protocol == "vless" and ((.remark // "") | test("^auto-vless-reality-[0-9]+$")))] | length' <<< "$response")"
    if [ "$existing_count" -gt "$required" ]; then
      required="$existing_count"
    fi
  fi

  IFS=',' read -r -a raw <<< "$current"
  for site in "${raw[@]}"; do
    site="${site//[[:space:]]/}"
    [ -n "$site" ] || continue
    lower_site="$(printf '%s' "$site" | tr '[:upper:]' '[:lower:]')"
    if [[ "$lower_site" == *cloudflare.com || "$lower_site" == *cloudflare.net ]]; then
      replacement=""
      for candidate in "${candidates[@]}"; do
        if ! csv_contains_site "$original" "$candidate" && ! csv_contains_site "$(IFS=,; printf '%s' "${sites[*]}")" "$candidate"; then
          replacement="$candidate"
          break
        fi
      done
      [ -n "$replacement" ] || { echo "No safe replacement target is available for Cloudflare Reality SNI." >&2; return 1; }
      echo "Replacing Cloudflare Reality target $site with $replacement."
      site="$replacement"
    fi
    if ! csv_contains_site "$(IFS=,; printf '%s' "${sites[*]}")" "$site"; then
      sites+=("$site")
    fi
  done

  for candidate in "${candidates[@]}"; do
    [ "${#sites[@]}" -ge "$required" ] && break
    if ! csv_contains_site "$(IFS=,; printf '%s' "${sites[*]}")" "$candidate"; then
      sites+=("$candidate")
    fi
  done
  [ "${#sites[@]}" -ge "$required" ] || {
    echo "REALITY_DEST_SITES has ${#sites[@]} unique entries but $required are required." >&2
    return 1
  }

  REALITY_DEST_SITES_REQUIRED="$required"

  REALITY_DEST_SITES="$(IFS=,; printf '%s' "${sites[*]}")"
  if [ "$REALITY_DEST_SITES" != "$original" ]; then
    set_env_var REALITY_DEST_SITES "$REALITY_DEST_SITES"
    echo "Updated REALITY_DEST_SITES: Cloudflare removed; ${#sites[@]} unique destinations configured."
  fi
  lower_target="$(printf '%s' "${REALITY_TARGET:-}" | tr '[:upper:]' '[:lower:]')"
  if [[ "$lower_target" == *cloudflare* ]]; then
    REALITY_TARGET="${sites[0]}:443"
    set_env_var REALITY_TARGET "$REALITY_TARGET"
  fi
  lower_names="$(printf '%s' "${REALITY_SERVER_NAMES:-}" | tr '[:upper:]' '[:lower:]')"
  if [[ "$lower_names" == *cloudflare* ]]; then
    REALITY_SERVER_NAMES="${sites[0]}"
    set_env_var REALITY_SERVER_NAMES "$REALITY_SERVER_NAMES"
  fi
}

validate_reality_dest_sites() {
  local site lower_site site_failed required validated_count
  local -a sites=()
  IFS=',' read -r -a sites <<< "${REALITY_DEST_SITES:-$DEFAULT_REALITY_DEST_SITES}"
  mkdir -p runtime
  : > runtime/reality-dest-sites.validated.txt
  for site in "${sites[@]}"; do
    site="${site//[[:space:]]/}"
    [ -n "$site" ] || continue
    site_failed=0
    lower_site="$(printf '%s' "$site" | tr '[:upper:]' '[:lower:]')"
    if [[ "$lower_site" == *cloudflare.com || "$lower_site" == *cloudflare.net ]] || ! [[ "$site" =~ ^[A-Za-z0-9.-]+$ ]]; then
      echo "Rejected unsafe or malformed Reality target: $site" >&2
      continue
    fi
    if ! getent ahosts "$site" >/dev/null 2>&1; then
      echo "Reality target DNS check failed: $site" >&2
      continue
    fi
    if command -v timeout >/dev/null 2>&1; then
      timeout 8 openssl s_client -connect "$site:443" -servername "$site" -verify_hostname "$site" -verify_return_error -brief </dev/null >/dev/null 2>&1 || site_failed=1
    else
      openssl s_client -connect "$site:443" -servername "$site" -verify_hostname "$site" -verify_return_error -brief </dev/null >/dev/null 2>&1 || site_failed=1
    fi
    if [ "$site_failed" = "1" ]; then
      echo "Reality target TLS validation failed: $site" >&2
    else
      printf '%s\n' "$site" >> runtime/reality-dest-sites.validated.txt
    fi
  done
  validated_count="$(wc -l < runtime/reality-dest-sites.validated.txt | tr -d ' ')"
  required="${REALITY_DEST_SITES_REQUIRED:-1}"
  if [ "$validated_count" -lt "$required" ]; then
    echo "Only $validated_count Reality destinations passed validation; at least $required are required. No existing node settings were changed." >&2
    return 1
  fi
  echo "Validated $validated_count REALITY destinations (minimum required: $required)."
}

# reality_dest_site <index>: the REALITY dest site for node <index>, rotating
# through validated REALITY_DEST_SITES. dest and serverNames always match.
reality_dest_site() {
  local idx="$1"
  local -a sites=()
  if [ -s runtime/reality-dest-sites.validated.txt ]; then
    mapfile -t sites < runtime/reality-dest-sites.validated.txt
  else
    local sites_csv="${REALITY_DEST_SITES:-$DEFAULT_REALITY_DEST_SITES}" part
    local IFS=','
    for part in $sites_csv; do
      part="${part//[[:space:]]/}"
      [ -n "$part" ] && sites+=("$part")
    done
  fi
  if [ "${#sites[@]}" -eq 0 ]; then
    first_csv "${REALITY_SERVER_NAMES:-www.intel.com}"
    return
  fi
  printf '%s' "${sites[$((idx % ${#sites[@]}))]}"
}

write_vless_reality_per_domain() {
  local keypair private_key public_key short_id server_names_json sni clients_json spec
  local domain port remark file client_json safe base_port node_idx dest_site target

  clients_json="$(build_vless_domain_client_specs)"
  base_port="$(domain_port_base)"
  node_idx=0
  if [ "${RECREATE_MANAGED_INBOUNDS:-0}" = "1" ] && [ "$base_port" != "443" ]; then
    delete_inbound_by_remark "auto-vless-reality-443"
  fi

  while IFS= read -r spec; do
    [ -n "$spec" ] || continue
    domain="$(printf '%s' "$spec" | jq -r '.domain')"
    port="$(printf '%s' "$spec" | jq -r '.port')"
    safe="$(safe_node_label "$domain")"
    [ -n "$safe" ] || safe="domain"
    remark="auto-vless-reality-${port}"
    if [ "${BACKUPS_ONLY:-0}" = "1" ]; then
      if [ "$(jq -r '.backup // false' <<< "$spec")" != "true" ] || inbound_exists "$remark"; then
        node_idx=$((node_idx + 1)); continue
      fi
    fi
    file="runtime/vless-reality-${port}-${safe}.json"
    client_json="$(printf '%s' "$spec" | jq -s '.')"

    keypair="$(api_get "/panel/api/server/getNewX25519Cert")"
    private_key="$(printf '%s' "$keypair" | jq -r '.obj.privateKey')"
    public_key="$(printf '%s' "$keypair" | jq -r '.obj.publicKey')"
    short_id="$(rand_hex 8)"

    # Each node gets a different dest site (rotated by node index); dest and
    # SNI always match because both come from the same site.
    dest_site="$(reality_dest_site "$node_idx")"
    target="${dest_site}:443"
    server_names_json="$(jq -nc --arg s "$dest_site" '[$s]')"
    sni="$dest_site"

    jq -n \
      --arg remark "$remark" \
      --argjson port "$port" \
      --arg shareAddr "$domain" \
      --argjson clients "$client_json" \
      --arg target "$target" \
      --argjson serverNames "$server_names_json" \
      --arg privateKey "$private_key" \
      --arg publicKey "$public_key" \
      --arg shortId "$short_id" \
      --arg spiderX "${REALITY_SPIDER_X:-/}" \
      --arg minClientVer "$REALITY_MIN_CLIENT_VERSION" \
      '{
        enable: true,
        remark: $remark,
        listen: "",
        port: $port,
        shareAddr: $shareAddr,
        shareAddrStrategy: "custom",
        protocol: "vless",
        expiryTime: 0,
        total: 0,
        trafficReset: "never",
        settings: {
          clients: ($clients | map({
            id: .uuid,
            email: .email,
            flow: "xtls-rprx-vision",
            limitIp: 0,
            totalGB: 0,
            expiryTime: 0,
            enable: true,
            tgId: 0,
            subId: .subId,
            comment: ("domain-node:" + .domain + "; generated by 3xui-selfhost-kit"),
            reset: 0
          })),
          decryption: "none",
          encryption: "none",
          fallbacks: []
        },
        streamSettings: {
          network: "tcp",
          tcpSettings: { header: { type: "none" } },
          security: "reality",
          realitySettings: {
            show: false,
            xver: 0,
            target: $target,
            serverNames: $serverNames,
            privateKey: $privateKey,
            minClientVer: $minClientVer,
            maxClientVer: "",
            maxTimediff: 0,
            shortIds: [$shortId],
            mldsa65Seed: "",
            settings: {
              publicKey: $publicKey,
              fingerprint: "chrome",
              serverName: "",
              spiderX: $spiderX,
              mldsa65Verify: ""
            }
          }
        },
        sniffing: {
          enabled: true,
          destOverride: ["http", "tls", "quic", "fakedns"],
          metadataOnly: false,
          routeOnly: false,
          ipsExcluded: [],
          domainsExcluded: []
        }
      }' > "$file"

    recreate_inbound_if_requested "$remark"
    if add_inbound_if_missing "$remark" "$file"; then
      {
        echo "VLESS REALITY"
        printf '%s\n' "$spec" | jq -r \
          --arg publicKey "$public_key" \
          --arg sni "$sni" \
          --arg shortId "$short_id" \
          --arg remark "$remark" \
          '"vless://\(.uuid)@\(.domain):\(.port)?type=tcp&security=reality&pbk=\($publicKey)&fp=chrome&sni=\($sni)&sid=\($shortId)&spx=%2F&flow=xtls-rprx-vision#\($remark)@\(.domain)"'
        echo
      } >> runtime/client-links.txt
      printf '%s %s %s\n' "$remark" "$port" "$dest_site" >> runtime/reality-dest-sites.txt
    else
      if [ "${BACKUPS_ONLY:-0}" = "1" ]; then return 1; fi
      update_vless_domain_clients "$remark" "$client_json" "$domain" || true
    fi
    node_idx=$((node_idx + 1))
  done < <(printf '%s' "$clients_json" | jq -c '.[]')
}

ensure_self_signed_cert() {
  local cert="data/cert/selfsigned.crt"
  local key="data/cert/selfsigned.key"
  if [ -f "$cert" ] && [ -f "$key" ]; then
    return
  fi
  openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "$key" \
    -out "$cert" \
    -days 3650 \
    -subj "/CN=${SERVER_ADDR:-localhost}" >/dev/null 2>&1
  chmod 600 "$key"
}

write_vless_reality() {
  if domain_port_mode_active; then
    write_vless_reality_per_domain
    return
  fi

  local reality_port remark
  local keypair private_key public_key short_id sub_id server_names_json sni file clients_json dest_site target
  reality_port="$(apply_domain_port_remap "${REALITY_PORT:-443}")"
  remark="auto-vless-reality-${reality_port}"

  keypair="$(api_get "/panel/api/server/getNewX25519Cert")"
  private_key="$(printf '%s' "$keypair" | jq -r '.obj.privateKey')"
  public_key="$(printf '%s' "$keypair" | jq -r '.obj.publicKey')"
  short_id="$(rand_hex 8)"
  sub_id="${ALL_NODES_SUB_ID:-$DEFAULT_SUB_ID}"
  clients_json="$(build_vless_domain_client_specs)"
  dest_site="$(reality_dest_site 0)"
  target="${dest_site}:443"
  server_names_json="$(jq -nc --arg s "$dest_site" '[$s]')"
  sni="$dest_site"
  file="runtime/vless-reality.json"

  jq -n \
    --arg remark "$remark" \
    --argjson port "$reality_port" \
    --arg shareAddr "${SERVER_ADDR:-}" \
    --argjson clients "$clients_json" \
    --arg target "$target" \
    --argjson serverNames "$server_names_json" \
    --arg privateKey "$private_key" \
    --arg publicKey "$public_key" \
    --arg shortId "$short_id" \
    --arg spiderX "${REALITY_SPIDER_X:-/}" \
    --arg minClientVer "$REALITY_MIN_CLIENT_VERSION" \
    '{
      enable: true,
      remark: $remark,
      listen: "",
      port: $port,
      shareAddr: $shareAddr,
      shareAddrStrategy: (if $shareAddr == "" then "listen" else "custom" end),
      protocol: "vless",
      expiryTime: 0,
      total: 0,
      trafficReset: "never",
      settings: {
        clients: ($clients | map({
          id: .uuid,
          email: .email,
          flow: "xtls-rprx-vision",
          limitIp: 0,
          totalGB: 0,
          expiryTime: 0,
          enable: true,
          tgId: 0,
          subId: .subId,
          comment: ("domain-node:" + .domain + "; generated by 3xui-selfhost-kit"),
          reset: 0
        })),
        decryption: "none",
        encryption: "none",
        fallbacks: []
      },
      streamSettings: {
        network: "tcp",
        tcpSettings: { header: { type: "none" } },
        security: "reality",
        realitySettings: {
          show: false,
          xver: 0,
          target: $target,
          serverNames: $serverNames,
          privateKey: $privateKey,
          minClientVer: $minClientVer,
          maxClientVer: "",
          maxTimediff: 0,
          shortIds: [$shortId],
          mldsa65Seed: "",
          settings: {
            publicKey: $publicKey,
            fingerprint: "chrome",
            serverName: "",
            spiderX: $spiderX,
            mldsa65Verify: ""
          }
        }
      },
      sniffing: {
        enabled: true,
        destOverride: ["http", "tls", "quic", "fakedns"],
        metadataOnly: false,
        routeOnly: false,
        ipsExcluded: [],
        domainsExcluded: []
      }
    }' > "$file"

  recreate_inbound_if_requested "$remark"
  if [ "${RECREATE_MANAGED_INBOUNDS:-0}" = "1" ] && [ "$reality_port" != "443" ]; then
    delete_inbound_by_remark "auto-vless-reality-443"
  fi
  if add_inbound_if_missing "$remark" "$file"; then
    {
      echo "VLESS REALITY"
      jq -r \
        --arg port "$reality_port" \
        --arg publicKey "$public_key" \
        --arg sni "$sni" \
        --arg shortId "$short_id" \
        --arg remark "$remark" \
        '.[] | "vless://\(.uuid)@\(.domain):\($port)?type=tcp&security=reality&pbk=\($publicKey)&fp=chrome&sni=\($sni)&sid=\($shortId)&spx=%2F&flow=xtls-rprx-vision#\($remark)@\(.domain)"' \
        <<< "$clients_json"
      echo
    } >> runtime/client-links.txt
    printf '%s %s %s\n' "$remark" "$reality_port" "$dest_site" >> runtime/reality-dest-sites.txt
  else
    update_vless_domain_clients "$remark" "$clients_json" || true
  fi
}

sync_managed_reality_targets() {
  local response managed total idx inbound id remark current_target current_names lower_current_target lower_current_names site target file payload update_resp
  local readback actual_target actual_names backup_done=0
  [ -s runtime/reality-dest-sites.validated.txt ] || return 0

  response="$(api_get "/panel/api/inbounds/list")"
  jq -e '.success == true and (.obj | type == "array")' <<< "$response" >/dev/null || {
    echo "Could not inspect existing inbounds before Reality target migration." >&2
    return 1
  }
  managed="$(jq -c '[.obj[]? | select(.protocol == "vless" and ((.remark // "") | test("^auto-vless-reality-[0-9]+$")))] | sort_by(.port)' <<< "$response")"
  total="$(jq 'length' <<< "$managed")"
  [ "$total" -gt 0 ] || return 0
  local validated_count
  validated_count="$(wc -l < runtime/reality-dest-sites.validated.txt | tr -d ' ')"
  [ "$total" -le "$validated_count" ] || {
    echo "Only $validated_count Reality targets passed validation, but $total managed Reality inbounds exist." >&2
    return 1
  }

  for ((idx=0; idx<total; idx++)); do
    inbound="$(jq -c ".[$idx]" <<< "$managed")"
    id="$(jq -r '.id' <<< "$inbound")"
    remark="$(jq -r '.remark' <<< "$inbound")"
    current_target="$(jq -r 'def asobj: if type == "string" then (fromjson? // {}) else (. // {}) end; (.streamSettings | asobj | .realitySettings // {}) as $r | ($r.target // $r.dest // "")' <<< "$inbound")"
    current_names="$(jq -r 'def asobj: if type == "string" then (fromjson? // {}) else (. // {}) end; (.streamSettings | asobj | .realitySettings // {} | .serverNames // []) | join(",")' <<< "$inbound")"
    lower_current_target="$(printf '%s' "$current_target" | tr '[:upper:]' '[:lower:]')"
    lower_current_names="$(printf '%s' "$current_names" | tr '[:upper:]' '[:lower:]')"
    if [[ "$lower_current_target $lower_current_names" != *cloudflare.com* && "$lower_current_target $lower_current_names" != *cloudflare.net* ]]; then
      continue
    fi

    site="$(reality_dest_site "$idx")"
    target="${site}:443"
    file="runtime/reality-target-${id}.json"
    payload="$(jq -n --argjson inbound "$inbound" --arg target "$target" --arg sni "$site" '
      def asobj: if type == "string" then (fromjson? // {}) else (. // {}) end;
      $inbound
      | .settings = (.settings | asobj)
      | .streamSettings = (.streamSettings | asobj)
      | .sniffing = (.sniffing | asobj)
      | .streamSettings.realitySettings = (
          (.streamSettings.realitySettings // {})
          | if has("target") then .target = $target else .dest = $target end
          | .serverNames = [$sni]
        )
      | {id, enable, remark, listen, port, shareAddr, shareAddrStrategy, protocol, expiryTime, total, trafficReset, settings, streamSettings, sniffing}
    ')" || return 1
    printf '%s' "$payload" > "$file"
    chmod 600 "$file"
    if [ "$backup_done" = "0" ]; then
      backup_xui_database
      backup_done=1
    fi
    update_resp="$(api_post_json "/panel/api/inbounds/update/$id" "$file")"
    printf '%s' "$update_resp" | jq -e '.success == true' >/dev/null || {
      echo "Reality target update failed for $remark; database backup is available." >&2
      return 1
    }

    readback="$(api_get "/panel/api/inbounds/list")"
    actual_target="$(jq -r --arg remark "$remark" 'def asobj: if type == "string" then (fromjson? // {}) else (. // {}) end; .obj[]? | select(.remark == $remark) | (.streamSettings | asobj | .realitySettings // {}) as $r | ($r.target // $r.dest // "")' <<< "$readback" | head -n 1)"
    actual_names="$(jq -r --arg remark "$remark" 'def asobj: if type == "string" then (fromjson? // {}) else (. // {}) end; .obj[]? | select(.remark == $remark) | (.streamSettings | asobj | .realitySettings // {} | .serverNames // []) | join(",")' <<< "$readback" | head -n 1)"
    [ "$actual_target" = "$target" ] && [ "$actual_names" = "$site" ] || {
      echo "Reality target verification failed for $remark." >&2
      return 1
    }
    echo "Replaced Cloudflare Reality target for $remark with $target."
  done
}

write_hysteria2_optional() {
  if [ "${ENABLE_HYSTERIA:-0}" != "1" ] && [ "${ENABLE_HYSTERIA_BACKUP_NODES:-1}" != "1" ]; then
    return 0
  fi
  if [ "${ALLOW_SELF_SIGNED_TLS:-0}" != "1" ] && { [ -z "${TLS_CERT_FILE:-}" ] || [ -z "${TLS_KEY_FILE:-}" ]; }; then
    echo "Skipping Hysteria2: set TLS_CERT_FILE/TLS_KEY_FILE or ALLOW_SELF_SIGNED_TLS=1."
    return
  fi

  local cert_file key_file remark auth sub_id file obfs_type obfs_password obfs_password_encoded obfs_query comment
  if [ -n "${TLS_CERT_FILE:-}" ] && [ -n "${TLS_KEY_FILE:-}" ]; then
    cert_file="$TLS_CERT_FILE"
    key_file="$TLS_KEY_FILE"
  else
    ensure_self_signed_cert
    cert_file="/root/cert/selfsigned.crt"
    key_file="/root/cert/selfsigned.key"
  fi

  remark="auto-hysteria2-${HYSTERIA_PORT:-8443}"
  ensure_hysteria_obfs_password "$remark"
  obfs_type="${HYSTERIA_OBFS_TYPE:-salamander}"
  obfs_password="${HYSTERIA_OBFS_PASSWORD:-}"
  auth="$(rand_b64 24)"
  sub_id="${ALL_NODES_SUB_ID:-$DEFAULT_SUB_ID}"
  file="runtime/hysteria2.json"

  jq -n \
    --arg remark "$remark" \
    --argjson port "${HYSTERIA_PORT:-8443}" \
    --arg shareAddr "${SERVER_ADDR:-}" \
    --arg auth "$auth" \
    --arg email "me-hysteria2-${PRESET_CLIENT_SUFFIX}" \
    --arg subId "$sub_id" \
    --arg comment "domain-node:${SERVER_ADDR:-${TLS_SERVER_NAME:-localhost}}; generated by 3xui-selfhost-kit" \
    --arg certFile "$cert_file" \
    --arg keyFile "$key_file" \
    --arg sni "${TLS_SERVER_NAME:-${SERVER_ADDR:-localhost}}" \
    --arg obfsType "$obfs_type" \
    --arg obfsPassword "$obfs_password" \
    '{
      enable: true,
      remark: $remark,
      listen: "",
      port: $port,
      shareAddr: $shareAddr,
      shareAddrStrategy: (if $shareAddr == "" then "listen" else "custom" end),
      protocol: "hysteria",
      expiryTime: 0,
      total: 0,
      trafficReset: "never",
      settings: {
        version: 2,
        clients: [{
          auth: $auth,
          email: $email,
          limitIp: 0,
          totalGB: 0,
          expiryTime: 0,
          enable: true,
          tgId: 0,
          subId: $subId,
          comment: $comment,
          reset: 0
        }]
      },
      streamSettings: ({
        network: "hysteria",
        hysteriaSettings: {
          version: 2,
          udpIdleTimeout: 60,
          masquerade: { type: "", headers: {} }
        },
        security: "tls",
        tlsSettings: {
          serverName: $sni,
          minVersion: "1.3",
          maxVersion: "1.3",
          cipherSuites: "",
          rejectUnknownSni: false,
          disableSystemRoot: false,
          enableSessionResumption: false,
          certificates: [{
            certificateFile: $certFile,
            keyFile: $keyFile,
            oneTimeLoading: false,
            usage: "encipherment",
            buildChain: false
          }],
          alpn: ["h3"],
          echServerKeys: "",
          settings: { fingerprint: "", echConfigList: "", pinnedPeerCertSha256: [], verifyPeerCertByName: "" }
        }
      } + (if $obfsType == "salamander" then {finalmask: {udp: [{type: "salamander", settings: {password: $obfsPassword}}]}} else {} end)),
      sniffing: {
        enabled: false,
        destOverride: ["http", "tls", "quic", "fakedns"],
        metadataOnly: false,
        routeOnly: false,
        ipsExcluded: [],
        domainsExcluded: []
      }
    }' > "$file"

  recreate_inbound_if_requested "$remark"
  if add_inbound_if_missing "$remark" "$file"; then
    {
      obfs_query=""
      if [ "$obfs_type" = "salamander" ]; then
        obfs_password_encoded="$(jq -rn --arg value "$obfs_password" '$value | @uri')"
        obfs_query="&obfs=salamander&obfs-password=${obfs_password_encoded}"
      fi
      echo "Hysteria2"
      echo "hysteria2://${auth}@${SERVER_ADDR:-YOUR_SERVER_IP}:${HYSTERIA_PORT:-8443}?security=tls&sni=${TLS_SERVER_NAME:-${SERVER_ADDR:-localhost}}&alpn=h3${obfs_query}#${remark}"
      echo
    } >> runtime/client-links.txt
  fi
}

make_hysteria2_backup_client_spec() {
  local protocol="$1" domain="$2" port="$3" parent_remark="$4"
  local email auth comment sub_id
  email="me-hysteria2-backup-${protocol}-${port}-${PRESET_CLIENT_SUFFIX:-kit}"
  auth="$(openssl rand -hex 24)"
  comment="domain-node:${domain}; backup-of:${parent_remark}; generated by 3xui-selfhost-kit"
  # Each new HY2 client needs its own subscription ID.
  sub_id="$(rand_hex 8)"
  jq -n \
    --arg auth "$auth" \
    --arg email "$email" \
    --arg comment "$comment" \
    --arg subId "$sub_id" \
    '{
      auth: $auth,
      email: $email,
      limitIp: 0,
      totalGB: 0,
      expiryTime: 0,
      enable: true,
      tgId: 0,
      subId: $subId,
      comment: $comment,
      reset: 0
    }'
}

build_hysteria2_backup_client_specs() {
  local specs='[]' vless_json trojan_json spec domain port client
  [ "${ENABLE_HYSTERIA_BACKUP_NODES:-1}" = "1" ] || { printf '%s' "$specs"; return 0; }
  [ "${ENABLE_BACKUP_NODES:-1}" = "1" ] || { printf '%s' "$specs"; return 0; }

  vless_json="$(build_vless_domain_client_specs)"
  if domain_port_mode_active; then
    while IFS= read -r spec; do
      [ -n "$spec" ] || continue
      domain="$(jq -r '.domain // empty' <<< "$spec")"
      port="$(jq -r '.port // empty' <<< "$spec")"
      [ -n "$domain" ] && [ -n "$port" ] || continue
      client="$(make_hysteria2_backup_client_spec vless "$domain" "$port" "auto-vless-reality-$port")"
      specs="$(jq -c --argjson client "$client" '. + [$client]' <<< "$specs")"
    done < <(jq -c '.[] | select((.backup // false) != true)' <<< "$vless_json")
  else
    spec="$(jq -c '[.[] | select((.backup // false) != true)][0] // empty' <<< "$vless_json")"
    if [ -n "$spec" ]; then
      domain="$(jq -r '.domain // empty' <<< "$spec")"
      port="$(jq -r '.port // empty' <<< "$spec")"
      if [ -n "$domain" ] && [ -n "$port" ]; then
        client="$(make_hysteria2_backup_client_spec vless "$domain" "$port" "auto-vless-reality-$port")"
        specs="$(jq -c --argjson client "$client" '. + [$client]' <<< "$specs")"
      fi
    fi
  fi

  if [ "${ENABLE_TROJAN:-1}" = "1" ]; then
    trojan_json="$(build_trojan_domain_client_specs)"
    if domain_port_mode_active; then
      while IFS= read -r spec; do
        [ -n "$spec" ] || continue
        domain="$(jq -r '.domain // empty' <<< "$spec")"
        port="$(jq -r '.port // empty' <<< "$spec")"
        [ -n "$domain" ] && [ -n "$port" ] || continue
        client="$(make_hysteria2_backup_client_spec trojan "$domain" "$port" "auto-trojan-ws-tls-$port")"
        specs="$(jq -c --argjson client "$client" '. + [$client]' <<< "$specs")"
      done < <(jq -c '.[] | select((.backup // false) != true)' <<< "$trojan_json")
    else
      spec="$(jq -c '[.[] | select((.backup // false) != true)][0] // empty' <<< "$trojan_json")"
      if [ -n "$spec" ]; then
        domain="$(jq -r '.domain // empty' <<< "$spec")"
        port="$(jq -r '.port // empty' <<< "$spec")"
        if [ -n "$domain" ] && [ -n "$port" ]; then
          client="$(make_hysteria2_backup_client_spec trojan "$domain" "$port" "auto-trojan-ws-tls-$port")"
          specs="$(jq -c --argjson client "$client" '. + [$client]' <<< "$specs")"
        fi
      fi
    fi
  fi
  printf '%s' "$specs"
}

sync_hysteria2_backup_clients() {
  HY2_BACKUP_CLIENTS_CHANGED=0
  [ "${ENABLE_HYSTERIA_BACKUP_NODES:-1}" = "1" ] || return 0
  [ "${ENABLE_BACKUP_NODES:-1}" = "1" ] || return 0
  if [ -z "${HYSTERIA_OBFS_TYPE:-}" ] || [ "${HYSTERIA_OBFS_TYPE}" = "none" ]; then
    echo "Enabling Salamander for the managed Hysteria2 backup inbound."
    HYSTERIA_OBFS_TYPE="salamander"
    set_env_var HYSTERIA_OBFS_TYPE "salamander"
  elif [ "${HYSTERIA_OBFS_TYPE:-salamander}" != "salamander" ]; then
    echo "Skipping per-node HY2 backups: unsupported HYSTERIA_OBFS_TYPE=${HYSTERIA_OBFS_TYPE}." >&2
    return 0
  fi
  if [ -z "${TLS_CERT_FILE:-}" ] || [ -z "${TLS_KEY_FILE:-}" ] || [ -z "${TLS_SERVER_NAME:-}" ]; then
    echo "Skipping per-node HY2 backups: a trusted TLS certificate and TLS_SERVER_NAME are required."
    return 0
  fi
  if ! docker exec "${XUI_CONTAINER:-3xui}" test -s "$TLS_CERT_FILE" >/dev/null 2>&1 || ! docker exec "${XUI_CONTAINER:-3xui}" test -s "$TLS_KEY_FILE" >/dev/null 2>&1; then
    echo "Skipping per-node HY2 backups: the configured TLS certificate/key are not readable inside the 3x-ui container."
    return 0
  fi

  local remark response inbound id stream mask specs expected_count old_clients file
  local readback actual_count duplicate_auths actual_emails missing_count duplicate_specs invalid_auths
  local missing_specs actual_backup_clients duplicate_emails metadata_specs metadata_count
  local metadata_mismatch disabled_count encoded_email email
  local client_json client_index=0 client_resp payload_email api_message updated=0
  remark="auto-hysteria2-${HYSTERIA_PORT:-8443}"
  if ! inbound_exists "$remark"; then
    write_hysteria2_optional
  fi
  response="$(api_get "/panel/api/inbounds/list")"
  inbound="$(jq -c --arg remark "$remark" '.obj[]? | select(.remark == $remark and .protocol == "hysteria")' <<< "$response" | head -n 1)"
  if [ -z "$inbound" ]; then
    echo "Skipping per-node HY2 backups: Hysteria2 inbound $remark is not available."
    return 0
  fi

  stream="$(jq -c 'def asobj: if type == "string" then (fromjson? // {}) else (. // {}) end; .streamSettings | asobj' <<< "$inbound")"
  mask="$(jq -r '.finalmask.udp[]? | select(.type == "salamander") | .settings.password // empty' <<< "$stream" | head -n 1)"
  if [ -z "$mask" ]; then
    ensure_hysteria_obfs_password "$remark"
    backup_xui_database
    update_existing_hysteria_obfs "$remark" || {
      echo "Could not enable Salamander obfuscation on $remark; no backup clients were added." >&2
      return 1
    }
    HY2_BACKUP_CLIENTS_CHANGED=1
    response="$(api_get "/panel/api/inbounds/list")"
    inbound="$(jq -c --arg remark "$remark" '.obj[]? | select(.remark == $remark and .protocol == "hysteria")' <<< "$response" | head -n 1)"
    [ -n "$inbound" ] || return 1
  fi

  specs="$(build_hysteria2_backup_client_specs)"
  expected_count="$(jq 'length' <<< "$specs")"
  [ "$expected_count" -gt 0 ] || {
    echo "No eligible VLESS/Trojan primary nodes were found for HY2 backup clients."
    return 0
  }

  id="$(jq -r '.id' <<< "$inbound")"
  old_clients="$(jq -S -c 'def asobj: if type == "string" then (fromjson? // {}) else (. // {}) end; (.settings | asobj | .clients // [])' <<< "$inbound")"
  duplicate_specs="$(jq '[.[].email] | length - (unique | length)' <<< "$specs")"
  [ "$duplicate_specs" = "0" ] || {
    echo "HY2 backup client generation produced duplicate email identities; refusing an ambiguous sync." >&2
    return 1
  }
  actual_emails="$(jq -c '[.[] | select((.email // "") | startswith("me-hysteria2-backup-")) | .email] | unique' <<< "$old_clients")"
  missing_specs="$(jq -c --argjson actual "$actual_emails" '[.[] | select(.email as $email | ($actual | index($email)) == null)]' <<< "$specs")"
  missing_count="$(jq 'length' <<< "$missing_specs")"
  metadata_specs="$(jq -cn --argjson specs "$specs" --argjson clients "$old_clients" '
    [
      $specs[] as $spec
      | ($clients[]? | select(.email == $spec.email)) as $client
      | select(
          ($client.comment // "") != ($spec.comment // "")
          or ($client.enable != true)
        )
      | $spec
    ]
  ')"
  metadata_count="$(jq 'length' <<< "$metadata_specs")"
  if [ "$missing_count" -gt 0 ] || [ "$metadata_count" -gt 0 ]; then
    backup_xui_database
    updated=1
  fi
  if [ "$missing_count" -gt 0 ]; then
    # 3x-ui v3.4+ ignores settings.clients on /inbounds/update. Use the
    # dedicated clients API to create/attach each backup identity to this HY2
    # inbound. Existing email records keep their stored auth credentials.
    while IFS= read -r client_json; do
      [ -n "$client_json" ] || continue
      file="runtime/hysteria2-backup-client-$id-$client_index.json"
      jq -n --argjson client "$client_json" --argjson inboundId "$id" \
        '{client: $client, inboundIds: [$inboundId]}' > "$file"
      chmod 600 "$file"
      payload_email="$(jq -r '.client.email // empty' "$file")"
      if [ "$payload_email" != "$(jq -r '.email' <<< "$client_json")" ]; then
        rm -f "$file"
        echo "HY2 backup client payload validation failed: the email field was not preserved in the API request." >&2
        return 1
      fi
      if client_resp="$(api_post_json "/panel/api/clients/add" "$file" 2>/dev/null)"; then
        if ! printf '%s' "$client_resp" | jq -e '.success == true' >/dev/null; then
          api_message="$(jq -r '.msg // .message // "unknown API error"' <<< "$client_resp" 2>/dev/null || printf 'unparseable API response')"
          rm -f "$file"
          echo "3x-ui rejected HY2 backup client $payload_email: ${api_message}" >&2
          return 1
        fi
      else
        rm -f "$file"
        echo "HY2 backup client API request failed for $payload_email; no success was assumed." >&2
        return 1
      fi
      rm -f "$file"
      client_index=$((client_index + 1))
    done <<< "$(jq -c '.[]' <<< "$missing_specs")"
  fi

  # Repair only metadata for already attached kit-owned backup identities;
  # never rotate or overwrite their existing auth credentials.
  client_index=0
  while IFS= read -r client_json; do
    [ -n "$client_json" ] || continue
    email="$(jq -r '.email' <<< "$client_json")"
    encoded_email="$(jq -rn --arg value "$email" '$value | @uri')"
    file="runtime/hysteria2-backup-client-meta-$id-$client_index.json"
    jq -n --arg comment "$(jq -r '.comment // ""' <<< "$client_json")" \
      '{comment: $comment, enable: true}' > "$file"
    chmod 600 "$file"
    if client_resp="$(api_post_json "/panel/api/clients/update/$encoded_email" "$file" 2>/dev/null)"; then
      printf '%s' "$client_resp" | jq -e '.success == true' >/dev/null || \
        echo "3x-ui did not confirm HY2 backup metadata repair; live read-back will verify it." >&2
    else
      echo "HY2 backup metadata repair request failed; live read-back will verify it." >&2
    fi
    rm -f "$file"
    client_index=$((client_index + 1))
  done <<< "$(jq -c '.[]' <<< "$metadata_specs")"

  readback="$(api_get "/panel/api/inbounds/list")"
  actual_backup_clients="$(jq -c --arg remark "$remark" '
    def asobj: if type == "string" then (fromjson? // {}) else (. // {}) end;
    [
      .obj[]?
      | select(.remark == $remark and .protocol == "hysteria")
      | (.settings | asobj | .clients // [])[]?
      | select((.email // "") | startswith("me-hysteria2-backup-"))
    ]
  ' <<< "$readback")"
  actual_emails="$(jq -c '[.[].email] | unique' <<< "$actual_backup_clients")"
  actual_count="$(jq 'length' <<< "$actual_emails")"
  missing_count="$(jq -n --argjson specs "$specs" --argjson actual "$actual_emails" '[ $specs[] | select(.email as $email | ($actual | index($email)) == null) ] | length')"
  duplicate_emails="$(jq '[.[].email] | length - (unique | length)' <<< "$actual_backup_clients")"
  duplicate_auths="$(jq '[.[].auth | select(type == "string" and length > 0)] | group_by(.) | map(select(length > 1)) | length' <<< "$actual_backup_clients")"
  invalid_auths="$(jq '[.[] | select((.auth | type) != "string" or (.auth | length) < 32)] | length' <<< "$actual_backup_clients")"
  disabled_count="$(jq '[.[] | select(.enable != true)] | length' <<< "$actual_backup_clients")"
  metadata_mismatch="$(jq -n --argjson specs "$specs" --argjson actual "$actual_backup_clients" '
    [
      $specs[] as $spec
      | ($actual[]? | select(.email == $spec.email)) as $client
      | select(
          ($client.comment // "") != ($spec.comment // "")
          or ($client.enable != true)
        )
    ] | length
  ')"
  [ "$missing_count" = "0" ] || {
    echo "HY2 backup client verification failed: $missing_count expected client(s) are missing from the live inbound." >&2
    return 1
  }
  [ "$duplicate_emails" = "0" ] || {
    echo "HY2 backup client verification failed: duplicate email identities were detected." >&2
    return 1
  }
  [ "$duplicate_auths" = "0" ] || {
    echo "HY2 backup client verification failed: duplicate authentication values were detected." >&2
    return 1
  }
  [ "$invalid_auths" = "0" ] || {
    echo "HY2 backup client verification failed: one or more clients have an empty/invalid auth value." >&2
    return 1
  }
  [ "$disabled_count" = "0" ] || {
    echo "HY2 backup client verification failed: one or more backup clients are disabled." >&2
    return 1
  }
  [ "$metadata_mismatch" = "0" ] || {
    echo "HY2 backup client verification failed: comment/enable metadata did not persist." >&2
    return 1
  }
  if [ "$updated" = "1" ]; then
    HY2_BACKUP_CLIENTS_CHANGED=1
  fi
  echo "Verified $actual_count individually authenticated HY2 backup clients on UDP port ${HYSTERIA_PORT:-8443} (one per VLESS primary)."
}

write_trojan_per_domain() {
  if [ "${ALLOW_SELF_SIGNED_TLS:-0}" != "1" ] && { [ -z "${TLS_CERT_FILE:-}" ] || [ -z "${TLS_KEY_FILE:-}" ]; }; then
    echo "Skipping Trojan: set TLS_CERT_FILE/TLS_KEY_FILE or ALLOW_SELF_SIGNED_TLS=1."
    return
  fi

  local cert_file key_file clients_json spec domain port remark file client_json safe
  if [ -n "${TLS_CERT_FILE:-}" ] && [ -n "${TLS_KEY_FILE:-}" ]; then
    cert_file="$TLS_CERT_FILE"
    key_file="$TLS_KEY_FILE"
  else
    ensure_self_signed_cert
    cert_file="/root/cert/selfsigned.crt"
    key_file="/root/cert/selfsigned.key"
  fi

  clients_json="$(build_trojan_domain_client_specs)"

  while IFS= read -r spec; do
    [ -n "$spec" ] || continue
    domain="$(printf '%s' "$spec" | jq -r '.domain')"
    port="$(printf '%s' "$spec" | jq -r '.port')"
    safe="$(safe_node_label "$domain")"
    [ -n "$safe" ] || safe="domain"
    remark="auto-trojan-ws-tls-${port}"
    if [ "${BACKUPS_ONLY:-0}" = "1" ]; then
      if [ "$(jq -r '.backup // false' <<< "$spec")" != "true" ] || inbound_exists "$remark"; then continue; fi
    fi
    file="runtime/trojan-ws-tls-${port}-${safe}.json"
    client_json="$(printf '%s' "$spec" | jq -s '.')"

    # Non-Trojan handshakes fall back to the local masquerade site (Caddy :80)
    # so probes see a real website instead of a proxy signature.
    jq -n \
      --arg remark "$remark" \
      --argjson port "$port" \
      --arg shareAddr "$domain" \
      --argjson clients "$client_json" \
      --arg certFile "$cert_file" \
      --arg keyFile "$key_file" \
      --arg sni "$domain" \
      '{
        enable: true,
        remark: $remark,
        listen: "",
        port: $port,
        shareAddr: $shareAddr,
        shareAddrStrategy: "custom",
        protocol: "trojan",
        expiryTime: 0,
        total: 0,
        trafficReset: "never",
        settings: {
          clients: ($clients | map({
            password: .password,
            email: .email,
            limitIp: 0,
            totalGB: 0,
            expiryTime: 0,
            enable: true,
            tgId: 0,
            subId: .subId,
            comment: ("domain-node:" + .domain + "; generated by 3xui-selfhost-kit"),
            reset: 0
          })),
          fallbacks: [{dest: "127.0.0.1:80"}]
        },
        streamSettings: {
          network: "ws",
          wsSettings: { acceptProxyProtocol: false, path: "/trojan", host: $sni, headers: {}, heartbeatPeriod: 0 },
          security: "tls",
          tlsSettings: {
            serverName: $sni,
            minVersion: "1.2",
            maxVersion: "1.3",
            cipherSuites: "",
            rejectUnknownSni: false,
            disableSystemRoot: false,
            enableSessionResumption: false,
            certificates: [{
              certificateFile: $certFile,
              keyFile: $keyFile,
              oneTimeLoading: false,
              usage: "encipherment",
              buildChain: false
            }],
            alpn: ["h2", "http/1.1"],
            echServerKeys: "",
            settings: { fingerprint: "chrome", echConfigList: "", pinnedPeerCertSha256: [], verifyPeerCertByName: "" }
          }
        },
        sniffing: {
          enabled: true,
          destOverride: ["http", "tls", "quic", "fakedns"],
          metadataOnly: false,
          routeOnly: false,
          ipsExcluded: [],
          domainsExcluded: []
        }
      }' > "$file"

    recreate_inbound_if_requested "$remark"
    if add_inbound_if_missing "$remark" "$file"; then
      {
        echo "Trojan WS TLS"
        printf '%s\n' "$spec" | jq -r \
          --arg remark "$remark" \
          '"trojan://\(.password)@\(.domain):\(.port)?type=ws&security=tls&sni=\(.domain)&path=%2Ftrojan#\($remark)@\(.domain)"'
        echo
      } >> runtime/client-links.txt
    else
      if [ "${BACKUPS_ONLY:-0}" = "1" ]; then return 1; fi
      update_trojan_domain_clients "$remark" "$client_json" "$domain" || true
    fi
  done < <(printf '%s' "$clients_json" | jq -c '.[]')
}

write_trojan_optional() {
  return 0
  if domain_port_mode_active; then
    write_trojan_per_domain
    return
  fi
  if [ "${ALLOW_SELF_SIGNED_TLS:-0}" != "1" ] && { [ -z "${TLS_CERT_FILE:-}" ] || [ -z "${TLS_KEY_FILE:-}" ]; }; then
    echo "Skipping Trojan: set TLS_CERT_FILE/TLS_KEY_FILE or ALLOW_SELF_SIGNED_TLS=1."
    return
  fi

  local cert_file key_file remark password sub_id file
  if [ -n "${TLS_CERT_FILE:-}" ] && [ -n "${TLS_KEY_FILE:-}" ]; then
    cert_file="$TLS_CERT_FILE"
    key_file="$TLS_KEY_FILE"
  else
    ensure_self_signed_cert
    cert_file="/root/cert/selfsigned.crt"
    key_file="/root/cert/selfsigned.key"
  fi

  remark="auto-trojan-ws-tls-${TROJAN_PORT:-9443}"
  password="$(rand_b64 24)"
  sub_id="${ALL_NODES_SUB_ID:-$DEFAULT_SUB_ID}"
  file="runtime/trojan-ws-tls.json"

  # Non-Trojan handshakes fall back to the local masquerade site (Caddy :80)
  # so probes see a real website instead of a proxy signature.
  jq -n \
    --arg remark "$remark" \
    --argjson port "${TROJAN_PORT:-9443}" \
    --arg shareAddr "${SERVER_ADDR:-}" \
    --arg password "$password" \
    --arg email "me-trojan-${PRESET_CLIENT_SUFFIX}" \
    --arg subId "$sub_id" \
    --arg certFile "$cert_file" \
    --arg keyFile "$key_file" \
    --arg sni "${TLS_SERVER_NAME:-${SERVER_ADDR:-localhost}}" \
    '{
      enable: true,
      remark: $remark,
      listen: "",
      port: $port,
      shareAddr: $shareAddr,
      shareAddrStrategy: (if $shareAddr == "" then "listen" else "custom" end),
      protocol: "trojan",
      expiryTime: 0,
      total: 0,
      trafficReset: "never",
      settings: {
        clients: [{
          password: $password,
          email: $email,
          limitIp: 0,
          totalGB: 0,
          expiryTime: 0,
          enable: true,
          tgId: 0,
          subId: $subId,
          comment: "generated by 3xui-selfhost-kit",
          reset: 0
        }],
        fallbacks: [{dest: "127.0.0.1:80"}]
      },
      streamSettings: {
        network: "ws",
        wsSettings: { acceptProxyProtocol: false, path: "/trojan", host: $sni, headers: {}, heartbeatPeriod: 0 },
        security: "tls",
        tlsSettings: {
          serverName: $sni,
          minVersion: "1.2",
          maxVersion: "1.3",
          cipherSuites: "",
          rejectUnknownSni: false,
          disableSystemRoot: false,
          enableSessionResumption: false,
          certificates: [{
            certificateFile: $certFile,
            keyFile: $keyFile,
            oneTimeLoading: false,
            usage: "encipherment",
            buildChain: false
          }],
          alpn: ["h2", "http/1.1"],
          echServerKeys: "",
          settings: { fingerprint: "chrome", echConfigList: "", pinnedPeerCertSha256: [], verifyPeerCertByName: "" }
        }
      },
      sniffing: {
        enabled: true,
        destOverride: ["http", "tls", "quic", "fakedns"],
        metadataOnly: false,
        routeOnly: false,
        ipsExcluded: [],
        domainsExcluded: []
      }
    }' > "$file"

  recreate_inbound_if_requested "$remark"
  if add_inbound_if_missing "$remark" "$file"; then
    {
      echo "Trojan WS TLS"
      echo "trojan://${password}@${SERVER_ADDR:-YOUR_SERVER_IP}:${TROJAN_PORT:-9443}?type=ws&security=tls&sni=${TLS_SERVER_NAME:-${SERVER_ADDR:-localhost}}&path=%2Ftrojan#${remark}"
      echo
    } >> runtime/client-links.txt
  fi
}

write_shadowsocks_optional() {
  if [ "${ENABLE_SHADOWSOCKS:-0}" != "1" ]; then
    return 0
  fi
  local remark server_password client_password sub_id file ss_userinfo
  remark="auto-shadowsocks-2022-${SHADOWSOCKS_PORT:-8388}"
  server_password="$(rand_b64 32)"
  client_password="$(rand_b64 32)"
  ss_userinfo="$(printf '%s' "2022-blake3-aes-256-gcm:${server_password}:${client_password}" | b64_url_no_pad)"
  sub_id="${ALL_NODES_SUB_ID:-$DEFAULT_SUB_ID}"
  file="runtime/shadowsocks-2022.json"

  jq -n \
    --arg remark "$remark" \
    --argjson port "${SHADOWSOCKS_PORT:-8388}" \
    --arg shareAddr "${SERVER_ADDR:-}" \
    --arg serverPassword "$server_password" \
    --arg clientPassword "$client_password" \
    --arg email "me-shadowsocks-${PRESET_CLIENT_SUFFIX}" \
    --arg subId "$sub_id" \
    '{
      enable: true,
      remark: $remark,
      listen: "",
      port: $port,
      shareAddr: $shareAddr,
      shareAddrStrategy: (if $shareAddr == "" then "listen" else "custom" end),
      protocol: "shadowsocks",
      expiryTime: 0,
      total: 0,
      trafficReset: "never",
      settings: {
        method: "2022-blake3-aes-256-gcm",
        password: $serverPassword,
        network: "tcp,udp",
        clients: [{
          method: "",
          password: $clientPassword,
          email: $email,
          limitIp: 0,
          totalGB: 0,
          expiryTime: 0,
          enable: true,
          tgId: 0,
          subId: $subId,
          comment: "generated by 3xui-selfhost-kit",
          reset: 0
        }],
        ivCheck: false
      },
      streamSettings: {
        network: "tcp",
        tcpSettings: { header: { type: "none" } },
        security: "none"
      },
      sniffing: {
        enabled: true,
        destOverride: ["http", "tls", "quic", "fakedns"],
        metadataOnly: false,
        routeOnly: false,
        ipsExcluded: [],
        domainsExcluded: []
      }
    }' > "$file"

  recreate_inbound_if_requested "$remark"
  if add_inbound_if_missing "$remark" "$file"; then
    {
      echo "Shadowsocks 2022"
      echo "ss://${ss_userinfo}@${SERVER_ADDR:-YOUR_SERVER_IP}:${SHADOWSOCKS_PORT:-8388}#${remark}"
      echo
    } >> runtime/client-links.txt
  fi
}

ensure_adspower_proxy_env() {
  if [ -z "${ADSPOWER_PROXY_PORT:-}" ]; then
    ADSPOWER_PROXY_PORT="31081"
    set_env_var ADSPOWER_PROXY_PORT "$ADSPOWER_PROXY_PORT"
  fi
  validate_port ADSPOWER_PROXY_PORT "$ADSPOWER_PROXY_PORT"

  if [ -z "${ADSPOWER_PROXY_REMARK:-}" ]; then
    ADSPOWER_PROXY_REMARK="auto-adspower-mixed-${ADSPOWER_PROXY_PORT}"
    set_env_var ADSPOWER_PROXY_REMARK "$ADSPOWER_PROXY_REMARK"
  fi
  if [ -z "${ADSPOWER_PROXY_LISTEN:-}" ]; then
    ADSPOWER_PROXY_LISTEN="0.0.0.0"
    set_env_var ADSPOWER_PROXY_LISTEN "$ADSPOWER_PROXY_LISTEN"
  fi
  if [ -z "${ADSPOWER_PROXY_USER:-}" ]; then
    ADSPOWER_PROXY_USER="u$(rand_hex 4)"
    set_env_var ADSPOWER_PROXY_USER "$ADSPOWER_PROXY_USER"
  fi
  if [ -z "${ADSPOWER_PROXY_PASS:-}" ]; then
    ADSPOWER_PROXY_PASS="$(rand_b64 18)"
    set_env_var ADSPOWER_PROXY_PASS "$ADSPOWER_PROXY_PASS"
  fi
  if [ -z "${ADSPOWER_PROXY_UDP:-}" ]; then
    ADSPOWER_PROXY_UDP="0"
    set_env_var ADSPOWER_PROXY_UDP "$ADSPOWER_PROXY_UDP"
  fi
  export ADSPOWER_PROXY_PORT ADSPOWER_PROXY_REMARK ADSPOWER_PROXY_LISTEN ADSPOWER_PROXY_USER ADSPOWER_PROXY_PASS ADSPOWER_PROXY_UDP
}

write_adspower_proxy_info() {
  local file="runtime/adspower-proxy.txt"
  local host="${SERVER_ADDR:-YOUR_SERVER_IP}"
  cat > "$file" <<EOF
AdsPower fingerprint browser proxy

Fill AdsPower proxy fields like this:
  Proxy type: Socks5
  Host: ${host}
  Port: ${ADSPOWER_PROXY_PORT}
  Proxy account: ${ADSPOWER_PROXY_USER}
  Proxy password: ${ADSPOWER_PROXY_PASS}

3X-UI inbound:
  Protocol: mixed
  Remark: ${ADSPOWER_PROXY_REMARK}
  Listen: ${ADSPOWER_PROXY_LISTEN}

Test:
  curl --socks5-hostname '${ADSPOWER_PROXY_USER}:${ADSPOWER_PROXY_PASS}@${host}:${ADSPOWER_PROXY_PORT}' https://api.ipify.org

Note:
  Use Socks5 in AdsPower. The 3X-UI protocol is mixed, but the HTTP proxy mode may fail CONNECT checks in some clients.
EOF
  chmod 600 "$file"
}

write_adspower_proxy_optional() {
  if [ "$(truthy "${ENABLE_ADSPOWER_PROXY:-0}")" != "true" ]; then
    return 0
  fi

  ensure_adspower_proxy_env

  local remark file config_listen
  remark="$ADSPOWER_PROXY_REMARK"
  file="runtime/adspower-mixed-${ADSPOWER_PROXY_PORT}.json"
  config_listen="$ADSPOWER_PROXY_LISTEN"
  case "$config_listen" in
    0.0.0.0|::) config_listen="" ;;
  esac

  jq -n \
    --arg remark "$remark" \
    --arg listen "$config_listen" \
    --argjson port "$ADSPOWER_PROXY_PORT" \
    --arg shareAddr "${SERVER_ADDR:-}" \
    --arg user "$ADSPOWER_PROXY_USER" \
    --arg pass "$ADSPOWER_PROXY_PASS" \
    --arg udp "$ADSPOWER_PROXY_UDP" \
    '{
      enable: true,
      remark: $remark,
      listen: $listen,
      port: $port,
      shareAddr: $shareAddr,
      shareAddrStrategy: (if $shareAddr == "" then "listen" else "custom" end),
      protocol: "mixed",
      expiryTime: 0,
      total: 0,
      trafficReset: "never",
      settings: {
        accounts: [{user: $user, pass: $pass}],
        auth: "password",
        ip: "127.0.0.1",
        udp: ($udp == "1" or $udp == "true" or $udp == "TRUE" or $udp == "yes" or $udp == "YES" or $udp == "on" or $udp == "ON")
      },
      streamSettings: {
        network: "tcp",
        tcpSettings: {header: {type: "none"}},
        security: "none"
      },
      sniffing: {
        enabled: false,
        destOverride: ["http", "tls", "quic", "fakedns"],
        metadataOnly: false,
        routeOnly: false,
        ipsExcluded: [],
        domainsExcluded: []
      }
    }' > "$file"

  recreate_inbound_if_requested "$remark"
  if inbound_exists "$remark"; then
    update_inbound_by_remark "$remark" "$file"
  else
    add_inbound_if_missing "$remark" "$file"
  fi

  write_adspower_proxy_info
  {
    echo "AdsPower fingerprint browser proxy"
    echo "3X-UI protocol: mixed"
    echo "AdsPower proxy type: Socks5"
    echo "socks5://${ADSPOWER_PROXY_USER}:${ADSPOWER_PROXY_PASS}@${SERVER_ADDR:-YOUR_SERVER_IP}:${ADSPOWER_PROXY_PORT}"
    echo "Config: runtime/adspower-proxy.txt"
    echo
  } >> runtime/client-links.txt

  ensure_direct_inbound_route "in-${ADSPOWER_PROXY_PORT}-tcp" "AdsPower mixed/Socks5"
}

write_dokodemo_inbound() {
  local listen="$1"
  local port="$2"
  local target_address="$3"
  local target_port="$4"
  local network="${5:-tcp}"
  local follow="${6:-0}"
  local tproxy="${7:-off}"
  local remark file

  [ -n "$port" ] || { echo "Dokodemo listen port is empty." >&2; return 1; }
  [ -n "$target_address" ] || { echo "Dokodemo target address is empty." >&2; return 1; }
  [ -n "$target_port" ] || { echo "Dokodemo target port is empty." >&2; return 1; }

  case "$listen" in
    0.0.0.0|::)
      echo "WARNING: dokodemo-door tunnel on ${listen}:${port} is an unauthenticated public forwarder." >&2
      echo "WARNING: Anyone on the internet can use it to reach ${target_address}:${target_port}. Use 127.0.0.1 unless the forward is meant to be public." >&2
      ;;
  esac

  remark="auto-dokodemo-door-${port}"
  file="runtime/dokodemo-door-${port}.json"

  case "$network" in
    tcp|udp|tcp,udp) ;;
    *) echo "DOKODEMO_NETWORK must be tcp, udp, or tcp,udp." >&2; return 1 ;;
  esac
  case "$follow" in
    y|Y|yes|YES|1|true|TRUE) follow=1 ;;
    *) follow=0 ;;
  esac

  jq -n \
    --arg remark "$remark" \
    --arg listen "$listen" \
    --argjson port "$port" \
    --arg targetAddress "$target_address" \
    --argjson targetPort "$target_port" \
    --arg network "$network" \
    --arg follow "$follow" \
    --arg tproxy "$tproxy" \
    '{
      enable: true,
      remark: $remark,
      listen: $listen,
      port: $port,
      shareAddr: "",
      shareAddrStrategy: "listen",
      protocol: "tunnel",
      expiryTime: 0,
      total: 0,
      trafficReset: "never",
      settings: {
        rewriteAddress: $targetAddress,
        rewritePort: $targetPort,
        allowedNetwork: $network,
        followRedirect: ($follow == "1"),
        portMap: {}
      },
      streamSettings: (
        {security: "none"}
        | if $tproxy != "" and $tproxy != "off" then .sockopt = {tproxy: $tproxy} else . end
      ),
      sniffing: {enabled: false}
    }' > "$file"

  recreate_inbound_if_requested "$remark"
  if [ "${RECREATE_DOKODEMO_INBOUND:-0}" = "1" ]; then
    delete_inbound_by_remark "$remark"
  fi
  if add_inbound_if_missing "$remark" "$file"; then
    {
      echo "dokodemo-door forwarder (3X-UI protocol: tunnel)"
      echo "${listen}:${port} -> ${target_address}:${target_port} (${network})"
      echo
    } >> runtime/client-links.txt
  fi

  ensure_dokodemo_direct_route "$port" "$network"
}

write_dokodemo_optional() {
  local entry port target_address target_port network listen follow tproxy

  if [ -n "${DOKODEMO_FORWARDS:-}" ]; then
    while IFS= read -r entry; do
      entry="${entry#"${entry%%[![:space:]]*}"}"
      entry="${entry%"${entry##*[![:space:]]}"}"
      [ -n "$entry" ] || continue
      IFS=',' read -r port target_address target_port network listen follow tproxy _extra <<< "$entry"
      port="${port:-}"
      target_address="${target_address:-}"
      target_port="${target_port:-}"
      network="${network:-tcp}"
      listen="${listen:-127.0.0.1}"
      follow="${follow:-0}"
      tproxy="${tproxy:-off}"
      write_dokodemo_inbound "$listen" "$port" "$target_address" "$target_port" "$network" "$follow" "$tproxy"
    done < <(printf '%s\n' "$DOKODEMO_FORWARDS" | tr ';' '\n')
    return 0
  fi

  if [ "${ENABLE_DOKODEMO:-0}" != "1" ]; then
    return 0
  fi
  write_dokodemo_inbound \
    "${DOKODEMO_LISTEN:-127.0.0.1}" \
    "${DOKODEMO_PORT:-}" \
    "${DOKODEMO_TARGET_ADDRESS:-}" \
    "${DOKODEMO_TARGET_PORT:-}" \
    "${DOKODEMO_NETWORK:-tcp}" \
    "${DOKODEMO_FOLLOW_REDIRECT:-0}" \
    "${DOKODEMO_TPROXY:-off}"
}

ensure_dokodemo_direct_route() {
  local port="$1"
  local network="$2"
  local tag
  tag="in-${port}-${network}"
  ensure_direct_inbound_route "$tag" "Dokodemo-door"
}

ensure_direct_inbound_route() {
  local tag="$1"
  local label="${2:-Inbound}"
  local resp template new tmp_out safe_tag
  safe_tag="$(printf '%s' "$tag" | tr -c 'A-Za-z0-9_.-' '_')"
  resp="$(api_post_form "/panel/api/xray/")"
  template="$(printf '%s' "$resp" | jq -r '.obj' | jq '.xraySetting')"
  new="$(jq --arg tag "$tag" '
    def has_tag:
      (.inboundTag // []) as $tags
      | if ($tags | type) == "array" then ($tags | index($tag)) != null else $tags == $tag end;
    .routing = (.routing // {})
    | .routing.rules = (
        [{type:"field", inboundTag:[$tag], outboundTag:"direct"}]
        + ((.routing.rules // []) | map(select(has_tag | not)))
      )
  ' <<<"$template")"

  if [ "$(jq -cS . <<< "$template")" = "$(jq -cS . <<< "$new")" ]; then
    echo "${label} direct route already current; no write."
    return 0
  fi
  tmp_out="runtime/xray-with-direct-route-${safe_tag}.json"
  printf '%s\n' "$new" > "$tmp_out"
  api_post_form "/panel/api/xray/update" \
    --data-urlencode "xraySetting=$(cat "$tmp_out")" \
    --data-urlencode "outboundTestUrl=https://www.google.com/generate_204" | jq .
  echo "${label} direct route ensured: ${tag} -> direct"
}

apply_chain_optional() {
  if [ "${CHAIN_ENABLED:-0}" != "1" ]; then
    return 0
  fi
  [ -n "${CHAIN_ADDRESS:-}" ] || { echo "CHAIN_ENABLED=1 but CHAIN_ADDRESS is empty." >&2; return; }
  [ -n "${CHAIN_PORT:-}" ] || { echo "CHAIN_ENABLED=1 but CHAIN_PORT is empty." >&2; return; }

  local resp template new tmp_out outbound tag
  tag="chain-${CHAIN_TYPE:-socks}"
  resp="$(api_post_form "/panel/api/xray/")"
  template="$(printf '%s' "$resp" | jq -r '.obj' | jq '.xraySetting')"

  case "${CHAIN_TYPE:-socks}" in
    socks)
      outbound="$(jq -n --arg tag "$tag" --arg addr "$CHAIN_ADDRESS" --argjson port "$CHAIN_PORT" --arg user "${CHAIN_USER:-}" --arg pass "${CHAIN_PASS:-}" '
        {tag:$tag, protocol:"socks", settings:{servers:[{address:$addr, port:$port}]}}
        | if $user != "" then .settings.servers[0].users=[{user:$user, pass:$pass}] else . end
      ')"
      ;;
    http)
      outbound="$(jq -n --arg tag "$tag" --arg addr "$CHAIN_ADDRESS" --argjson port "$CHAIN_PORT" --arg user "${CHAIN_USER:-}" --arg pass "${CHAIN_PASS:-}" '
        {tag:$tag, protocol:"http", settings:{servers:[{address:$addr, port:$port}]}}
        | if $user != "" then .settings.servers[0].users=[{user:$user, pass:$pass}] else . end
      ')"
      ;;
    trojan)
      [ -n "${CHAIN_PASS:-}" ] || { echo "CHAIN_TYPE=trojan requires CHAIN_PASS." >&2; return; }
      outbound="$(jq -n \
        --arg tag "$tag" \
        --arg addr "$CHAIN_ADDRESS" \
        --argjson port "$CHAIN_PORT" \
        --arg pass "$CHAIN_PASS" \
        --arg sni "${CHAIN_SERVER_NAME:-$CHAIN_ADDRESS}" \
        --arg allowInsecure "${CHAIN_ALLOW_INSECURE:-0}" '
        {
          tag:$tag,
          protocol:"trojan",
          settings:{servers:[{address:$addr, port:$port, password:$pass}]},
          streamSettings:{
            network:"tcp",
            security:"tls",
            tlsSettings:{
              serverName:$sni,
              allowInsecure:($allowInsecure == "1"),
              fingerprint:"chrome"
            }
          }
        }
      ')"
      ;;
    *)
      echo "CHAIN_TYPE currently supports socks, http, or trojan for fully automatic Xray-template wiring." >&2
      return
      ;;
  esac

  new="$(jq --argjson outbound "$outbound" --arg tag "$tag" --arg mode "${CHAIN_MODE:-manual}" '
    .outbounds = ((.outbounds // []) | map(select(.tag != $tag)) + [$outbound])
    | if $mode == "all" then
        .routing = (.routing // {})
        | .routing.rules = (
            (.routing.rules // []) as $rules
            | ($rules | map(select((.inboundTag? != null) and (.outboundTag != $tag))))
            + [{type:"field", network:"tcp,udp", outboundTag:$tag}]
            + ($rules | map(select((.inboundTag? == null) and (.outboundTag != $tag))))
          )
      else . end
  ' <<<"$template")"

  if [ "$(jq -cS . <<< "$template")" = "$(jq -cS . <<< "$new")" ]; then
    echo "Chain outbound already current; no write."
    return 0
  fi
  tmp_out="runtime/xray-with-chain.json"
  printf '%s\n' "$new" > "$tmp_out"
  api_post_form "/panel/api/xray/update" \
    --data-urlencode "xraySetting=$(cat "$tmp_out")" \
    --data-urlencode "outboundTestUrl=https://www.google.com/generate_204" | jq .
  echo "Chain outbound added: $tag"
}

sync_all_subscription_id() {
  [ "$(truthy "${XUI_BUILTIN_ALL_NODES:-1}")" = "true" ] || return 0
  [ -n "${ALL_NODES_SUB_ID:-}" ] || return 0

  local resp updates payload id file domain_mode
  if domain_node_mode_active; then
    domain_mode=true
  else
    domain_mode=false
  fi
  resp="$(api_get "/panel/api/inbounds/list" 2>/dev/null || true)"
  [ -n "$resp" ] || return 0
  printf '%s\n' "$resp" > runtime/inbounds-for-default-subid-sync.json

  updates="$(
    jq -c --arg subId "$ALL_NODES_SUB_ID" --argjson domainMode "$domain_mode" '
      def obj:
        if type == "string" then (fromjson? // {}) else (. // {}) end;
      def subscribable_client:
        type == "object";
      def domain_node:
        ((.comment // "") | startswith("domain-node:"));
      def generated_kit_client:
        (((.comment // "") | contains("generated by 3xui-selfhost-kit"))
        or ((.email // "") | test("^me-(vless|trojan|shadowsocks|hysteria2)-")));
      def desired_subid:
        if ((.email // "") | startswith("me-hysteria2-backup-")) then (.subId // "")
        elif $domainMode then
          if domain_node then $subId
          elif generated_kit_client then ""
          else (.subId // "")
          end
        else $subId
        end;
      .obj[]? as $inbound
      | ($inbound.settings | obj) as $settings
      | ($settings.clients // []) as $clients
      | select(($clients | any(subscribable_client and ((.subId // "") != desired_subid))))
      | {
          id: $inbound.id,
          enable: ($inbound.enable // true),
          remark: ($inbound.remark // ""),
          listen: ($inbound.listen // ""),
          port: ($inbound.port // 0),
          shareAddr: ($inbound.shareAddr // ""),
          shareAddrStrategy: ($inbound.shareAddrStrategy // "listen"),
          protocol: ($inbound.protocol // ""),
          expiryTime: ($inbound.expiryTime // 0),
          total: ($inbound.total // 0),
          trafficReset: ($inbound.trafficReset // "never"),
          settings: ($settings | .clients = (($settings.clients // []) | map(if subscribable_client then .subId = desired_subid else . end))),
          streamSettings: ($inbound.streamSettings | obj),
          sniffing: ($inbound.sniffing | obj)
        }
    ' runtime/inbounds-for-default-subid-sync.json 2>/dev/null || true
  )"

  [ -n "$updates" ] || return 0
  while IFS= read -r payload; do
    [ -n "$payload" ] || continue
    id="$(printf '%s' "$payload" | jq -r '.id // empty')"
    [ -n "$id" ] || continue
    file="runtime/inbound-all-nodes-subid-${id}.json"
    printf '%s\n' "$payload" > "$file"
    echo "Syncing all client subId to ALL_NODES_SUB_ID for inbound ${id}"
    api_post_json "/panel/api/inbounds/update/${id}" "$file" | jq . || true
  done <<< "$updates"
}

write_panel_links() {
  local links_file="runtime/panel-all-links.txt"
  local resp emails email encoded client_resp
  : > "$links_file"

  if [ -n "${ALL_NODES_SUB_ID:-}" ]; then
    resp="$(api_get "/panel/api/inbounds/list" 2>/dev/null || true)"
    emails="$(printf '%s' "$resp" | jq -r --arg subId "$ALL_NODES_SUB_ID" '
      def obj:
        if type == "string" then (fromjson? // {}) else (. // {}) end;
      .obj[]? as $inbound
      | select($inbound.enable != false)
      | $inbound
      | (.settings | obj | .clients // [])[]?
      | select(.enable != false)
      | select((.subId // "") == $subId or
          ($inbound.protocol == "hysteria" and
           (($inbound.remark // "") | startswith("auto-hysteria2-")) and
           ((.email // "") | startswith("me-hysteria2-backup-")) and
           ((.comment // "") | contains("generated by 3xui-selfhost-kit"))))
      | .email // empty
    ' 2>/dev/null | awk 'NF && !seen[$0]++')"
    while IFS= read -r email; do
      [ -n "$email" ] || continue
      encoded="$(jq -rn --arg v "$email" '$v|@uri')"
      client_resp="$(api_get "/panel/api/clients/links/${encoded}" 2>/dev/null || true)"
      printf '%s' "$client_resp" | jq -r '.obj[]?' >> "$links_file" 2>/dev/null || true
    done <<< "$emails"
    if [ -s "$links_file" ]; then
      return 0
    fi
  fi

  resp="$(api_get "/panel/api/inbounds/allLinks" 2>/dev/null || true)"
  if printf '%s' "$resp" | jq -e '.success == true and (.obj | length > 0)' >/dev/null 2>&1; then
    printf '%s' "$resp" | jq -r '.obj[]?' > "$links_file"
    return 0
  fi

  emails="$(api_get "/panel/api/inbounds/list" \
    | jq -r '.obj[]?.settings.clients[]?.email // empty' \
    | awk 'NF && !seen[$0]++')"
  while IFS= read -r email; do
    [ -n "$email" ] || continue
    encoded="$(jq -rn --arg v "$email" '$v|@uri')"
    client_resp="$(api_get "/panel/api/clients/links/${encoded}" 2>/dev/null || true)"
    printf '%s' "$client_resp" | jq -r '.obj[]?' >> "$links_file" 2>/dev/null || true
  done <<< "$emails"
}

run_hysteria2_only() {
  local remark existed=0 restart_resp changed=0
  [ "${ENABLE_HYSTERIA:-0}" = "1" ] || { echo "Set ENABLE_HYSTERIA=1 before adding Hysteria2." >&2; return 1; }
  [ -n "${TLS_CERT_FILE:-}" ] && [ -n "${TLS_KEY_FILE:-}" ] || {
    echo "Hysteria2 requires TLS_CERT_FILE and TLS_KEY_FILE." >&2
    return 1
  }
  [ -n "${SERVER_ADDR:-}" ] || { echo "SERVER_ADDR is required for Hysteria2 links." >&2; return 1; }
  [[ "${HYSTERIA_PORT:-8443}" =~ ^[0-9]+$ ]] \
    && [ "${HYSTERIA_PORT:-8443}" -ge 1 ] && [ "${HYSTERIA_PORT:-8443}" -le 65535 ] || {
    echo "HYSTERIA_PORT must be between 1 and 65535." >&2
    return 1
  }

  # This path is deliberately additive: never delete/recreate any existing inbound.
  RECREATE_MANAGED_INBOUNDS=0
  wait_api
  docker exec "$XUI_CONTAINER" test -s "$TLS_CERT_FILE" >/dev/null 2>&1 || {
    echo "TLS certificate is not readable inside ${XUI_CONTAINER}: ${TLS_CERT_FILE}" >&2
    return 1
  }
  docker exec "$XUI_CONTAINER" test -s "$TLS_KEY_FILE" >/dev/null 2>&1 || {
    echo "TLS private key is not readable inside ${XUI_CONTAINER}: ${TLS_KEY_FILE}" >&2
    return 1
  }

  remark="auto-hysteria2-${HYSTERIA_PORT:-8443}"
  inbound_exists "$remark" && existed=1
  ensure_hysteria_obfs_password "$remark"
  if [ "$existed" = "0" ]; then
    local conflict
    conflict="$(api_get "/panel/api/inbounds/list" 2>/dev/null | jq -r --arg port "${HYSTERIA_PORT:-8443}" '
      def stream:
        if (.streamSettings | type) == "string" then (.streamSettings | fromjson? // {}) else (.streamSettings // {}) end;
      .obj[]?
      | select((.port | tostring) == $port and .enable == true)
      | select(.protocol == "hysteria" or .protocol == "shadowsocks" or ((stream.network // "") | test("udp|kcp|quic"; "i")))
      | (.remark // .protocol // "existing UDP inbound")
    ' | head -n 1)"
    if [ -n "$conflict" ]; then
      echo "UDP port ${HYSTERIA_PORT:-8443} is already assigned to inbound: ${conflict}; choose another HYSTERIA_PORT." >&2
      return 1
    fi
    if command -v ss >/dev/null 2>&1 && ss -H -lun "sport = :${HYSTERIA_PORT:-8443}" 2>/dev/null | grep -q .; then
      echo "UDP port ${HYSTERIA_PORT:-8443} is already in use by another process; choose another HYSTERIA_PORT." >&2
      return 1
    fi
  fi
  : > runtime/client-links.txt
  if [ "$existed" = "0" ]; then
    write_hysteria2_optional >/dev/null 2>&1
    inbound_exists "$remark" || {
      echo "Hysteria2 inbound was not created; existing inbounds were not changed." >&2
      return 1
    }
    changed=1
  elif [ "${HYSTERIA_OBFS_TYPE:-none}" = "salamander" ]; then
    backup_xui_database
    update_existing_hysteria_obfs "$remark"
    changed=1
  fi

  sync_hysteria2_backup_clients
  if [ "${HY2_BACKUP_CLIENTS_CHANGED:-0}" = "1" ]; then
    changed=1
  fi

  write_panel_links
  if grep -q '^hysteria2://' runtime/panel-all-links.txt 2>/dev/null; then
    {
      echo "Panel-rendered all-nodes links"
      awk '/^(vless|vmess|trojan|ss|hysteria2):\/\// { print }' runtime/panel-all-links.txt
      echo
    } > runtime/client-links.txt
  fi

  if [ "$changed" = "1" ]; then
    restart_resp="$(api_post_form "/panel/api/server/restartXrayService")"
    printf '%s' "$restart_resp" | jq -e '.success == true' >/dev/null || {
      echo "Hysteria2 inbound was added, but Xray service restart did not confirm success." >&2
      return 1
    }
  fi
  chmod 600 runtime/client-links.txt runtime/panel-all-links.txt 2>/dev/null || true
  echo "Hysteria2 inbound ready; existing inbounds were not recreated."
  echo "HY2 obfuscation: ${HYSTERIA_OBFS_TYPE:-none}. Existing non-HY2 inbounds were not modified."
  echo "Client links saved to runtime/client-links.txt"
  echo "Panel-rendered links saved to runtime/panel-all-links.txt"
}

cleanup_https_reality_443() {
  [ "${HTTPS_SITE_ENABLE:-0}" = "1" ] || return 0
  [ "${REALITY_PORT:-443}" != "443" ] || return 0
  local ids id response changed=0
  wait_api
  ids="$(api_get "/panel/api/inbounds/list" | jq -r '.obj[]? | select(.remark == "auto-vless-reality-443" and .protocol == "vless") | .id')"
  if [ -z "$ids" ]; then
    echo "No legacy HTTPS-conflicting REALITY inbound on TCP 443."
    return 0
  fi
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    response="$(api_post_form "/panel/api/inbounds/del/$id")"
    printf '%s' "$response" | jq -e '.success == true' >/dev/null || {
      echo "Could not remove legacy managed REALITY inbound on TCP 443; HTTPS listener conflict remains." >&2
      return 1
    }
    changed=1
  done <<< "$ids"
  if [ "$changed" = "1" ]; then
    response="$(api_post_form "/panel/api/server/restartXrayService")"
    printf '%s' "$response" | jq -e '.success == true' >/dev/null || {
      echo "Legacy inbound removed, but Xray restart was not confirmed." >&2
      return 1
    }
    echo "Removed legacy managed REALITY inbound from TCP 443; HTTPS now owns the web TLS listener."
  fi
}

if [ "${1:-}" = "--cleanup-https-reality-443" ]; then
  cleanup_https_reality_443
  exit $?
fi

if [ "${1:-}" = "--hysteria2-only" ]; then
  run_hysteria2_only
  exit $?
fi

sync_managed_firewall() {
  local response specs
  local -a ports=()
  response="$(api_get "/panel/api/inbounds/list")"
  jq -e '.success == true and (.obj | type == "array")' <<< "$response" >/dev/null
  specs="$(jq -r '.obj[] | select(.enable == true) | select((.listen // "") as $l | $l == "" or $l == "0.0.0.0" or $l == "::") | select((.port | type) == "number" and .port >= 1 and .port <= 65535) | if .protocol == "vless" and (.remark | test("^auto-vless-reality-[0-9]+$")) then "\(.port)/tcp" elif .protocol == "trojan" and (.remark | test("^auto-trojan-ws-tls-[0-9]+$")) then "\(.port)/tcp" elif .protocol == "hysteria" and (.remark | test("^auto-hysteria2-[0-9]+$")) then "\(.port)/udp" elif .protocol == "shadowsocks" and (.remark | test("^auto-shadowsocks-2022-[0-9]+$")) then "\(.port)/both" else empty end' <<< "$response" | sort -u)"
  while IFS= read -r spec; do [ -z "$spec" ] || ports+=("$spec"); done <<< "$specs"
  if [ "${#ports[@]}" -gt 0 ]; then "$ROOT_DIR/scripts/open-ports.sh" "${ports[@]}"; fi
}

if [ "${1:-}" = "--firewall-only" ]; then
  wait_api
  sync_managed_firewall
  exit $?
fi

if [ "${1:-}" = "--backups-only" ]; then
  RECREATE_MANAGED_INBOUNDS=0
  ENABLE_BACKUP_NODES=1
  BACKUPS_ONLY=1
  wait_api
  normalize_reality_dest_sites
  validate_reality_dest_sites
  domain_port_mode_active || { echo "Backup provisioning requires domain port mode." >&2; exit 1; }
  write_vless_reality_per_domain
  if [ "${ENABLE_TROJAN:-0}" = "1" ]; then write_trojan_per_domain; fi
  sync_hysteria2_backup_clients
  sync_managed_firewall
  write_panel_links
  restart_core_if_changed
  exit 0
fi

: > runtime/client-links.txt
: > runtime/reality-dest-sites.txt
wait_api
normalize_reality_dest_sites
validate_reality_dest_sites
sync_managed_reality_targets
write_vless_reality
sync_reality_client_compatibility
write_hysteria2_optional
write_trojan_optional
write_shadowsocks_optional
write_adspower_proxy_optional
write_dokodemo_optional
apply_chain_optional
sync_all_subscription_id
sync_hysteria2_backup_clients

write_panel_links
chmod 600 runtime/panel-all-links.txt 2>/dev/null || true
if [ ! -s runtime/client-links.txt ] && [ -s runtime/panel-all-links.txt ]; then
  {
    echo "Panel-rendered all-nodes links"
    awk '/^(vless|vmess|trojan|ss|hysteria2):\/\// { print }' runtime/panel-all-links.txt
    echo
  } > runtime/client-links.txt
fi

sync_managed_firewall
restart_core_if_changed
chmod 600 runtime/client-links.txt runtime/reality-dest-sites.txt
echo "Client links saved to runtime/client-links.txt"
echo "Per-node REALITY dest sites saved to runtime/reality-dest-sites.txt"
echo "Panel-rendered links saved to runtime/panel-all-links.txt"

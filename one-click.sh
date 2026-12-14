#!/usr/bin/env bash
set -Eeuo pipefail

REPO_RAW_BASE="${REPO_RAW_BASE:-https://raw.githubusercontent.com/kuhbsgeop/kljsadasdajdl/main}"
INSTALL_DIR="${INSTALL_DIR:-/opt/3xui-selfhost-kit}"

log() { printf '[3xui-one-click] %s\n' "$*"; }
die() { printf '[3xui-one-click] ERROR: %s\n' "$*" >&2; exit 1; }

need_root() {
  if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    die "Please run as root, for example: curl -fsSL ${REPO_RAW_BASE}/one-click.sh | sudo bash"
  fi
}

validate_domains() {
  local domain label
  local -a domains labels
  [ -n "${DOMAIN_NAMES:-}" ] || return 0
  IFS=',' read -r -a domains <<< "${DOMAIN_NAMES}"
  for domain in "${domains[@]}"; do
    [[ ${#domain} -le 253 && "$domain" == *.* && "$domain" =~ ^[A-Za-z0-9.-]+$ ]] \
      || die "Invalid domain: $domain"
    [[ "$domain" != *..* && "$domain" != .* && "$domain" != *. ]] \
      || die "Invalid domain: $domain"
    [[ ! "$domain" =~ ^[0-9.]+$ ]] || die "Invalid domain: $domain"
    IFS='.' read -r -a labels <<< "$domain"
    for label in "${labels[@]}"; do
      [[ ${#label} -le 63 && "$label" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$ ]] \
        || die "Invalid domain label in: $domain"
    done
  done
}

configure_defaults() {
  export CONFIG_WIZARD="${CONFIG_WIZARD:-0}"
  export MENU_AFTER_INSTALL="${MENU_AFTER_INSTALL:-1}"
  export ENABLE_SYSTEMD_AUTOSTART="${ENABLE_SYSTEMD_AUTOSTART:-1}"
  export ENABLE_PRESETS="${ENABLE_PRESETS:-1}"
  export ENABLE_BACKUP_NODES="${ENABLE_BACKUP_NODES:-1}"
  export ENABLE_HYSTERIA_BACKUP_NODES="${ENABLE_HYSTERIA_BACKUP_NODES:-1}"
  export ENABLE_AUTO_MAINTENANCE="${ENABLE_AUTO_MAINTENANCE:-1}"
  export ENABLE_SHADOWSOCKS="${ENABLE_SHADOWSOCKS:-0}"
  export ENABLE_ADSPOWER_PROXY="${ENABLE_ADSPOWER_PROXY:-0}"
  export ENABLE_SUBCONVERTER="${ENABLE_SUBCONVERTER:-1}"
  export ENABLE_SUB_CONFIG_EDITOR="${ENABLE_SUB_CONFIG_EDITOR:-1}"
  export ENABLE_RUSTDESK="${ENABLE_RUSTDESK:-1}"
  export SUBSCRIPTION_EXPAND_ALIASES="${SUBSCRIPTION_EXPAND_ALIASES:-1}"
  export PUBLIC_LINK_REFRESH_INTERVAL="${PUBLIC_LINK_REFRESH_INTERVAL:-60}"
  export XUI_BUILTIN_SUB_ENABLE="${XUI_BUILTIN_SUB_ENABLE:-1}"
  export XUI_BUILTIN_ALL_NODES="${XUI_BUILTIN_ALL_NODES:-1}"
  export ENABLE_PROTOCOL_GUARD="${ENABLE_PROTOCOL_GUARD:-1}"
  export PROTOCOL_GUARD_ACTION="${PROTOCOL_GUARD_ACTION:-disable}"
  export DOMAIN_NODE_MODE="${DOMAIN_NODE_MODE:-1}"
  export DOMAIN_PORT_MODE="${DOMAIN_PORT_MODE:-1}"
  export DOMAIN_PORT_STEP="${DOMAIN_PORT_STEP:-1}"
  export RECREATE_ON_DOMAIN_UPDATE="${RECREATE_ON_DOMAIN_UPDATE:-0}"
  export XUI_IMAGE="${XUI_IMAGE:-ghcr.io/mhsanaei/3x-ui:latest}"

  if [ -n "${DOMAIN_NAMES:-}" ]; then
    export ENABLE_ACME="${ENABLE_ACME:-1}"
    export ACME_SERVER="${ACME_SERVER:-letsencrypt}"
    export ACME_FALLBACK_SERVER="${ACME_FALLBACK_SERVER:-zerossl}"
    export REQUIRE_DOMAIN_ORIGIN="${REQUIRE_DOMAIN_ORIGIN:-1}"
    export STRICT_DOMAIN_CERT="${STRICT_DOMAIN_CERT:-1}"
    export PANEL_LISTEN_IP="${PANEL_LISTEN_IP:-127.0.0.1}"
    export USE_DOMAIN_FOR_LINKS="${USE_DOMAIN_FOR_LINKS:-1}"
    export HTTPS_SITE_ENABLE="${HTTPS_SITE_ENABLE:-1}"
    export HTTPS_HTTP_MODE="${HTTPS_HTTP_MODE:-redirect}"
    export AUTO_ENABLE_TROJAN="${AUTO_ENABLE_TROJAN:-0}"
    export ENABLE_TROJAN="${ENABLE_TROJAN:-1}"
    export ENABLE_HYSTERIA="${ENABLE_HYSTERIA:-1}"
    export HYSTERIA_OBFS_TYPE="${HYSTERIA_OBFS_TYPE:-salamander}"
    export REQUIRE_SECURE_TRANSPORT="${REQUIRE_SECURE_TRANSPORT:-1}"
    export RECREATE_MANAGED_INBOUNDS="${RECREATE_MANAGED_INBOUNDS:-0}"
  fi

  # IP is the no-argument fresh-install default; do not overwrite an existing .env.
  if [ -z "${DOMAIN_NAMES:-}" ] && { [ "${PUBLIC_HTTP_PANEL:-0}" = "1" ] || [ ! -f "${INSTALL_DIR:-/opt/3xui-selfhost-kit}/.env" ]; }; then
    export PANEL_LISTEN_IP="${PANEL_LISTEN_IP:-0.0.0.0}"
    export ENABLE_ACME="${ENABLE_ACME:-0}"
    export STRICT_DOMAIN_CERT="${STRICT_DOMAIN_CERT:-0}"
    export USE_DOMAIN_FOR_LINKS="${USE_DOMAIN_FOR_LINKS:-0}"
    export TLS_SERVER_NAME="${TLS_SERVER_NAME:-}"
    export TLS_CERT_FILE="${TLS_CERT_FILE:-}"
    export TLS_KEY_FILE="${TLS_KEY_FILE:-}"
    export HTTPS_SITE_ENABLE="${HTTPS_SITE_ENABLE:-0}"
    export HTTPS_HTTP_MODE="${HTTPS_HTTP_MODE:-allow}"
    export AUTO_ENABLE_TROJAN="${AUTO_ENABLE_TROJAN:-0}"
    export ENABLE_TROJAN="${ENABLE_TROJAN:-0}"
  fi
}

# When the entrypoint is piped from curl, never execute a similarly named
# script found in the caller's working directory with root privileges.
local_project_dir() {
  local source_path="${BASH_SOURCE[0]:-}"
  if [ -n "$source_path" ] && [ "${source_path##*/}" = "one-click.sh" ] && [ -f "$source_path" ]; then
    (cd "$(dirname "$source_path")" && pwd)
  fi
}

run_install() {
  local script_dir local_install tmp
  script_dir="$(local_project_dir)"
  local_install="${script_dir}/install.sh"
  if [ -n "$script_dir" ] && [ -f "$local_install" ]; then
    log "Running local install.sh with one-click defaults."
    exec bash "$local_install"
  fi

  log "Downloading install.sh from ${REPO_RAW_BASE}."
  tmp="$(mktemp)"
  if ! curl -fsSL "${REPO_RAW_BASE}/install.sh" -o "$tmp"; then
    rm -f "$tmp"
    die "Could not download install.sh."
  fi
  exec bash "$tmp"
}

run_update() {
  local script_dir local_update tmp
  script_dir="$(local_project_dir)"
  local_update="${script_dir}/scripts/safe-update.sh"
  if [ -n "$script_dir" ] && [ -f "$local_update" ]; then
    log "Running local safe-update.sh."
    exec bash "$local_update"
  fi

  log "Downloading safe-update.sh from ${REPO_RAW_BASE}."
  tmp="$(mktemp)"
  if ! curl -fsSL "${REPO_RAW_BASE}/n6j0p/safe-update.sh" -o "$tmp"; then
    rm -f "$tmp"
    die "Could not download safe-update.sh."
  fi
  exec bash "$tmp"
}

refresh_security_check_script() {
  local target="$1" script_dir="$2" tmp
  mkdir -p "$target/scripts"
  tmp="$(mktemp)"
  if [ -n "$script_dir" ] && [ -f "$script_dir/n6j0p/security-check.sh" ]; then
    cp "$script_dir/n6j0p/security-check.sh" "$tmp"
  elif ! curl -fsSL "$REPO_RAW_BASE/n6j0p/security-check.sh" -o "$tmp"; then
    rm -f "$tmp"
    die "Could not download n6j0p/security-check.sh."
  fi
  chmod 700 "$tmp"
  mv "$tmp" "$target/scripts/security-check.sh"
}

run_security() {
  local script_dir installed_dir target installer status
  script_dir="$(local_project_dir)"
  installed_dir="$INSTALL_DIR"

  for target in "$script_dir" "$installed_dir"; do
    [ -n "$target" ] && [ -f "$target/.env" ] || continue
    refresh_security_check_script "$target" "$script_dir"
    installer="$(mktemp)"
    if [ -n "$script_dir" ] && [ -f "$script_dir/install.sh" ]; then
      cp "$script_dir/install.sh" "$installer"
    elif ! curl -fsSL "$REPO_RAW_BASE/install.sh" -o "$installer"; then
      rm -f "$installer"
      die "Could not download install.sh for the security-only workflow."
    fi
    chmod 700 "$installer"
    log "Applying the safe security baseline to $target; existing nodes and public tunnel ports will be preserved."
    if INSTALL_DIR="$target" REPO_RAW_BASE="$REPO_RAW_BASE" bash "$installer" --security-only; then
      status=0
    else
      status=$?
    fi
    rm -f "$installer"
    return "$status"
  done

  die "No existing 3x-ui installation with a .env file was found. Run install first."
}

run_security_check_only() {
  local script_dir installed_dir target
  script_dir="$(local_project_dir)"
  installed_dir="$INSTALL_DIR"

  for target in "$script_dir" "$installed_dir"; do
    [ -n "$target" ] && [ -f "$target/.env" ] || continue
    refresh_security_check_script "$target" "$script_dir"
    log "Running the read-only security audit in $target."
    if (cd "$target" && ./scripts/security-check.sh); then
      return 0
    else
      return $?
    fi
  done

  die "No existing 3x-ui installation with a .env file was found. Run install first."
}

run_amazon_global() {
  local script_dir installed_dir target component tmp
  script_dir="$(local_project_dir)"
  installed_dir="${INSTALL_DIR:-/opt/3xui-selfhost-kit}"

  for target in "$script_dir" "$installed_dir"; do
    if [ -n "$target" ] && [ -f "${target}/.env" ]; then
      mkdir -p "${target}/scripts"
      log "Refreshing the Amazon residential-IP global command in ${target}."
      for component in amazon-global.sh amazon-global.py; do
        tmp="$(mktemp)"
        if ! curl -fsSL "${REPO_RAW_BASE}/n6j0p/${component}" -o "$tmp"; then
          rm -f "$tmp"
          die "Could not download scripts/${component}."
        fi
        chmod +x "$tmp"
        mv "$tmp" "${target}/scripts/${component}"
      done
      log "Creating or refreshing the Amazon residential-IP global subscription."
      cd "$target"
      exec bash ./scripts/amazon-global.sh install
    fi
  done

  log "No existing installation found; installing the dedicated Amazon global node."
  export ENABLE_AMAZON_GLOBAL=1
  export ENABLE_RUSTDESK=0
  export ENABLE_ADSPOWER_PROXY=0
  export ENABLE_SHADOWSOCKS=0
  export MENU_AFTER_INSTALL=0
  run_install
}

set_env_file_var() {
  local env_file="$1"
  local key="$2"
  local value="$3"
  local tmp
  [ -f "$env_file" ] || die "Missing environment file: $env_file"
  tmp="$(mktemp "${env_file}.tmp.XXXXXX")"
  awk -v k="$key" -v v="$value" '
    BEGIN { done = 0 }
    $0 ~ "^" k "=" {
      if (!done) print k "=" v
      done = 1
      next
    }
    { print }
    END { if (!done) print k "=" v }
  ' "$env_file" > "$tmp"
  chmod 600 "$tmp"
  mv "$tmp" "$env_file"
}

read_env_file_var() {
  awk -F= -v k="$1" '$1 == k { sub(/^[^=]*=/, ""); print; exit }' "$2"
}

verify_local_panel() {
  local target="$1" panel_port panel_path panel_url
  panel_port="$(read_env_file_var PANEL_PORT "$target/.env")"
  panel_path="$(read_env_file_var WEB_BASE_PATH "$target/.env")"
  [[ "$panel_port" =~ ^[0-9]+$ ]] && [ "$panel_port" -ge 1 ] && [ "$panel_port" -le 65535 ] \
    || die "Invalid saved management port; changes to existing settings were not attempted."
  [[ -n "$panel_path" && "$panel_path" != *'?'* && "$panel_path" != *'#'* ]] \
    || die "Invalid saved management path; changes to existing settings were not attempted."
  panel_url="http://127.0.0.1:${panel_port}/${panel_path#/}/"
  curl --noproxy '*' -fsS --max-time 6 -o /dev/null "$panel_url" \
    || die "Existing management interface is unavailable at ${panel_url}. Repair its service before adding a backup."
}

run_hysteria2() {
  local script_dir installed_dir target component tmp port domain_log
  script_dir="$(local_project_dir)"
  installed_dir="${INSTALL_DIR:-/opt/3xui-selfhost-kit}"

  for target in "$script_dir" "$installed_dir"; do
    [ -n "$target" ] && [ -f "${target}/.env" ] || continue
    mkdir -p "${target}/scripts"
    log "Enabling Hysteria2 in the existing installation at ${target}."

    for component in apply-presets.sh open-ports.sh subscription.sh domain-cert.sh menu.sh xui-builtin-subscription.sh subconfig-api.py; do
      tmp="$(mktemp)"
      if [ -n "$script_dir" ] && [ -f "${script_dir}/n6j0p/${component}" ]; then
        cp "${script_dir}/n6j0p/${component}" "$tmp"
      elif ! curl -fsSL "${REPO_RAW_BASE}/n6j0p/${component}" -o "$tmp"; then
        rm -f "$tmp"
        die "Could not download scripts/${component}."
      fi
      case "$component" in
        subconfig-api.py) chmod 644 "$tmp" ;;
        *) chmod 700 "$tmp" ;;
      esac
      mv "$tmp" "${target}/scripts/${component}"
    done

    # The HY2-only path must never change the existing web management bind,
    # port, URL path or HTTPS reverse proxy. Check it before and after.
    verify_local_panel "$target"
    set_env_file_var "${target}/.env" ENABLE_HYSTERIA "1"
    set_env_file_var "${target}/.env" HYSTERIA_OBFS_TYPE "${HYSTERIA_OBFS_TYPE:-salamander}"
    port="$(read_env_file_var HYSTERIA_PORT "${target}/.env")"
    port="${port:-8443}"
    [[ "$port" =~ ^[0-9]+$ ]] && [ "$port" -ge 1 ] && [ "$port" -le 65535 ] \
      || die "HYSTERIA_PORT must be between 1 and 65535."
    set_env_file_var "${target}/.env" HYSTERIA_PORT "$port"

    if [ -n "${DOMAIN_NAMES:-}" ]; then
      log "Issuing/updating the domain certificate without reapplying existing proxy inbounds."
      (cd "$target" && ./scripts/open-ports.sh 80/tcp) >/dev/null 2>&1 || die "Could not ensure HTTP port 80 for ACME validation."
      if [ "$(read_env_file_var HTTPS_SITE_ENABLE "${target}/.env")" = "1" ]; then
        (cd "$target" && ./scripts/open-ports.sh 443/tcp) >/dev/null 2>&1 || die "Could not ensure HTTPS port 443."
      fi
      mkdir -p "${target}/runtime"
      chmod 700 "${target}/runtime"
      domain_log="${target}/runtime/hy2-domain-cert.log"
      touch "$domain_log"
      chmod 600 "$domain_log"
      if ! (
        cd "$target"
        REQUESTED_DOMAIN_NAMES="$DOMAIN_NAMES" \
        APPLY_AFTER_DOMAIN=0 \
        AUTO_ENABLE_TROJAN=0 \
        RECREATE_ON_DOMAIN_UPDATE=0 \
        RECREATE_MANAGED_INBOUNDS=0 \
        SKIP_FIREWALL_UPDATE=1 \
        STRICT_DOMAIN_CERT=1 \
        REQUIRE_DOMAIN_ORIGIN=1 \
        ./scripts/domain-cert.sh --auto
      ) > "$domain_log" 2>&1; then
        chmod 600 "$domain_log"
        die "Domain certificate setup failed. Review the private log at ${domain_log}; existing proxy inbounds were not reapplied."
      fi
      chmod 600 "$domain_log"
    fi

    cd "$target"
    set -a
    # shellcheck disable=SC1091
    . ./.env
    set +a

    if [ -z "${TLS_CERT_FILE:-}" ] && [ -s data/cert/domains/fullchain.pem ]; then
      TLS_CERT_FILE="/root/cert/domains/fullchain.pem"
      set_env_file_var .env TLS_CERT_FILE "$TLS_CERT_FILE"
    fi
    if [ -z "${TLS_KEY_FILE:-}" ] && [ -s data/cert/domains/privkey.pem ]; then
      TLS_KEY_FILE="/root/cert/domains/privkey.pem"
      set_env_file_var .env TLS_KEY_FILE "$TLS_KEY_FILE"
    fi
    if [ "${HTTPS_SITE_ENABLE:-0}" = "1" ] && [ "${REALITY_PORT:-443}" != "443" ]; then
      if ! ./scripts/apply-presets.sh --cleanup-https-reality-443; then
        die "Could not remove the legacy TCP 443 inbound that conflicts with the HTTPS certificate listener."
      fi
    fi
    [ -n "${TLS_CERT_FILE:-}" ] && [ -n "${TLS_KEY_FILE:-}" ] \
      || die "Hysteria2 requires a trusted TLS certificate. Run: one-click.sh hy2 your-domain.example"
    [ -n "${SERVER_ADDR:-}" ] || die "SERVER_ADDR is missing; configure a domain or server address first."

    if [ -z "${TLS_SERVER_NAME:-}" ]; then
      if [ -n "${DOMAIN_NAMES:-}" ]; then
        TLS_SERVER_NAME="${DOMAIN_NAMES%%,*}"
      else
        TLS_SERVER_NAME="$SERVER_ADDR"
      fi
      set_env_file_var .env TLS_SERVER_NAME "$TLS_SERVER_NAME"
    fi
    XUI_CONTAINER="${XUI_CONTAINER:-3xui}"
    docker inspect -f '{{.State.Running}}' "$XUI_CONTAINER" 2>/dev/null | grep -qx true \
      || die "3x-ui container is not running; existing nodes were left unchanged."
    docker exec "$XUI_CONTAINER" test -s "$TLS_CERT_FILE" >/dev/null 2>&1 \
      || die "TLS certificate is not mounted/readable inside 3x-ui: $TLS_CERT_FILE"
    docker exec "$XUI_CONTAINER" test -s "$TLS_KEY_FILE" >/dev/null 2>&1 \
      || die "TLS private key is not mounted/readable inside 3x-ui: $TLS_KEY_FILE"

    if ! RECREATE_MANAGED_INBOUNDS=0 ./scripts/apply-presets.sh --hysteria2-only; then
      die "Hysteria2 inbound creation failed; existing inbounds were not recreated."
    fi
    ./scripts/open-ports.sh "${HYSTERIA_PORT:-$port}/udp"
    if ! ./scripts/subscription.sh --refresh-only >/dev/null 2>&1; then
      log "HY2 inbound is active, but subscription refresh did not finish; run scripts/subscription.sh later."
    fi
    verify_local_panel "$target"
    log "Hysteria2 is ready. Existing inbounds were not recreated; UDP ${HYSTERIA_PORT:-$port} was opened."
    return 0
  done

  if [ -z "${DOMAIN_NAMES:-}" ] && { [ -z "${TLS_CERT_FILE:-}" ] || [ -z "${TLS_KEY_FILE:-}" ]; }; then
    die "A trusted TLS certificate is required. Use: one-click.sh hy2 your-domain.example"
  fi
  export ENABLE_HYSTERIA=1
  export AUTO_ENABLE_TROJAN="${AUTO_ENABLE_TROJAN:-0}"
  export ENABLE_TROJAN="${ENABLE_TROJAN:-0}"
  log "No existing installation found; starting a fresh install with Hysteria2 enabled."
  run_install
}

main() {
  local domain=""
  need_root
  case "${1:-install}" in
    install)
      [ "$#" -le 2 ] || die "Only one optional domain argument is supported."
      domain="${2:-}"
      ;;
    update|safe-update)
      configure_defaults
      run_update
      return
      ;;
    security|security-fix)
      [ "$#" -eq 1 ] || die "Usage: one-click.sh security"
      run_security
      return
      ;;
    security-check|check)
      [ "$#" -eq 1 ] || die "Usage: one-click.sh security-check"
      run_security_check_only
      return
      ;;
    hy2|hysteria2)
      [ "$#" -le 2 ] || die "Usage: one-click.sh hy2 [domain]"
      domain="${2:-}"
      if [ -n "$domain" ]; then
        [ -z "${DOMAIN_NAMES:-}" ] || die "Specify the domain only once."
        export DOMAIN_NAMES="$domain"
      fi
      validate_domains
      export ENABLE_HYSTERIA=1
      export AUTO_ENABLE_TROJAN="${AUTO_ENABLE_TROJAN:-0}"
      export ENABLE_TROJAN="${ENABLE_TROJAN:-0}"
      configure_defaults
      run_hysteria2
      return
      ;;
    amazon-global|amazon|amazon-node)
      configure_defaults
      run_amazon_global
      return
      ;;
    *)
      [ "$#" -eq 1 ] || die "Usage: one-click.sh [install|update|security|security-check|hy2 [domain]|amazon-global] [domain]"
      domain="$1"
      ;;
  esac

  if [ -n "$domain" ]; then
    [ -z "${DOMAIN_NAMES:-}" ] || die "Specify the domain only once."
    export DOMAIN_NAMES="$domain"
  fi
  validate_domains
  configure_defaults
  run_install
}

main "$@"

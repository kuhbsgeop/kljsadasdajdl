#!/usr/bin/env python3
"""Safely maintain the managed China/GFW rule data in a user's Clash 3.5.yaml.

The user's existing custom rules are preserved. Managed CN rules are inserted
after explicit user rules but before MATCH; the GFW provider is appended just
before MATCH so app-specific groups keep their priority.
"""
from __future__ import annotations

import argparse
import datetime as dt
import fcntl
import ipaddress
import os
import re
import shutil
import stat
import tempfile
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
UPSTREAMS = {
    "kit-cn.mrs": "https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/meta/geo/geosite/cn.mrs",
    "kit-gfw.mrs": "https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/meta/geo/geosite/gfw.mrs",
    "geoip.dat": "https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/geoip.dat",
    "geosite.dat": "https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/geosite.dat",
}
TOP_KEY = re.compile(r"^[A-Za-z0-9_-]+:\s*(?:#.*)?$")
RULE_GFW = "RULE-SET,kit-gfw,🚀 节点选择"


def log(message: str) -> None:
    print(f"[clash-rules] {message}")


def load_env(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    if not path.is_file():
        return values
    for raw in path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in ("'", '"'):
            value = value[1:-1]
        values[key.strip()] = value
    return values


def first_value(value: str) -> str:
    return value.split(",", 1)[0].strip()


def public_base_url(env: dict[str, str]) -> str | None:
    explicit = env.get("RULE_PROVIDER_BASE_URL", "").strip().rstrip("/")
    if explicit:
        return explicit
    host = first_value(
        env.get("DOMAIN_NAMES")
        or env.get("SERVER_ALIASES")
        or env.get("SERVER_ADDR", "")
    )
    if not host:
        return None
    host = host.strip().strip("[]")
    try:
        ipaddress.ip_address(host)
        return None
    except ValueError:
        pass
    if not re.fullmatch(r"(?i)[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?", host):
        return None
    https_enabled = env.get("HTTPS_SITE_ENABLE", "0") == "1"
    scheme = "https" if https_enabled else "http"
    port = env.get("SITE_HTTP_PORT", "80").strip()
    suffix = f":{port}" if not https_enabled and port and port != "80" else ""
    return f"{scheme}://{host}{suffix}/sub/rules"


def find_top_block(lines: list[str], name: str) -> tuple[int | None, int | None]:
    start = next((i for i, line in enumerate(lines) if line.strip() == f"{name}:" and not line.startswith(" ")), None)
    if start is None:
        return None, None
    end = len(lines)
    for i in range(start + 1, len(lines)):
        if TOP_KEY.match(lines[i]):
            end = i
            break
    return start, end


def upsert_top_scalar(lines: list[str], key: str, value: str) -> list[str]:
    pattern = re.compile(rf"^{re.escape(key)}:\s*.*$")
    for i, line in enumerate(lines):
        if not line.startswith(" ") and pattern.match(line):
            lines[i] = f"{key}: {value}"
            return lines
    anchor = next((i for i, line in enumerate(lines) if line.startswith("log-level:")), None)
    if anchor is None:
        anchor = next((i for i, line in enumerate(lines) if TOP_KEY.match(line)), -1)
    lines.insert(anchor + 1, f"{key}: {value}")
    return lines


def dns_settings(env: dict[str, str]) -> tuple[str, str]:
    allow_lan = "true" if env.get("CLASH_ALLOW_LAN", "0").strip().lower() in {"1", "true", "yes", "on"} else "false"
    dns_listen = env.get("CLASH_DNS_LISTEN", "127.0.0.1:1053").strip() or "127.0.0.1:1053"
    if ":" not in dns_listen:
        raise ValueError("CLASH_DNS_LISTEN must be an IP address and port, for example 127.0.0.1:1053")
    host, raw_port = dns_listen.rsplit(":", 1)
    host = host.strip("[]")
    try:
        port = int(raw_port)
        address = ipaddress.ip_address(host)
    except ValueError as exc:
        raise ValueError("CLASH_DNS_LISTEN must contain a valid IP address and port") from exc
    if not 1 <= port <= 65535:
        raise ValueError("CLASH_DNS_LISTEN port must be between 1 and 65535")
    if allow_lan == "false" and not address.is_loopback:
        raise ValueError("non-loopback CLASH_DNS_LISTEN requires CLASH_ALLOW_LAN=1")
    return allow_lan, dns_listen


def upsert_top_block(lines: list[str], name: str, entries: dict[str, str], before: str = "dns") -> list[str]:
    start, end = find_top_block(lines, name)
    if start is None:
        before_start, _ = find_top_block(lines, before)
        if before_start is None:
            before_start, _ = find_top_block(lines, "rules")
        if before_start is None:
            before_start = len(lines)
        block = [f"{name}:"] + [f"  {key}: {value}" for key, value in entries.items()]
        lines[before_start:before_start] = block + [""]
        return lines

    assert end is not None
    for key, value in entries.items():
        pattern = re.compile(rf"^  {re.escape(key)}:\s*.*$")
        match = next((i for i in range(start + 1, end) if pattern.match(lines[i])), None)
        if match is not None:
            lines[match] = f"  {key}: {value}"
        else:
            lines.insert(end, f"  {key}: {value}")
            end += 1
    return lines


def provider_block(name: str, filename: str, url: str) -> list[str]:
    return [
        f"  {name}:",
        "    type: http",
        "    behavior: domain",
        "    format: mrs",
        f"    path: ./rule-providers/{filename}",
        f'    url: "{url}"',
        "    interval: 86400",
        "    proxy: DIRECT",
    ]


def upsert_rule_providers(lines: list[str], base_url: str | None, rules_dir: Path) -> list[str]:
    start, end = find_top_block(lines, "rule-providers")
    if start is None:
        before, _ = find_top_block(lines, "rules")
        if before is None:
            raise ValueError("3.5.yaml has no top-level rules: block")
        lines[before:before] = ["rule-providers:"]
        start, end = find_top_block(lines, "rule-providers")
    assert start is not None and end is not None

    for name, filename in (("kit-cn", "kit-cn.mrs"), ("kit-gfw", "kit-gfw.mrs")):
        upstream = UPSTREAMS[filename]
        local_url = f"{base_url}/{filename}" if base_url and (rules_dir / filename).is_file() else upstream
        replacement = provider_block(name, filename, local_url)
        child_start = next(
            (i for i in range(start + 1, end) if re.match(rf"^  {re.escape(name)}:\s*$", lines[i])),
            None,
        )
        if child_start is None:
            lines[end:end] = replacement
            end += len(replacement)
            continue
        child_end = end
        for i in range(child_start + 1, end):
            if re.match(r"^  [A-Za-z0-9_-]+:\s*$", lines[i]):
                child_end = i
                break
        lines[child_start:child_end] = replacement
        end += len(replacement) - (child_end - child_start)
    return lines


def upsert_dns_policy(lines: list[str], dns_listen: str, allow_lan: str) -> list[str]:
    lines = upsert_top_scalar(lines, "allow-lan", allow_lan)
    start, end = find_top_block(lines, "dns")
    if start is None or end is None:
        return lines
    for key, value in (("listen", dns_listen), ("respect-rules", "true")):
        pattern = re.compile(rf"^  {re.escape(key)}:\s*.*$")
        match = next((i for i in range(start + 1, end) if pattern.match(lines[i])), None)
        if match is None:
            lines.insert(start + 1, f"  {key}: {value}")
            end += 1
        else:
            lines[match] = f"  {key}: {value}"
    start, end = find_top_block(lines, "dns")
    assert start is not None and end is not None
    policy_start = next((i for i in range(start + 1, end) if lines[i].strip() == "nameserver-policy:"), None)
    if policy_start is None:
        block = [
            "  nameserver-policy:",
            '    "geosite:cn":',
            "      - https://doh.pub/dns-query",
            "      - https://dns.alidns.com/dns-query",
            '    "geosite:private":',
            "      - 223.5.5.5",
            "      - 114.114.114.114",
        ]
        lines[end:end] = block
        return lines

    policy_end = end
    for i in range(policy_start + 1, end):
        if re.match(r"^  [A-Za-z0-9_-]+:\s*$", lines[i]):
            policy_end = i
            break
    policy_text = "\n".join(lines[policy_start + 1:policy_end])
    additions: list[str] = []
    if not re.search(r"""['"]?geosite:cn['"]?:\s*$""", policy_text, re.M):
        additions.extend([
            '    "geosite:cn":',
            "      - https://doh.pub/dns-query",
            "      - https://dns.alidns.com/dns-query",
        ])
    if not re.search(r"""['"]?geosite:private['"]?:\s*$""", policy_text, re.M):
        additions.extend([
            '    "geosite:private":',
            "      - 223.5.5.5",
            "      - 114.114.114.114",
        ])
    if additions:
        lines[policy_end:policy_end] = additions
    return lines


def patch_rules(lines: list[str], cn_target: str) -> list[str]:
    start, end = find_top_block(lines, "rules")
    if start is None or end is None:
        raise ValueError("3.5.yaml has no top-level rules: block")
    managed = {RULE_GFW}
    for target in ("🎯 全球直连", "REJECT"):
        managed.update(
            f"{kind},{value},{target}"
            for kind, value in (
                ("RULE-SET", "kit-cn"),
                ("GEOSITE", "cn"),
                ("DOMAIN-SUFFIX", "cn"),
                ("GEOIP", "CN"),
            )
        )
    body = lines[start + 1:end]
    filtered: list[str] = []
    seen: set[str] = set()
    for line in body:
        stripped = line.strip()
        if stripped == "# Mainland China domains and destination IPs bypass the proxy.":
            continue
        if stripped.startswith("- "):
            rule = stripped[2:].strip()
            if rule in managed:
                continue
            if rule in seen:
                continue
            seen.add(rule)
        filtered.append(line)
    match_index = next(
        (i for i, line in enumerate(filtered) if line.strip().startswith("- MATCH,")),
        len(filtered),
    )
    managed_rules = [
        f"  - RULE-SET,kit-cn,{cn_target}",
        f"  - GEOSITE,cn,{cn_target}",
        f"  - DOMAIN-SUFFIX,cn,{cn_target}",
        f"  - GEOIP,CN,{cn_target}",
        f"  - {RULE_GFW}",
    ]
    filtered[match_index:match_index] = managed_rules
    return lines[:start + 1] + filtered + lines[end:]


def patch_config_text(
    text: str,
    base_url: str | None,
    rules_dir: Path,
    env: dict[str, str] | None = None,
) -> str:
    env = env or {}
    cn_mode = (env.get("CN_TRAFFIC_MODE") or "direct").strip().lower()
    if cn_mode not in {"direct", "reject"}:
        raise ValueError("CN_TRAFFIC_MODE must be 'direct' or 'reject'")
    cn_target = "🎯 全球直连" if cn_mode == "direct" else "REJECT"
    allow_lan, dns_listen = dns_settings(env)
    lines = text.splitlines()
    lines = upsert_top_scalar(lines, "ipv6", "false")
    lines = upsert_top_scalar(lines, "geodata-mode", "true")
    lines = upsert_top_scalar(lines, "geo-auto-update", "true")
    lines = upsert_top_scalar(lines, "geo-update-interval", "24")

    geoip_url = f"{base_url}/geoip.dat" if base_url and (rules_dir / "geoip.dat").is_file() else UPSTREAMS["geoip.dat"]
    geosite_url = f"{base_url}/geosite.dat" if base_url and (rules_dir / "geosite.dat").is_file() else UPSTREAMS["geosite.dat"]
    lines = upsert_top_block(lines, "geox-url", {"geoip": f'"{geoip_url}"', "geosite": f'"{geosite_url}"'})
    lines = upsert_dns_policy(lines, dns_listen, allow_lan)
    lines = upsert_rule_providers(lines, base_url, rules_dir)
    lines = patch_rules(lines, cn_target)
    return "\n".join(lines).rstrip() + "\n"


def backup_file(path: Path) -> Path:
    backup_dir = ROOT / "data" / "backups"
    backup_dir.mkdir(parents=True, exist_ok=True)
    stamp = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%d-%H%M%S-%f")
    destination = backup_dir / f"{path.name}.before-clash-rules-{stamp}.bak"
    shutil.copy2(path, destination)
    os.chmod(destination, 0o600)
    return destination


def atomic_write(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    mode = stat.S_IMODE(path.stat().st_mode) if path.exists() else 0o644
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as handle:
            handle.write(content)
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(tmp_name, mode)
        os.replace(tmp_name, path)
    finally:
        try:
            os.unlink(tmp_name)
        except FileNotFoundError:
            pass


def refresh_data(rules_dir: Path) -> dict[str, bool]:
    rules_dir.mkdir(parents=True, exist_ok=True)
    # These files are intentionally public static rule data served by Caddy.
    # auto-maintenance runs with umask 077, so explicitly restore directory
    # traversal and read permissions instead of leaving a 0700 cache folder.
    os.chmod(rules_dir, 0o755)
    status: dict[str, bool] = {}
    for filename, url in UPSTREAMS.items():
        destination = rules_dir / filename
        fd, tmp_name = tempfile.mkstemp(prefix=f".{filename}.", dir=str(rules_dir))
        os.close(fd)
        try:
            request = urllib.request.Request(url, headers={"User-Agent": "3xui-selfhost-kit-rule-updater/1.0"})
            with urllib.request.urlopen(request, timeout=45) as response, open(tmp_name, "wb") as output:
                shutil.copyfileobj(response, output)
            size = os.path.getsize(tmp_name)
            minimum = 1024 if filename.endswith(".dat") else 128
            with open(tmp_name, "rb") as downloaded:
                head = downloaded.read(32).lstrip().lower()
            if size < minimum or head.startswith(b"<!doctype html") or head.startswith(b"<html"):
                raise ValueError(f"downloaded {filename} is not a valid rule data file")
            changed = not destination.exists() or destination.stat().st_size != size
            if not changed:
                with open(tmp_name, "rb") as new_file, open(destination, "rb") as old_file:
                    while True:
                        new_chunk = new_file.read(1024 * 1024)
                        old_chunk = old_file.read(1024 * 1024)
                        if new_chunk != old_chunk:
                            changed = True
                            break
                        if not new_chunk:
                            break
            if changed:
                if destination.exists():
                    backup_file(destination)
                os.chmod(tmp_name, 0o644)
                os.replace(tmp_name, destination)
                log(f"updated {filename} ({size} bytes)")
            else:
                log(f"{filename} is current")
                os.chmod(destination, 0o644)
            status[filename] = True
        except (OSError, urllib.error.URLError, ValueError) as exc:
            log(f"could not refresh {filename}: {exc}; keeping the last known-good file")
            minimum = 1024 if filename.endswith(".dat") else 128
            valid_cached = destination.is_file() and destination.stat().st_size >= minimum
            if valid_cached:
                with destination.open("rb") as cached:
                    head = cached.read(32).lstrip().lower()
                valid_cached = not (head.startswith(b"<!doctype html") or head.startswith(b"<html"))
            if valid_cached:
                os.chmod(destination, 0o644)
            status[filename] = valid_cached
        finally:
            try:
                os.unlink(tmp_name)
            except FileNotFoundError:
                pass
    return status


def check_config(text: str, rules_dir: Path, env: dict[str, str] | None = None) -> list[str]:
    env = env or {}
    cn_mode = (env.get("CN_TRAFFIC_MODE") or "direct").strip().lower()
    if cn_mode not in {"direct", "reject"}:
        return ["CN_TRAFFIC_MODE must be 'direct' or 'reject'"]
    cn_target = "🎯 全球直连" if cn_mode == "direct" else "REJECT"
    try:
        allow_lan, dns_listen = dns_settings(env)
    except ValueError as exc:
        return [str(exc)]
    errors: list[str] = []
    for required in (
        "ipv6: false",
        f"allow-lan: {allow_lan}",
        "geodata-mode: true",
        "geo-auto-update: true",
        "geo-update-interval: 24",
        f"  listen: {dns_listen}",
        "  respect-rules: true",
        "rule-providers:",
        "rules:",
        f"RULE-SET,kit-cn,{cn_target}",
        f"GEOSITE,cn,{cn_target}",
        f"DOMAIN-SUFFIX,cn,{cn_target}",
        f"GEOIP,CN,{cn_target}",
        "RULE-SET,kit-gfw,🚀 节点选择",
    ):
        if required not in text:
            errors.append(f"missing required configuration: {required}")
    for filename in ("kit-cn.mrs", "kit-gfw.mrs", "geoip.dat", "geosite.dat"):
        path = rules_dir / filename
        if not path.is_file() or path.stat().st_size == 0:
            errors.append(f"missing rule data file: {path}")
            continue
        minimum = 1024 if filename.endswith(".dat") else 128
        if path.stat().st_size < minimum:
            errors.append(f"rule data file is too small: {path}")
            continue
        with path.open("rb") as handle:
            head = handle.read(32).lstrip().lower()
        if head.startswith(b"<!doctype html") or head.startswith(b"<html"):
            errors.append(f"rule data file is an HTML error page: {path}")
    if "__REGION_" in text:
        errors.append("unresolved region placeholder remains in proxy-groups")
    rule_start, rule_end = find_top_block(text.splitlines(), "rules")
    rule_lines = []
    if rule_start is not None and rule_end is not None:
        rule_lines = [
            line.strip()[2:].strip()
            for line in text.splitlines()[rule_start + 1:rule_end]
            if line.strip().startswith("- ")
        ]
    if len(rule_lines) != len(set(rule_lines)):
        errors.append("duplicate YAML list entries remain in the config")
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--refresh", action="store_true", help="download current MRS/geodata and patch the config")
    mode.add_argument("--check", action="store_true", help="validate managed rules and local data files")
    parser.add_argument("--target", default=str(ROOT / "site/sub/config/3.5.yaml"))
    parser.add_argument("--rules-dir", default=str(ROOT / "site/sub/rules"))
    parser.add_argument("--base-url", default="")
    parser.add_argument("--no-backup", action="store_true")
    args = parser.parse_args()

    # Serialize config/data writes with subscription node-name synchronization.
    lock_handle = None
    if not args.check:
        lock_path = ROOT / "runtime" / "clash-rules.lock"
        lock_path.parent.mkdir(parents=True, exist_ok=True)
        lock_handle = lock_path.open("a+")
        fcntl.flock(lock_handle.fileno(), fcntl.LOCK_EX)

    target = Path(args.target)
    rules_dir = Path(args.rules_dir)
    env = load_env(ROOT / ".env")
    base_url = args.base_url.strip().rstrip("/") or public_base_url(env)

    if args.refresh:
        status = refresh_data(rules_dir)
        unavailable = [name for name, ok in status.items() if not ok]
        if unavailable:
            log("rule data unavailable; existing config was not modified: " + ", ".join(unavailable))
            return 1

    if not target.is_file():
        log(f"config file not found: {target}")
        return 1
    original = target.read_text(encoding="utf-8")
    if args.check:
        errors = check_config(original, rules_dir, env)
        if errors:
            for error in errors:
                log(error)
            return 1
        log(f"configuration and rule data verified: {target}")
        return 0

    try:
        updated = patch_config_text(original, base_url, rules_dir, env)
    except ValueError as exc:
        log(str(exc))
        return 1
    if updated != original:
        if not args.no_backup:
            backup = backup_file(target)
            log(f"configuration backup saved: {backup}")
        atomic_write(target, updated)
        log(f"updated routing and DNS rules: {target}")
    else:
        log(f"configuration already current: {target}")

    if args.refresh:
        errors = check_config(updated, rules_dir, env)
        if errors:
            for error in errors:
                log(error)
            return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

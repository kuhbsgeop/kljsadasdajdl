#!/usr/bin/env python3
"""Sync the 3.5.yaml template to the CURRENT subscription node names.

General node groups track current nodes. Fault transfer uses one entry per endpoint. Regional groups are
populated only with names that identify that region; when none match, they
fall back to the manual group rather than becoming DIRECT-only or invalid.

Idempotent -- safe to re-run after any node add/remove. Backs up the
original 3.5.yaml first (timestamped). Prints only names and counts,
never credentials.

Usage: python3 sync_rules_names.py [install-dir]
  install-dir defaults to the current directory.
"""
import datetime
import fcntl
import re
import shutil
import sys
import urllib.parse
from pathlib import Path

NODE_GROUPS = {'🚀 手动切换', '♻️ 自动选择', '🔯 故障转移', '🔮 负载均衡', '⚖️ 负载均衡-轮询'}
REGION_GROUP_PATTERNS = {
    '🇭🇰 香港节点': r'香港|Hong\s*Kong|HKG|(?<![A-Za-z])HK(?![A-Za-z])',
    '🇯🇵 日本节点': r'日本|Japan|Tokyo|东京|Osaka|大阪|(?<![A-Za-z])JP(?![A-Za-z])',
    '🇺🇲 美国节点': r'美国|United\s*States|USA|Los\s*Angeles|San\s*Jose|Seattle|New\s*York|Dallas|Chicago|(?<![A-Za-z])US(?![A-Za-z])',
    '🇨🇳 台湾节点': r'台湾|Taiwan|Taipei|台北|(?<![A-Za-z])TW(?![A-Za-z])',
    '🇸🇬 狮城节点': r'新加坡|Singapore|狮城|(?<![A-Za-z])SG(?![A-Za-z])',
    '🇰🇷 韩国节点': r'韩国|Korea|Seoul|首尔|(?<![A-Za-z])KR(?![A-Za-z])',
    '🎥 奈飞节点': r'奈飞|Netflix|流媒体|(?<![A-Za-z])NF(?![A-Za-z])',
}
FALLBACK_GROUP = '🔯 故障转移'
PLACEHOLDERS = {'测试3ip', '测试4域名', '测试5V6', '测试6域名', '测试10域名'}
REGION_PLACEHOLDERS = {f'__REGION_{key}__' for key in ('HK', 'JP', 'US', 'TW', 'SG', 'KR', 'NETFLIX')}
PROXY_TEMPLATE = ('  - {name: %s, server: example.com, port: 443, type: vmess, '
                  'uuid: 00000000-0000-0000-0000-000000000000, alterId: 0, '
                  'cipher: auto, tls: true}')
GROUP_NAME_RE = re.compile(r'^(\s{2}-\s+name:\s*)(.+?)\s*$')
ITEM_RE = re.compile(r'^(\s{4,}-\s+)(.+?)\s*$')
TOP_KEY_RE = re.compile(r'^[A-Za-z0-9_-][^:]*:\s*')


def load_subscription_token(install_dir):
    env_file = install_dir / '.env'
    if not env_file.is_file():
        raise SystemExit(f'.env not found in {install_dir}')
    for line in env_file.read_text(encoding='utf-8').splitlines():
        line = line.strip()
        if line.startswith('SUBSCRIPTION_TOKEN='):
            return line.split('=', 1)[1].strip().strip('"').strip("'")
    raise SystemExit('SUBSCRIPTION_TOKEN missing from .env')


def main():
    install_dir = Path(sys.argv[1]) if len(sys.argv) > 1 else Path.cwd()
    lock_path = install_dir / 'runtime' / 'clash-rules.lock'
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    lock_handle = lock_path.open('a+')
    fcntl.flock(lock_handle.fileno(), fcntl.LOCK_EX)
    sub_txt = (install_dir / 'site' / 'subscriptions'
               / (load_subscription_token(install_dir) + '.txt'))
    rules = install_dir / 'site' / 'sub' / 'config' / '3.5.yaml'
    if not sub_txt.is_file():
        raise SystemExit(f'subscription file not found: {sub_txt}')
    if not rules.is_file():
        raise SystemExit(f'rules file not found: {rules}')

    # 1. Current node names, in subscription-file order.
    names = []
    fallback_names = []
    endpoints = set()
    for line in sub_txt.read_text(encoding='utf-8').splitlines():
        line = line.strip()
        if '://' not in line or '#' not in line:
            continue
        remark = urllib.parse.unquote(line.split('#', 1)[1])
        if remark and remark not in names:
            names.append(remark)
            endpoint = None
            try:
                parsed = urllib.parse.urlsplit(line)
                if parsed.scheme in ('vless', 'trojan', 'hysteria2') and parsed.hostname and parsed.port:
                    transport = 'udp' if parsed.scheme == 'hysteria2' else 'tcp'
                    endpoint = parsed.hostname.rstrip('.'), parsed.port, transport
            except ValueError:
                pass
            if endpoint is None or endpoint not in endpoints:
                fallback_names.append(remark)
            if endpoint is not None:
                endpoints.add(endpoint)
    names = list(dict.fromkeys(names))
    if not names:
        raise SystemExit('no node names found in subscription file')
    name_set = set(names)
    region_members = {
        group: [name for name in names if re.search(pattern, name, re.IGNORECASE)]
        for group, pattern in REGION_GROUP_PATTERNS.items()
    }
    print(f'subscription nodes: {len(names)}')

    # 2. Read the rules file.
    original_text = rules.read_text(encoding='utf-8')
    lines = original_text.splitlines()

    # Names in the previous proxies block are known node references too. Drop
    # stale nodes from groups after a node is removed from the subscription.
    proxy_start = next(i for i, line in enumerate(lines) if re.match(r'^proxies:\s*$', line))
    proxy_end = len(lines)
    for i in range(proxy_start + 1, len(lines)):
        if TOP_KEY_RE.match(lines[i]):
            proxy_end = i
            break
    old_names = set()
    for line in lines[proxy_start + 1:proxy_end]:
        match = re.search(r'name:\s*([^,}]+)', line)
        if match:
            old_names.add(match.group(1).strip().strip('"').strip("'"))
    known_node_names = name_set | old_names

    # 3. Replace the proxies block (from 'proxies:' to the next top-level key).
    start = next(i for i, l in enumerate(lines)
                 if re.match(r'^proxies:\s*$', l))
    end = len(lines)
    for i in range(start + 1, len(lines)):
        if TOP_KEY_RE.match(lines[i]):
            end = i
            break
    old_proxy_count = end - start - 1
    lines = (lines[:start + 1]
             + [PROXY_TEMPLATE % n for n in names]
             + lines[end:])
    print(f'proxies block: {old_proxy_count} -> {len(names)}')

    # 4. Replace the node-name lists of the five node groups.
    out = []
    i = 0
    groups_fixed = 0
    in_groups = False
    while i < len(lines):
        line = lines[i]
        if re.match(r'^proxy-groups:\s*$', line):
            in_groups = True
            out.append(line)
            i += 1
            continue
        if in_groups and TOP_KEY_RE.match(line):
            in_groups = False
        if in_groups:
            m = GROUP_NAME_RE.match(line)
            if m:
                gname = m.group(2).strip().strip('"').strip("'")
                out.append(line)
                i += 1
                # Copy group fields until its proxies: list (or next group).
                while i < len(lines):
                    if GROUP_NAME_RE.match(lines[i]):
                        break
                    if TOP_KEY_RE.match(lines[i]):
                        break
                    pm = re.match(r'^(\s+)proxies:\s*$', lines[i])
                    if pm:
                        out.append(lines[i])
                        i += 1
                        items = []
                        while i < len(lines):
                            if GROUP_NAME_RE.match(lines[i]):
                                break
                            im = ITEM_RE.match(lines[i])
                            if not im:
                                break
                            items.append((im.group(1),
                                          im.group(2).strip().strip('"').strip("'")))
                            i += 1
                        if gname in NODE_GROUPS:
                            indent = items[0][0] if items else '      - '
                            if gname == FALLBACK_GROUP:
                                members, kept = fallback_names, []
                            else:
                                members = names
                                kept = [(ind, val) for ind, val in items
                                        if val not in known_node_names
                                        and val not in PLACEHOLDERS]
                            dropped = len(items) - len(kept)
                            for n in members:
                                out.append(f'{indent}{n}')
                            for ind, val in kept:
                                out.append(f'{ind}{val}')
                            groups_fixed += 1
                            print(f'group [{gname}]: {len(items)} items '
                                  f'({dropped} node names replaced, '
                                  f'{len(kept)} non-node kept) -> {len(members)} names')
                        elif gname in REGION_GROUP_PATTERNS:
                            indent = items[0][0] if items else '      - '
                            kept = [
                                (ind, val) for ind, val in items
                                if val not in known_node_names
                                and val not in PLACEHOLDERS
                                and val not in REGION_PLACEHOLDERS
                                and val not in {'DIRECT', '🚀 手动切换'}
                            ]
                            matched = region_members[gname]
                            members = matched or ['🚀 手动切换']
                            for n in members:
                                out.append(f'{indent}{n}')
                            for ind, val in kept:
                                out.append(f'{ind}{val}')
                            if not matched:
                                print(f'group [{gname}]: no region-tagged node; using manual group fallback')
                            else:
                                print(f'group [{gname}]: matched {len(matched)} region node(s)')
                            groups_fixed += 1
                        else:
                            for ind, val in items:
                                out.append(f'{ind}{val}')
                        break
                    out.append(lines[i])
                    i += 1
                continue
        out.append(line)
        i += 1
    expected_groups = len(NODE_GROUPS) + len(REGION_GROUP_PATTERNS)
    print(f'groups updated: {groups_fixed} (expected at least {len(NODE_GROUPS)}, target {expected_groups})')
    if groups_fixed < len(NODE_GROUPS):
        raise SystemExit('not all required node groups were found; aborting')

    # 5. Safety: every node appears once in proxies, in each general group,
    # and in each region group that matched it. No placeholder may remain.
    text = '\n'.join(out) + '\n'
    for n in names:
        expected = 1 + len(NODE_GROUPS) + sum(n in members for members in region_members.values())
        if n not in fallback_names:
            expected -= 1
        proxy_count = sum(1 for line in out if line.startswith(f'  - {{name: {n},'))
        group_count = sum(1 for line in out if line.strip() == f'- {n}')
        count = proxy_count + group_count
        if count != expected:
            raise SystemExit(
                f'name {n!r} appears {count} times (expected {expected}); aborting')
    for ph in PLACEHOLDERS | REGION_PLACEHOLDERS:
        if ph in text:
            raise SystemExit(f'placeholder {ph!r} still present; aborting')

    if text == original_text:
        print(f'node names and region groups are already current: {rules}')
        return

    # 6. Backup + write.
    stamp = datetime.datetime.now().strftime('%Y%m%d-%H%M%S-%f')
    backup = rules.with_name(rules.name + f'.bak-{stamp}')
    shutil.copy2(rules, backup)
    rules.write_text(text, encoding='utf-8')
    print(f'wrote {rules} (backup {backup})')


if __name__ == '__main__':
    main()

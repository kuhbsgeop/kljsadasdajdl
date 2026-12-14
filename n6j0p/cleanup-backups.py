#!/usr/bin/env python3
"""Retain verified managed backup generations; leave manual/unknown files untouched."""
import re
import sqlite3
import stat
import sys
import time
from pathlib import Path

KEEP = 7
GRACE = 3 * 86400
GROUPS = (
    (re.compile(r"auto-update-(\d{8}T\d{6})\.db"), ("auto-update-{}.env",)),
    (re.compile(r"x-ui-before-update-(\d{8}-\d{6})\.db"), ("env-before-update-{}.txt", "rules-before-update-{}.yaml")),
    (re.compile(r"x-ui-before-hy2-(\d{8}-\d{6})\.db"), ()),
)

def regular(path):
    try:
        return stat.S_ISREG(path.lstat().st_mode)
    except FileNotFoundError:
        return False

def valid_db(path):
    try:
        with sqlite3.connect(path.resolve().as_uri() + "?mode=ro&immutable=1", uri=True, timeout=2) as db:
            return db.execute("PRAGMA quick_check").fetchone() == ("ok",) and db.execute(
                "SELECT count(*) FROM sqlite_master WHERE type='table'"
            ).fetchone()[0] > 0
    except (OSError, sqlite3.Error):
        return False

def cleanup(root, now=None):
    now = time.time() if now is None else now
    if not root.is_dir() or root.is_symlink():
        raise ValueError("Invalid backup directory")
    removed = 0
    files = [p for p in root.iterdir() if regular(p)]
    for pattern, companions in GROUPS:
        candidates = sorted((p for p in files if pattern.fullmatch(p.name)), key=lambda p:p.name, reverse=True)
        good = 0
        for p in candidates:
            # Do not delete corrupted snapshots; keep them for supervised recovery.
            if not valid_db(p):
                continue
            stamp = pattern.fullmatch(p.name).group(1)
            related = [root / template.format(stamp) for template in companions]
            if companions and not regular(related[0]):
                continue
            good += 1
            if good <= KEEP or now-p.stat().st_mtime < GRACE:
                continue
            # Remove the old DB first, then its same-generation companion files.
            p.unlink()
            removed += 1
            for item in related:
                if regular(item):
                    item.unlink()
                    removed += 1
    # Managed rule backups retain seven per exact source filename, plus recent files.
    rules = {}
    for p in files:
        match = re.fullmatch(r"([A-Za-z0-9_.-]+)\.before-clash-rules-\d{8}-\d{6}-\d+\.bak", p.name)
        if match and p.stat().st_size:
            rules.setdefault(match.group(1), []).append(p)
    for entries in rules.values():
        for p in sorted(entries,key=lambda p:p.name,reverse=True)[KEEP:]:
            if now-p.stat().st_mtime >= GRACE:
                p.unlink()
                removed += 1
    return removed

if __name__ == "__main__":
    print(f"[host-cleanup] removed {cleanup(Path(sys.argv[1]))} expired managed backup files")

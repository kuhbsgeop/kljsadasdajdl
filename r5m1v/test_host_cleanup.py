import importlib.util
import os
import sqlite3
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("cleanup", ROOT/"n6j0p/cleanup-backups.py")
MOD = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MOD)

class CleanupTests(unittest.TestCase):
    def test_only_expired_verified_managed_generations_removed(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            old = time.time()-10*86400
            for i in range(1,10):
                stamp=f"202611{i:02d}T000000"
                db=root/f"auto-update-{stamp}.db"
                with sqlite3.connect(db) as c:
                    c.execute("create table data (x int)")
                env=root/f"auto-update-{stamp}.env"
                env.write_text("example")
                for p in (db,env):
                    os.utime(p,(old,old))
            bad=root/"auto-update-20261110T000000.db"
            bad.write_text("not sqlite")
            manual=root/"manual.db"
            manual.write_text("keep")
            rollback=root/"auto-update-failed-20261101T000000.db"
            rollback.write_text("keep")
            symlink=root/"auto-update-20261111T000000.db"
            symlink.symlink_to(manual)
            self.assertEqual(MOD.cleanup(root),4)
            self.assertEqual(len(list(root.glob("auto-update-202611*.env"))),7)
            self.assertTrue(bad.exists() and manual.exists() and rollback.exists() and symlink.is_symlink())
    def test_recent_and_rule_backups_retained(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)
            old=time.time()-10*86400
            for i in range(1,10):
                p=root/f"3.5.yaml.before-clash-rules-202611{i:02d}-000000-000001.bak"
                p.write_text("rules")
                if i!=1:
                    os.utime(p,(old,old))
            self.assertEqual(MOD.cleanup(root),1)
            self.assertEqual(len(list(root.iterdir())),8)
    def test_no_volume_or_all_image_prune(self):
        s=(ROOT/"n6j0p/host-cleanup.sh").read_text()
        self.assertIn("docker image prune --force --filter 'until=168h'",s)
        self.assertNotIn("docker system prune",s)
        self.assertNotIn("docker volume prune",s)
        self.assertNotIn("systemctl restart",s)
        self.assertIn("find runtime/tmp -xdev",s)
    def test_install_update_both_include_cleanup(self):
        for name in ("install.sh","n6j0p/safe-update.sh"):
            s=(ROOT/name).read_text()
            self.assertIn('"scripts/host-cleanup.sh"',s)
            self.assertIn('"scripts/cleanup-backups.py"',s)
            self.assertIn("./scripts/host-cleanup.sh --install",s)

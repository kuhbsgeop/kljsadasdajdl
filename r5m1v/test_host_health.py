import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "n6j0p/host-health.sh"

class HostHealthTests(unittest.TestCase):
    def test_capacity_scales_with_ram(self):
        for kib, expected in [(458*1024,32768),(1048576,65536),(2097152,131072),(4194304,262144),(16777216,262144)]:
            with self.subTest(kib=kib):
                self.assertEqual(subprocess.check_output(["bash", str(SCRIPT), "--capacity", str(kib)], text=True).strip(),str(expected))

    def test_install_and_update_include_protection(self):
        for name in ["install.sh","n6j0p/safe-update.sh"]:
            source = (ROOT / name).read_text()
            self.assertIn('"scripts/host-health.sh"',source)
            self.assertIn("./scripts/host-health.sh --install",source)

    def test_no_disruptive_flush_or_restart(self):
        source=SCRIPT.read_text()
        self.assertNotIn("conntrack -F",source)
        self.assertNotIn("systemctl restart",source)
        self.assertIn("OnUnitActiveSec=5min",source)
        self.assertIn("pct >= 80",source)

    def test_log_rotation_for_all_services(self):
        source=(ROOT / "compose.yaml").read_text()
        self.assertEqual(source.count("logging: *bounded-logging"),source.count("restart: unless-stopped"))
        self.assertIn('max-size: "10m"',source)
        self.assertIn('max-file: "3"',source)

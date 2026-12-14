import json
import os
import pathlib
import re
import shutil
import subprocess
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]

def function(source, name):
    return re.search(r"(?ms)^" + re.escape(name) + r"\(\) \{\n.*?^\}", source).group()

@unittest.skipUnless(shutil.which("jq") and shutil.which("bash"), "jq and bash required")
class BackupPortTests(unittest.TestCase):
    def run_shell(self, script):
        return subprocess.run(["bash", "-c", "set -eo pipefail\n" + script],
                              check=True, capture_output=True, text=True).stdout

    def test_domain_certificate_ports_cover_ten_primary_and_one_backup(self):
        source = (ROOT / "n6j0p/domain-cert.sh").read_text()
        script = "\n".join(function(source, n) for n in
                           ("truthy", "domain_node_values_for_ports", "domain_reality_ports", "domain_trojan_ports"))
        script += "\nSERVER_ALIASES=a.example,b.example,c.example,d.example,e.example,f.example,g.example\nREALITY_PORT=8443\nTROJAN_PORT=9443\nENABLE_BACKUP_NODES=1\nVLESS_NODE_COUNT=10\ndomain_reality_ports\ndomain_trojan_ports\n"
        self.assertEqual(list(map(int, self.run_shell(script).splitlines())),
                         list(range(8443, 8454)) + list(range(9443, 9451)))

    def test_firewall_only_opens_enabled_public_managed_protocols(self):
        source = (ROOT / "n6j0p/apply-presets.sh").read_text()
        rows = [{"enable": True, "listen": "", "protocol": "vless", "remark": "auto-vless-reality-8450", "port": 8450},
                {"enable": True, "listen": "::", "protocol": "hysteria", "remark": "auto-hysteria2-8443", "port": 8443},
                {"enable": False, "listen": "", "protocol": "vless", "remark": "auto-vless-reality-8451", "port": 8451},
                {"enable": True, "listen": "127.0.0.1", "protocol": "vless", "remark": "auto-vless-reality-8452", "port": 8452},
                {"enable": True, "listen": "", "protocol": "tunnel", "remark": "custom", "port": 9000}]
        response = json.dumps({"success": True, "obj": rows})
        script = function(source, "sync_managed_firewall").replace('"$ROOT_DIR/scripts/open-ports.sh"', "printf '%s\\n'")
        script += "\napi_get() { printf '%s' '" + response + "'; }\nsync_managed_firewall\n"
        self.assertEqual(self.run_shell(script).splitlines(), ["8443/udp", "8450/tcp"])

if __name__ == "__main__":
    unittest.main()

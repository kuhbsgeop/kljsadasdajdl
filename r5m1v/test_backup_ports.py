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
                           ("truthy", "domain_node_values_for_ports", "apply_domain_port_remap", "domain_reality_ports", "domain_trojan_ports"))
        script += "\nSERVER_ALIASES=a.example,b.example,c.example,d.example,e.example,f.example,g.example\nREALITY_PORT=8443\nTROJAN_PORT=9443\nDOMAIN_PORT_REMAP=445:8454,8447:8455\nENABLE_BACKUP_NODES=1\nVLESS_NODE_COUNT=10\ndomain_reality_ports\ndomain_trojan_ports\n"
        self.assertEqual(list(map(int, self.run_shell(script).splitlines())),
                         [8443, 8444, 8445, 8446, 8455, 8448, 8449, 8450, 8451, 8452, 8453] + list(range(9443, 9451)))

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

    def test_reality_target_validation_writes_separate_lines_and_keeps_enough_valid_targets(self):
        source = (ROOT / "n6j0p/apply-presets.sh").read_text()
        script = function(source, "validate_reality_dest_sites")
        script += r'''
getent() { [ "$2" != "bad.example" ]; }
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"
cat > "$tmp/bin/openssl" <<'OPENSSL_EOF'
#!/bin/sh
exit 0
OPENSSL_EOF
chmod +x "$tmp/bin/openssl"
PATH="$tmp/bin:$PATH"
cd "$tmp"
REALITY_DEST_SITES="good-one.example,bad.example,good-two.example"
REALITY_DEST_SITES_REQUIRED=2
validate_reality_dest_sites
wc -l < runtime/reality-dest-sites.validated.txt | tr -d ' '
cat runtime/reality-dest-sites.validated.txt
'''
        output = self.run_shell(script).splitlines()
        self.assertEqual(output[-3:], ["2", "good-one.example", "good-two.example"])

    def test_cloudflare_reality_target_is_replaced_with_a_non_cloudflare_candidate(self):
        source = (ROOT / "n6j0p/apply-presets.sh").read_text()
        script = "\n".join(function(source, name) for name in ("csv_contains_site", "normalize_reality_dest_sites"))
        script += r'''
domain_port_mode_active() { return 1; }
api_get() { printf '%s' '{"success":true,"obj":[]}'; }
jq() { if [ "${1:-}" = "-e" ]; then return 0; else printf '0'; fi; }
set_env_var() { :; }
REALITY_DEST_SITES="www.cloudflare.com,www.microsoft.com"
REALITY_TARGET="www.cloudflare.com:443"
REALITY_SERVER_NAMES="www.cloudflare.com"
ENABLE_BACKUP_NODES=0
normalize_reality_dest_sites
printf '%s\n' "$REALITY_DEST_SITES" "$REALITY_TARGET" "$REALITY_SERVER_NAMES"
'''
        output = self.run_shell(script).splitlines()
        self.assertEqual(output[-3:], [
            "www.intel.com,www.microsoft.com",
            "www.intel.com:443",
            "www.intel.com",
        ])

    def test_reality_migration_and_hysteria_backup_sync_are_wired_into_install_flow(self):
        source = (ROOT / "n6j0p/apply-presets.sh").read_text()
        main = source[source.rfind(": > runtime/client-links.txt"):]
        ordered = ["wait_api", "normalize_reality_dest_sites", "validate_reality_dest_sites",
                   "sync_managed_reality_targets", "write_vless_reality", "write_trojan_optional",
                   "sync_all_subscription_id", "sync_hysteria2_backup_clients", "write_panel_links"]
        positions = [main.index(item) for item in ordered]
        self.assertEqual(positions, sorted(positions))
        backup_mode = source.split('if [ "${1:-}" = "--backups-only" ]; then', 1)[1]
        backup_mode = backup_mode.split(": > runtime/client-links.txt", 1)[0]
        self.assertIn("normalize_reality_dest_sites", backup_mode)
        self.assertIn("validate_reality_dest_sites", backup_mode)
        self.assertIn("sync_hysteria2_backup_clients", backup_mode)
        self.assertIn("sync_hysteria2_backup_clients", function(source, "run_hysteria2_only"))

    def test_hysteria_backup_default_and_reality_destination_list_are_consistent(self):
        install = (ROOT / "install.sh").read_text()
        one_click = (ROOT / "one-click.sh").read_text()
        presets = (ROOT / "n6j0p/apply-presets.sh").read_text()
        domain_cert = (ROOT / "n6j0p/domain-cert.sh").read_text()
        self.assertIn('ensure_env_var ENABLE_HYSTERIA_BACKUP_NODES "1"', install)
        self.assertIn('ENABLE_HYSTERIA_BACKUP_NODES=${ENABLE_HYSTERIA_BACKUP_NODES:-1}', install)
        self.assertIn('export ENABLE_HYSTERIA_BACKUP_NODES="${ENABLE_HYSTERIA_BACKUP_NODES:-1}"', one_click)
        self.assertIn('ENABLE_HYSTERIA_BACKUP_NODES:-1', presets)
        self.assertIn('Enabling Salamander for the managed Hysteria2 backup inbound', presets)
        self.assertIn('ENABLE_HYSTERIA_BACKUP_NODES:-0', domain_cert)
        import re
        install_list = re.search(r'DEFAULT_REALITY_DEST_SITES="([^"]+)"', install).group(1)
        presets_list = re.search(r'DEFAULT_REALITY_DEST_SITES="([^"]+)"', presets).group(1)
        self.assertEqual(install_list, presets_list)
        self.assertEqual(len(install_list.split(",")), 10)
        self.assertNotIn("cloudflare", install_list.lower())

if __name__ == "__main__":
    unittest.main()

import os
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "one-click.sh"
SHELL_HARNESS = r"""
source "$SCRIPT"
need_root() { :; }
run_install() {
  printf 'install|domain=%s|bind=%s|https=%s|strict=%s|menu=%s|trojan=%s|auto_trojan=%s|port_remap=%s\n' \
    "${DOMAIN_NAMES:-}" "${PANEL_LISTEN_IP:-unset}" "${HTTPS_SITE_ENABLE:-unset}" \
    "${STRICT_DOMAIN_CERT:-unset}" "${MENU_AFTER_INSTALL:-unset}" "${ENABLE_TROJAN:-unset}" "${AUTO_ENABLE_TROJAN:-unset}" "${DOMAIN_PORT_REMAP:-unset}"
}
run_update() { echo "update"; }
run_amazon_global() { echo "amazon-global"; }
run_hysteria2() {
  printf 'hysteria2|domain=%s|enabled=%s|trojan=%s\n' \
    "${DOMAIN_NAMES:-}" "${ENABLE_HYSTERIA:-unset}" "${ENABLE_TROJAN:-unset}"
}
main "$@"
"""


class OneClickTests(unittest.TestCase):
    def run_one_click(self, *args, domain_env=None, existing=False, menu_after_install=None, trojan_env=None):
        with tempfile.TemporaryDirectory() as tmp:
            env = os.environ.copy()
            for key in (
                "DOMAIN_NAMES", "PANEL_LISTEN_IP", "HTTPS_SITE_ENABLE",
                "STRICT_DOMAIN_CERT", "MENU_AFTER_INSTALL", "PUBLIC_HTTP_PANEL",
                "ENABLE_HYSTERIA", "AUTO_ENABLE_TROJAN", "ENABLE_TROJAN",
                "RECREATE_ON_DOMAIN_UPDATE", "RECREATE_MANAGED_INBOUNDS",
            ):
                env.pop(key, None)
            script_copy = Path(tmp) / "one-click-test.sh"
            script_copy.write_text(SCRIPT.read_text(encoding="utf-8").rsplit('main "$@"', 1)[0], encoding="utf-8")
            env["SCRIPT"] = str(script_copy)
            env["INSTALL_DIR"] = tmp
            if menu_after_install is not None:
                env["MENU_AFTER_INSTALL"] = menu_after_install
            if domain_env is not None:
                env["DOMAIN_NAMES"] = domain_env
            if trojan_env is not None:
                env["ENABLE_TROJAN"] = trojan_env
                env["AUTO_ENABLE_TROJAN"] = trojan_env
            if existing:
                (Path(tmp) / ".env").write_text("PANEL_LISTEN_IP=127.0.0.1\n")
            return subprocess.run(
                ["bash", "-c", SHELL_HARNESS, "test-one-click", *args],
                text=True, capture_output=True, env=env, check=False
            )

    def test_no_domain_defaults_to_public_ip(self):
        result = self.run_one_click()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("install|domain=|bind=0.0.0.0|https=0|strict=0|menu=1", result.stdout)

    def test_domain_arg_enables_strict_https(self):
        result = self.run_one_click("example.com")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("domain=example.com|bind=127.0.0.1|https=1|strict=1|menu=1", result.stdout)

    def test_domain_env_is_supported(self):
        result = self.run_one_click(domain_env="example.com,www.example.com")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("domain=example.com,www.example.com|bind=127.0.0.1|https=1", result.stdout)

    def test_menu_can_be_disabled_explicitly(self):
        result = self.run_one_click(menu_after_install="0")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("menu=0", result.stdout)

    def test_domain_install_forces_trojan_ws_tls_off_and_sets_port_remap(self):
        result = self.run_one_click("example.com", trojan_env="1")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("trojan=0|auto_trojan=0|port_remap=445:8454,8447:8456", result.stdout)

    def test_installer_has_no_trojan_ws_tls_setup_prompt(self):
        installer = (ROOT / "install.sh").read_text(encoding="utf-8")
        self.assertNotIn("Enable Trojan WS TLS now?", installer)
        self.assertNotIn("Enable Trojan TLS automatically after certificate is issued?", installer)
        self.assertIn("ENABLE_TROJAN=0", installer)

    def test_invalid_domains_rejected(self):
        for domain in ("-example.com", "example..com", "example.com/evil", "127.0.0.1"):
            with self.subTest(domain=domain):
                result = self.run_one_click(domain)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Invalid domain", result.stderr)

    def test_existing_install_keeps_panel_bind(self):
        result = self.run_one_click(existing=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("bind=unset", result.stdout)

    def test_hysteria2_command_enables_only_hysteria_by_default(self):
        result = self.run_one_click("hy2")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("hysteria2|domain=|enabled=1|trojan=0", result.stdout)

    def test_hysteria2_command_accepts_domain(self):
        result = self.run_one_click("hy2", "hy.example.com")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("domain=hy.example.com|enabled=1|trojan=0", result.stdout)

    def test_hysteria2_alias_is_supported(self):
        result = self.run_one_click("hysteria2")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("enabled=1", result.stdout)

    def test_hysteria2_rejects_extra_arguments(self):
        result = self.run_one_click("hy2", "hy.example.com", "extra")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Usage: one-click.sh hy2 [domain]", result.stderr)

    def test_local_sources_only_from_real_entrypoint(self):
        with tempfile.TemporaryDirectory() as tmp:
            source = SCRIPT.read_text(encoding="utf-8").rsplit('main "$@"', 1)[0]
            for filename, expected in (("one-click.sh", tmp), ("piped-or-other.sh", "")):
                with self.subTest(filename=filename):
                    script = Path(tmp) / filename
                    script.write_text(source, encoding="utf-8")
                    env = dict(os.environ, SCRIPT=str(script))
                    result = subprocess.run(
                        ["bash", "-c", 'source "$SCRIPT"; local_project_dir'],
                        text=True, capture_output=True, env=env, check=False,
                    )
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(result.stdout.strip(), expected)

    def test_single_public_command_in_readme(self):
        readme = (ROOT / "README.md").read_text(encoding="utf-8")
        self.assertEqual(
            readme.strip(),
            "curl -fsSL https://raw.githubusercontent.com/kuhbsgeop/kljsadasdajdl/main/one-click.sh | sudo bash -s --",
        )
        self.assertNotIn("3xui", readme.lower())
        self.assertNotIn("节点", readme)

    def test_hysteria_addition_preserves_existing_panel(self):
        source = SCRIPT.read_text(encoding="utf-8")
        hy2 = source.split("run_hysteria2() {", 1)[1].split("\nmain() {", 1)[0]
        self.assertIn('verify_local_panel "$target"', hy2)
        self.assertEqual(hy2.count('verify_local_panel "$target"'), 2)
        self.assertIn('RECREATE_MANAGED_INBOUNDS=0 ./scripts/apply-presets.sh --hysteria2-only', hy2)
        self.assertNotIn('docker restart "$XUI_CONTAINER"', hy2)
        self.assertNotIn('docker compose up', hy2)

    def test_low_memory_swap_is_enabled_before_package_and_docker_setup(self):
        source = (ROOT / "install.sh").read_text(encoding="utf-8")
        main = source.split("main() {", 1)[1]
        self.assertLess(main.index("ensure_low_memory_swap"), main.index("ensure_base_tools"))
        swap = source.split("ensure_low_memory_swap() {", 1)[1].split("\ninstall_pkg() {", 1)[0]
        self.assertIn('mem_kb" -ge 1048576', swap)
        self.assertIn('swap_kb" -ge 524288', swap)
        self.assertIn('swap_mb=1024', source)
        self.assertIn('none swap sw 0 0', swap)
        self.assertIn('swapon "$swap_path"', swap)
        self.assertNotIn('swapon --show --noheadings 2>/dev/null | grep -q .', swap)
        self.assertIn('grep -Fxq "$swap_path"', swap)
        self.assertIn('leaving it untouched', swap)

    def test_existing_management_commands_remain(self):
        for action, expected in (("update", "update"), ("amazon-global", "amazon-global")):
            with self.subTest(action=action):
                result = self.run_one_click(action)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.strip(), expected)


if __name__ == "__main__":
    unittest.main()

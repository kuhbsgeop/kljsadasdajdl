import os
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "n6j0p" / "domain-cert.sh"


class DomainCertCaddyTests(unittest.TestCase):
    def render_caddyfile(self, https_enabled, http_mode, cert_present=True):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            script_dir = root / "n6j0p"
            script_dir.mkdir()
            script_copy = script_dir / "domain-cert.sh"
            source = SCRIPT.read_text(encoding="utf-8").split('\ncase "${1:-}" in', 1)[0]
            script_copy.write_text(source, encoding="utf-8")
            (root / ".env").write_text(
                "\n".join(
                    [
                        "SERVER_ADDR=example.com",
                        "DOMAIN_NAMES=example.com",
                        "PANEL_PORT=2053",
                        "WEB_BASE_PATH=panel",
                        "TLS_CERT_FILE=/root/cert/domains/fullchain.pem" if cert_present else "TLS_CERT_FILE=",
                        "TLS_KEY_FILE=/root/cert/domains/privkey.pem" if cert_present else "TLS_KEY_FILE=",
                        f"HTTPS_SITE_ENABLE={https_enabled}",
                        f"HTTPS_HTTP_MODE={http_mode}",
                        "ENABLE_RUSTDESK=0",
                        "XUI_BUILTIN_SUB_ENABLE=0",
                    ]
                )
                + "\n",
                encoding="utf-8",
            )
            env = os.environ.copy()
            env["SCRIPT"] = str(script_copy)
            # Keep this rendering test independent of a host Docker daemon; Caddy validation
            # requires real certificate files and is covered by deployment/integration checks.
            fake_bin = root / "bin"
            fake_bin.mkdir()
            docker_stub = fake_bin / "docker"
            docker_stub.write_text("#!/bin/sh\nexit 1\n", encoding="utf-8")
            docker_stub.chmod(0o755)
            env["PATH"] = f"{fake_bin}:{env.get('PATH', '')}"
            result = subprocess.run(
                ["bash", "-c", 'source "$SCRIPT"; write_caddyfile; cat caddy/Caddyfile'],
                cwd=root,
                text=True,
                capture_output=True,
                env=env,
                check=False,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            return result.stdout

    def test_domain_cert_preserves_explicit_cli_safety_overrides(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            script_dir = root / "n6j0p"
            script_dir.mkdir()
            script_copy = script_dir / "domain-cert.sh"
            source = SCRIPT.read_text(encoding="utf-8").split('\ncase "${1:-}" in', 1)[0]
            script_copy.write_text(source, encoding="utf-8")
            (root / ".env").write_text(
                "\n".join(
                    [
                        "APPLY_AFTER_DOMAIN=1",
                        "AUTO_ENABLE_TROJAN=1",
                        "ENABLE_TROJAN=1",
                        "RECREATE_ON_DOMAIN_UPDATE=1",
                        "RECREATE_MANAGED_INBOUNDS=1",
                        "STRICT_DOMAIN_CERT=0",
                        "REQUIRE_DOMAIN_ORIGIN=0",
                        "SKIP_FIREWALL_UPDATE=0",
                    ]
                )
                + "\n",
                encoding="utf-8",
            )
            env = os.environ.copy()
            env.update(
                {
                    "SCRIPT": str(script_copy),
                    "APPLY_AFTER_DOMAIN": "0",
                    "AUTO_ENABLE_TROJAN": "0",
                    "RECREATE_ON_DOMAIN_UPDATE": "0",
                    "RECREATE_MANAGED_INBOUNDS": "0",
                    "STRICT_DOMAIN_CERT": "1",
                    "REQUIRE_DOMAIN_ORIGIN": "1",
                    "SKIP_FIREWALL_UPDATE": "1",
                }
            )
            result = subprocess.run(
                [
                    "bash",
                    "-c",
                    'source "$SCRIPT"; printf "%s|%s|%s|%s|%s|%s|%s|%s" "$APPLY_AFTER_DOMAIN" "$AUTO_ENABLE_TROJAN" "$RECREATE_ON_DOMAIN_UPDATE" "$RECREATE_MANAGED_INBOUNDS" "$STRICT_DOMAIN_CERT" "$REQUIRE_DOMAIN_ORIGIN" "$SKIP_FIREWALL_UPDATE" "$ENABLE_TROJAN"',
                ],
                cwd=root,
                text=True,
                capture_output=True,
                env=env,
                check=False,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout, "0|0|0|0|1|1|1|0")

    def test_https_domain_setup_cleans_legacy_reality_443_without_rebuilding_all_nodes(self):
        source = SCRIPT.read_text(encoding="utf-8")
        migration = source.split('if [ "${HTTPS_SITE_ENABLE:-0}" = "1" ] && [ "${REALITY_PORT:-443}" = "443" ]; then', 1)[1].split(
            'set_env_var DOMAIN_PORT_MODE', 1
        )[0]
        self.assertIn("apply-presets.sh --cleanup-https-reality-443", migration)
        self.assertIn("docker inspect -f '{{.State.Running}}'", migration)
        self.assertNotIn("RECREATE_MANAGED_INBOUNDS=1", migration)
        self.assertIn("do not rebuild or rotate other clients", source)

    def test_http01_caddy_route_is_reloaded_before_acme_issue(self):
        source = SCRIPT.read_text(encoding="utf-8")
        preflight = source.split('write_mask_page "$primary"', 1)[1].split(
            'if [ "${ENABLE_ACME:-1}" = "1" ] && [ -n "$cert_domains" ]; then',
            1,
        )[0]
        self.assertIn("cert_covers_domains", preflight)
        self.assertIn("start_mask_site", preflight)

    def test_acme_reload_restarts_xray_core_not_the_container(self):
        source = SCRIPT.read_text(encoding="utf-8")
        reload_command = source.split("cert_reload_cmd() {", 1)[1].split("\n}", 1)[0]
        self.assertIn("restartXrayService", reload_command)
        self.assertIn("caddy reload", reload_command)
        self.assertNotIn("docker restart", reload_command)

    def test_acme_uses_supported_ec384_key_length(self):
        source = SCRIPT.read_text(encoding="utf-8")
        self.assertIn("--keylength ec-384", source)
        self.assertNotIn("--keylength ec-256", source)

    def test_domain_origin_rejects_stale_aaaa_even_when_ipv4_matches(self):
        source = SCRIPT.read_text(encoding="utf-8")
        check = source.split("domain_points_to_origin() {", 1)[1].split("\\n}", 1)[0]
        self.assertIn('resolve_domain_aaaa "$domain"', check)
        self.assertIn('stale/mismatched AAAA record', check)
        self.assertIn('Remove the stale AAAA', check)

    def test_acme_uses_wget_and_warns_about_external_ipv6_ingress(self):
        source = SCRIPT.read_text(encoding="utf-8")
        issue = source.split("issue_cert() {", 1)[1].split("\\n}", 1)[0]
        self.assertIn("export ACME_USE_WGET=1", issue)
        self.assertIn('"$acme" --use-wget --issue', issue)
        self.assertIn('"$acme" --use-wget --register-account', issue)
        self.assertIn("HTTP transport: wget", issue)
        self.assertIn("provider/cloud firewall must allow inbound IPv6 TCP", issue)

    def test_acme_forces_new_order_when_installed_cert_lacks_requested_san(self):
        source = SCRIPT.read_text(encoding="utf-8")
        issue = source.split("issue_cert() {", 1)[1].split("\\n}", 1)[0]
        self.assertIn('! cert_covers_domains "$domains"', issue)
        self.assertIn('issue_args+=(--force)', issue)
        self.assertIn('Installed certificate does not cover all requested domains', issue)

    def test_secure_panel_skips_restart_when_already_local(self):
        source = SCRIPT.read_text(encoding="utf-8")
        secure = source.split("secure_panel_for_https() {", 1)[1].split("\n}", 1)[0]
        self.assertIn('PANEL_LISTEN_IP:-127.0.0.1}" != "127.0.0.1"', secure)
        self.assertIn('if [ "$needs_restart" != "1" ]', secure)

    def test_domain_cert_hy2_path_does_not_rebuild_or_restart_existing_services(self):
        source = SCRIPT.read_text(encoding="utf-8")
        self.assertIn('XUI_BUILTIN_RESTART=0 ./scripts/xui-builtin-subscription.sh', source)
        self.assertIn('./scripts/subscription.sh --refresh-only', source)
        self.assertIn(
            'if [ "${APPLY_AFTER_DOMAIN:-1}" = "1" ] && [ "${ENABLE_PROTOCOL_GUARD:-1}" = "1" ]',
            source,
        )
        self.assertIn('if [ "${SKIP_FIREWALL_UPDATE:-0}" != "1" ]', source)

    def test_https_redirect_keeps_http01_challenge_reachable(self):
        caddyfile = self.render_caddyfile(1, "redirect")
        self.assertIn("handle /.well-known/acme-challenge/*", caddyfile)
        self.assertIn("root * /usr/share/caddy", caddyfile)
        self.assertIn("file_server", caddyfile)
        self.assertIn("@notAcme not path /.well-known/acme-challenge/*", caddyfile)
        self.assertIn("redir @notAcme https://{host}{uri} 308", caddyfile)
        self.assertLess(
            caddyfile.index("handle /.well-known/acme-challenge/*"),
            caddyfile.index("redir @notAcme https://{host}{uri} 308"),
        )

    def test_http_only_site_keeps_acme_challenge_before_fallback_routes(self):
        caddyfile = self.render_caddyfile(0, "redirect", cert_present=False)
        self.assertIn("@siteFiles not path /.well-known/acme-challenge/*", caddyfile)
        self.assertIn("@acme path /.well-known/acme-challenge/*", caddyfile)
        self.assertIn("handle @acme", caddyfile)
        self.assertLess(
            caddyfile.index("@acme path /.well-known/acme-challenge/*"),
            caddyfile.index("handle_path /subconverter/*"),
        )

    def test_domain_menu_defaults_to_preserving_existing_managed_inbounds(self):
        menu = (ROOT / "n6j0p" / "menu.sh").read_text(encoding="utf-8")
        self.assertIn('set_env_var RECREATE_ON_DOMAIN_UPDATE "0"', menu)
        self.assertIn('set_env_var RECREATE_MANAGED_INBOUNDS "0"', menu)
        self.assertNotIn('RECREATE_MANAGED_INBOUNDS=1 REQUIRE_SECURE_TRANSPORT', menu)

    def test_http_reject_keeps_http01_challenge_reachable(self):
        caddyfile = self.render_caddyfile(0, "reject")
        self.assertIn("handle /.well-known/acme-challenge/*", caddyfile)
        self.assertIn("@notAcme not path /.well-known/acme-challenge/*", caddyfile)
        self.assertIn('respond @notAcme "HTTPS is required." 403', caddyfile)
        self.assertLess(
            caddyfile.index("handle /.well-known/acme-challenge/*"),
            caddyfile.index('respond @notAcme "HTTPS is required." 403'),
        )


if __name__ == "__main__":
    unittest.main()

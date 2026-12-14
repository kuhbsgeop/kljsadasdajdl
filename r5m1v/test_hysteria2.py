import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


class Hysteria2OnlyTests(unittest.TestCase):
    def test_hysteria2_only_path_is_additive(self):
        source = (ROOT / "n6j0p" / "apply-presets.sh").read_text(encoding="utf-8")
        branch = source.split("run_hysteria2_only() {", 1)[1].split(
            '\n}\n\nif [ "${1:-}" = "--hysteria2-only" ]', 1
        )[0]
        self.assertIn("RECREATE_MANAGED_INBOUNDS=0", branch)
        self.assertIn("write_hysteria2_optional", branch)
        self.assertIn('inbound_exists "$remark"', branch)
        self.assertIn("UDP port", branch)
        self.assertIn("streamSettings", branch)
        self.assertIn("ss -H -lun", branch)
        self.assertIn("ensure_hysteria_obfs_password", branch)
        self.assertIn("backup_xui_database", branch)
        self.assertIn("update_existing_hysteria_obfs", branch)
        self.assertIn('if [ "$changed" = "1" ]; then', branch)
        self.assertNotIn("write_vless_reality", branch)
        self.assertNotIn("write_trojan_optional", branch)
        self.assertNotIn("write_shadowsocks_optional", branch)

    def test_hysteria2_salamander_is_configured_only_on_hy2_inbound(self):
        source = (ROOT / "n6j0p" / "apply-presets.sh").read_text(encoding="utf-8")
        branch = source.split("write_hysteria2_optional() {", 1)[1].split(
            "\n}\n\nwrite_trojan_per_domain", 1
        )[0]
        self.assertIn('type: "salamander"', branch)
        self.assertIn("obfs=salamander", branch)
        self.assertIn("obfs-password=", branch)
        self.assertIn("finalmask", branch)

    def test_hy2_backup_clients_use_dedicated_client_api_and_live_verification(self):
        source = (ROOT / "n6j0p" / "apply-presets.sh").read_text(encoding="utf-8")
        branch = source.split("sync_hysteria2_backup_clients() {", 1)[1].split(
            "\n}\n\nwrite_trojan_per_domain", 1
        )[0]
        self.assertIn('/panel/api/clients/add', branch)
        self.assertIn('/panel/api/clients/update/', branch)
        self.assertIn("inboundIds", branch)
        self.assertIn("backup_xui_database", branch)
        self.assertIn("duplicate_specs", branch)
        self.assertIn("invalid_auths", branch)
        self.assertIn("metadata_mismatch", branch)
        self.assertIn("disabled_count", branch)
        self.assertIn("payload_email", branch)
        self.assertIn("api_message", branch)
        self.assertIn("live read-back", branch)
        self.assertNotIn('api_post_json "/panel/api/inbounds/update/', branch)

    def test_subscription_refresh_only_skips_container_rebuild(self):
        source = (ROOT / "n6j0p" / "subscription.sh").read_text(encoding="utf-8")
        branch = source.split('if [ "${1:-}" = "--refresh-only" ]; then', 1)[1].split(
            "\nfi", 1
        )[0]
        self.assertIn("ensure_xui_api_env", branch)
        self.assertIn("refresh_links_from_api", branch)
        self.assertNotIn("docker compose", branch)
        self.assertNotIn("write_subscription_files", branch)
        self.assertNotIn("start_subscription_services", branch)

    def test_one_click_hy2_only_updates_hy2_components(self):
        source = (ROOT / "one-click.sh").read_text(encoding="utf-8")
        self.assertIn("hy2|hysteria2)", source)
        self.assertIn("./scripts/apply-presets.sh --hysteria2-only", source)
        self.assertIn("subconfig-api.py", source)
        self.assertIn("./scripts/subscription.sh --refresh-only", source)
        self.assertIn("domain-cert.sh menu.sh xui-builtin-subscription.sh subconfig-api.py", source)
        self.assertIn("xui-builtin-subscription.sh", source)
        self.assertIn('RECREATE_MANAGED_INBOUNDS=0', source)
        self.assertIn('ENABLE_HYSTERIA "1"', source)


if __name__ == "__main__":
    unittest.main()

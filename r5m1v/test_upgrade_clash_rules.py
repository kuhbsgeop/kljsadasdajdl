import importlib.util
import ipaddress
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "n6j0p" / "upgrade-clash-rules.py"
SPEC = importlib.util.spec_from_file_location("upgrade_clash_rules", SCRIPT)
rules = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(rules)


BASE_CONFIG = """port: 7890
allow-lan: true
mode: Rule
log-level: info
dns:
  enable: true
  listen: 0.0.0.0:1053
  ipv6: false
  nameserver:
    - 223.5.5.5
proxies: []
proxy-groups:
  - name: 🚀 节点选择
    type: select
    proxies:
      - DIRECT
rules:
  - DOMAIN,custom.example,🚀 节点选择
  - GEOIP,CN,🎯 全球直连
  - DOMAIN,custom.example,🚀 节点选择
  - MATCH,🐟 漏网之鱼
"""


class UpgradeClashRulesTests(unittest.TestCase):
    def test_default_cn_policy_is_direct_and_dns_is_local_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            text = rules.patch_config_text(BASE_CONFIG, None, Path(tmp))
        self.assertIn("allow-lan: false", text)
        self.assertIn("listen: 127.0.0.1:1053", text)
        self.assertIn("respect-rules: true", text)
        self.assertIn("RULE-SET,kit-cn,🎯 全球直连", text)
        self.assertIn("GEOIP,CN,🎯 全球直连", text)
        self.assertIn("RULE-SET,kit-gfw,🚀 节点选择", text)
        self.assertNotIn("__REGION_", text)

    def test_vps_ip_and_domains_are_direct_and_fake_ip_excluded(self):
        env = {
            "SERVER_ADDR": "45.77.222.81",
            "DOMAIN_NAMES": "node.example.com,panel.example.net",
            "TLS_SERVER_NAME": "panel.example.net",
        }
        with tempfile.TemporaryDirectory() as tmp:
            text = rules.patch_config_text(BASE_CONFIG, None, Path(tmp), env)
        ip_rule = "IP-CIDR,45.77.222.81/32,DIRECT,no-resolve"
        self.assertIn(ip_rule, text)
        self.assertIn("DOMAIN,node.example.com,DIRECT", text)
        self.assertIn("DOMAIN,panel.example.net,DIRECT", text)
        self.assertIn("fake-ip-filter:", text)
        self.assertIn("    - 'node.example.com'", text)
        self.assertLess(text.index(ip_rule), text.index("DOMAIN,custom.example,🚀 节点选择"))

    def test_detected_vps_ips_fill_blank_environment_values(self):
        env = {"PUBLIC_IPV4": "", "PUBLIC_IPV6": ""}
        rules.merge_discovered_public_ips(
            env,
            [
                ipaddress.ip_address("45.77.222.81"),
                ipaddress.ip_address("2001:19f0:1000:2d5a:5400:7ff:fe0f:2176"),
            ],
        )
        self.assertEqual(env["PUBLIC_IPV4"], "45.77.222.81")
        self.assertEqual(env["PUBLIC_IPV6"], "2001:19f0:1000:2d5a:5400:7ff:fe0f:2176")

    def test_vps_endpoint_rules_are_idempotent_and_replace_stale_ip(self):
        with tempfile.TemporaryDirectory() as tmp:
            first = rules.patch_config_text(
                BASE_CONFIG, None, Path(tmp),
                {"SERVER_ADDR": "45.77.222.81", "DOMAIN_NAMES": "node.example.com"},
            )
            refreshed = rules.patch_config_text(
                first, None, Path(tmp),
                {"SERVER_ADDR": "64.176.217.1", "DOMAIN_NAMES": "node.example.com"},
            )
            repeated = rules.patch_config_text(
                refreshed, None, Path(tmp),
                {"SERVER_ADDR": "64.176.217.1", "DOMAIN_NAMES": "node.example.com"},
            )
        self.assertNotIn("IP-CIDR,45.77.222.81/32,DIRECT,no-resolve", refreshed)
        self.assertIn("IP-CIDR,64.176.217.1/32,DIRECT,no-resolve", refreshed)
        self.assertEqual(refreshed, repeated)

    def test_vps_endpoint_bypass_is_first_and_validation_enforces_priority(self):
        env = {"SERVER_ADDR": "64.176.217.138"}
        with tempfile.TemporaryDirectory() as tmp:
            rules_dir = Path(tmp)
            for filename, minimum in (
                ("kit-cn.mrs", 128),
                ("kit-gfw.mrs", 128),
                ("geoip.dat", 1024),
                ("geosite.dat", 1024),
            ):
                (rules_dir / filename).write_bytes(b"x" * minimum)

            configured = rules.patch_config_text(BASE_CONFIG, None, rules_dir, env)
            endpoint_rule = "  - IP-CIDR,64.176.217.138/32,DIRECT,no-resolve"
            self.assertEqual(rules.check_config(configured, rules_dir, env), [])
            rules_index = configured.splitlines().index("rules:")
            first_rule = next(
                line.strip()[2:].strip()
                for line in configured.splitlines()[rules_index + 1:]
                if line.strip().startswith("- ")
            )
            self.assertEqual(first_rule, endpoint_rule.strip()[2:])

            lines = configured.splitlines()
            lines.remove(endpoint_rule)
            custom_index = next(
                index for index, line in enumerate(lines)
                if line.strip() == "- DOMAIN,custom.example,🚀 节点选择"
            )
            lines.insert(custom_index + 1, endpoint_rule)
            errors = rules.check_config("\n".join(lines) + "\n", rules_dir, env)

        self.assertTrue(
            any("endpoint bypass rules must be the first entries" in error for error in errors),
            errors,
        )

    def test_fake_ip_filter_preserves_user_entries(self):
        config = BASE_CONFIG.replace(
            "  nameserver:\n",
            "  fake-ip-filter:\n    - '*.lan'\n  nameserver:\n",
        )
        with tempfile.TemporaryDirectory() as tmp:
            text = rules.patch_config_text(
                config, None, Path(tmp),
                {"SERVER_ADDR": "panel.example.com"},
            )
        self.assertIn("    - '*.lan'", text)
        self.assertIn("    - 'panel.example.com'", text)

    def test_real_35_template_gets_dynamic_endpoint_rules_idempotently(self):
        template = (ROOT / "k4q8c" / "sub" / "config" / "3.5.yaml").read_text(encoding="utf-8")
        env = {
            "SERVER_ADDR": "45.77.222.81",
            "DOMAIN_NAMES": "fsdfsfsdfxcvxvg.heubhkldhuu.shop",
            "TLS_SERVER_NAME": "fsdfsfsdfxcvxvg.heubhkldhuu.shop",
        }
        with tempfile.TemporaryDirectory() as tmp:
            first = rules.patch_config_text(template, None, Path(tmp), env)
            second = rules.patch_config_text(first, None, Path(tmp), env)
        self.assertIn("IP-CIDR,45.77.222.81/32,DIRECT,no-resolve", first)
        self.assertIn("DOMAIN,fsdfsfsdfxcvxvg.heubhkldhuu.shop,DIRECT", first)
        self.assertIn("    - 'fsdfsfsdfxcvxvg.heubhkldhuu.shop'", first)
        self.assertEqual(first, second)

    def test_user_rules_keep_priority_and_exact_duplicates_are_removed(self):
        with tempfile.TemporaryDirectory() as tmp:
            first = rules.patch_config_text(BASE_CONFIG, None, Path(tmp))
            second = rules.patch_config_text(first, None, Path(tmp))
        self.assertEqual(first, second)
        self.assertEqual(first.count("DOMAIN,custom.example,🚀 节点选择"), 1)
        self.assertLess(first.index("DOMAIN,custom.example,🚀 节点选择"), first.index("RULE-SET,kit-cn"))
        self.assertLess(first.index("GEOIP,CN,🎯 全球直连"), first.index("MATCH,🐟 漏网之鱼"))

    def test_strict_cn_mode_rejects_cn_destinations_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            text = rules.patch_config_text(
                BASE_CONFIG,
                None,
                Path(tmp),
                {"CN_TRAFFIC_MODE": "reject"},
            )
        self.assertIn("RULE-SET,kit-cn,REJECT", text)
        self.assertIn("GEOSITE,cn,REJECT", text)
        self.assertIn("DOMAIN-SUFFIX,cn,REJECT", text)
        self.assertIn("GEOIP,CN,REJECT", text)
        self.assertNotIn("GEOIP,CN,🎯 全球直连", text)
        self.assertIn("MATCH,🐟 漏网之鱼", text)

    def test_invalid_cn_mode_is_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaisesRegex(ValueError, "CN_TRAFFIC_MODE"):
                rules.patch_config_text(
                    BASE_CONFIG,
                    None,
                    Path(tmp),
                    {"CN_TRAFFIC_MODE": "block-inbound"},
                )

    def test_patch_rules_does_not_touch_top_level_sections_after_rules(self):
        lines = ["rules:", "  - MATCH,🐟 漏网之鱼", "custom-after-rules:", "  - keep-this-entry"]
        updated = rules.patch_rules(lines, "🎯 全球直连")
        self.assertIn("custom-after-rules:", updated)
        self.assertIn("  - keep-this-entry", updated)
        self.assertEqual(updated[-2:], ["custom-after-rules:", "  - keep-this-entry"])

    def test_lan_sharing_requires_explicit_opt_in(self):
        with tempfile.TemporaryDirectory() as tmp:
            text = rules.patch_config_text(
                BASE_CONFIG,
                None,
                Path(tmp),
                {"CLASH_ALLOW_LAN": "1", "CLASH_DNS_LISTEN": "0.0.0.0:1053"},
            )
        self.assertIn("allow-lan: true", text)
        self.assertIn("listen: 0.0.0.0:1053", text)

    def test_non_loopback_dns_requires_lan_opt_in(self):
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaisesRegex(ValueError, "CLASH_ALLOW_LAN=1"):
                rules.patch_config_text(
                    BASE_CONFIG,
                    None,
                    Path(tmp),
                    {"CLASH_DNS_LISTEN": "0.0.0.0:1053"},
                )


if __name__ == "__main__":
    unittest.main()

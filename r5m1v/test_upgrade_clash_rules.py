import importlib.util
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

import base64
import importlib.util
import json
import socket
import tempfile
import unittest
from pathlib import Path
from unittest import mock
from urllib.parse import unquote


MODULE_PATH = Path(__file__).resolve().parents[1] / "n6j0p" / "subconfig-api.py"
SPEC = importlib.util.spec_from_file_location("subconfig_api", MODULE_PATH)
api = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(api)


VLESS = (
    "vless://11111111-1111-1111-1111-111111111111@example.com:8443"
    "?type=tcp&security=reality&sni=www.example.com&fp=chrome&pbk=public-key&sid=abcd#node-a"
)
TROJAN = "trojan://secret@example.net:443?type=ws&sni=example.net&path=%2Fws#node-b"


class SubscriptionSourceTests(unittest.TestCase):
    def test_extracts_plain_and_base64_links(self):
        plain = VLESS + "\n" + TROJAN + "\n"
        encoded = base64.b64encode(plain.encode()).decode()
        self.assertEqual(api.extract_subscription_links(plain), [VLESS, TROJAN])
        self.assertEqual(api.extract_subscription_links(encoded), [VLESS, TROJAN])

    def test_direct_source_does_not_require_network(self):
        self.assertEqual(api.load_source_links(VLESS), [VLESS])

    def test_rendered_region_groups_follow_node_names_and_have_safe_fallbacks(self):
        config = """port: 7890
proxies:
  - {name: 香港-HK-01, server: example.com, port: 443, type: vmess, uuid: 00000000-0000-0000-0000-000000000000, alterId: 0, cipher: auto, tls: true}
  - {name: 日本-JP-01, server: example.com, port: 443, type: vmess, uuid: 00000000-0000-0000-0000-000000000000, alterId: 0, cipher: auto, tls: true}
  - {name: old-hk-node, server: old.example.com, port: 443, type: vmess, uuid: 00000000-0000-0000-0000-000000000000, alterId: 0, cipher: auto, tls: true}
proxy-groups:
  - name: 🚀 手动切换
    type: select
    proxies:
      - 香港-HK-01
      - 日本-JP-01
      - DIRECT
  - name: 🇭🇰 香港节点
    type: url-test
    proxies:
      - old-hk-node
  - name: 🇯🇵 日本节点
    type: url-test
    proxies:
      - DIRECT
  - name: 🇺🇲 美国节点
    type: url-test
    proxies:
      - DIRECT
rules:
  - MATCH,🚀 手动切换
"""
        hk = VLESS.replace("#node-a", "#香港-HK-01")
        jp = TROJAN.replace("#node-b", "#日本-JP-01")
        rendered = api.render_clash_config(config, [hk, jp])
        groups = {item["name"]: item["proxies"] for item in api.yaml.safe_load(rendered)["proxy-groups"]}
        self.assertEqual(groups["🇭🇰 香港节点"], ["香港-HK-01"])
        self.assertEqual(groups["🇯🇵 日本节点"], ["日本-JP-01"])
        self.assertEqual(groups["🇺🇲 美国节点"], ["🚀 手动切换"])
        self.assertNotIn("DIRECT", groups["🇭🇰 香港节点"])
        self.assertNotIn("old-hk-node", rendered)

    @mock.patch.object(
        api.socket,
        "getaddrinfo",
        return_value=[(socket.AF_INET, socket.SOCK_STREAM, 6, "", ("127.0.0.1", 443))],
    )
    def test_private_remote_source_is_rejected(self, _getaddrinfo):
        with self.assertRaisesRegex(ValueError, "private or reserved"):
            api.validate_remote_url("https://internal.example/sub")


class FetchXuiLinksTests(unittest.TestCase):
    def test_fetch_xui_links_returns_enabled_inbound_links(self):
        inbounds = {
            "obj": [
                {
                    "enable": True,
                    "settings": json.dumps({"clients": [
                        {"email": "a@example.com", "enable": True, "subId": "all"},
                    ]}),
                },
                {
                    "enable": True,
                    "settings": json.dumps({"clients": [
                        {"email": "b@example.com", "enable": True, "subId": "all"},
                    ]}),
                },
                {
                    "enable": False,
                    "settings": json.dumps({"clients": [
                        {"email": "disabled@example.com", "enable": True, "subId": "all"},
                    ]}),
                },
            ]
        }
        links_by_email = {
            "a@example.com": [VLESS],
            "b@example.com": [TROJAN],
            "disabled@example.com": ["vless://disabled@example.com:8443#disabled"],
        }
        called_paths = []

        def fake_xui_json(path):
            called_paths.append(path)
            if path == "/panel/api/inbounds/list":
                return inbounds
            email = unquote(path.rsplit("/", 1)[-1])
            return {"success": True, "obj": links_by_email[email]}

        with mock.patch.object(api, "xui_json", side_effect=fake_xui_json), \
                mock.patch.object(api, "ALL_NODES_SUB_ID", ""):
            result = api.fetch_xui_links()
        self.assertEqual(result, [VLESS, TROJAN])
        self.assertNotIn(
            "/panel/api/clients/links/disabled%40example.com", called_paths
        )

    def test_managed_hy2_unique_subids_are_included_only_in_aggregate(self):
        owned = {"email": "me-hysteria2-backup-vless-8443-kit",
                 "subId": "unique-hy2", "enable": True,
                 "comment": "domain-node:example.com; generated by 3xui-selfhost-kit"}
        manual = {"email": "private", "subId": "private-id", "enable": True}
        inbound = {"enable": True, "protocol": "hysteria",
                   "remark": "auto-hysteria2-8443",
                   "settings": {"clients": [owned, manual]}}
        def fake(path):
            if path == "/panel/api/inbounds/list":
                return {"obj": [inbound]}
            if path.endswith(owned["email"]):
                return {"success": True, "obj": [TROJAN]}
            if path.endswith(manual["email"]):
                return {"success": True, "obj": [VLESS]}
            raise AssertionError(path)
        with mock.patch.object(api, "xui_json", side_effect=fake), \
                mock.patch.object(api, "ALL_NODES_SUB_ID", "all"):
            self.assertEqual(api.fetch_xui_links(), [TROJAN])
            self.assertEqual(api.fetch_xui_links_for_sub_id("all"), [TROJAN])
            self.assertEqual(api.fetch_xui_links_for_sub_id("private-id"), [VLESS])

    def test_fetch_xui_links_returns_empty_list_without_inbounds(self):
        def fake_xui_json(path):
            self.assertEqual(path, "/panel/api/inbounds/list")
            return {"obj": []}

        with mock.patch.object(api, "xui_json", side_effect=fake_xui_json), \
                mock.patch.object(api, "ALL_NODES_SUB_ID", ""):
            # Regression: fetch_xui_links used to raise NameError here because
            # `links` was never initialized.
            self.assertEqual(api.fetch_xui_links(), [])


class ManagedSubscriptionReliabilityTests(unittest.TestCase):
    def test_raw_and_managed_short_link_follow_enabled_ports_and_refresh_fallback(self):
        comment = "domain-node:example.com; generated by 3xui-selfhost-kit"
        listener = {
            "port": 8456,
            "protocol": "vless",
            "remark": "auto-vless-reality-8447",
            "settings": {"clients": [{"email": "old", "subId": "all", "comment": comment}]},
        }
        hy2 = {
            "port": 8443,
            "protocol": "hysteria",
            "remark": "auto-hysteria2-8443",
            "settings": {"clients": [{"email": "hy", "subId": "all", "comment": comment}]},
        }
        stale = VLESS.replace(":8443?", ":8455?").split("#")[0] + "#old-8447"
        hy_links = [
            f"hysteria2://secret@hy.example:8443#hy-{i}"
            for i in (1, 2)
        ]
        config = """proxies:
  - {name: stale, server: example.com, port: 443, type: vmess}
proxy-groups:
  - name: 🔯 故障转移
    type: fallback
    url: http://www.gstatic.com/generate_204
    proxies:
      - stale
      - disconnected-alias
      - DIRECT
  - name: manual
    type: select
    proxies:
      - stale
      - DIRECT
rules:
  - MATCH,🔯 故障转移
"""
        def xui(path):
            if path.endswith("/list"):
                return {"obj": [listener, dict(listener, enable=False, port=8455), hy2]}
            return {"success": True, "obj": [stale] if path.endswith("/old") else hy_links}

        handler = mock.Mock()
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(api, "SUBSCRIPTION_DIR", Path(tmp)), \
                mock.patch.object(api, "SUBSCRIPTION_TOKEN", "subscription-test"), \
                mock.patch.object(api, "ALL_NODES_SUB_ID", "all"), \
                mock.patch.object(api, "SERVER_ALIASES", "one.example,two.example,three.example"), \
                mock.patch.object(api, "PUBLIC_REFRESH_STATE", {"at": 0.0, "count": 0}), \
                mock.patch.object(api, "xui_json", side_effect=xui), \
                mock.patch.object(api, "load_short_link", return_value=(api.MANAGED_SOURCE, "")), \
                mock.patch.object(api, "load_config_text", return_value=config), \
                mock.patch.object(api, "refresh_managed_clash_rules"):
            api.Handler.render_short_link(handler, "abcdefgh")
            raw = api.subscription_txt_path().read_text()
            self.assertEqual(raw, api.decode_base64_text(api.subscription_b64_path().read_text()))
            raw_links = raw.splitlines()
        self.assertEqual(api.urlparse(raw_links[0]).port, 8456)
        self.assertEqual(api.urlparse(raw_links[0]).hostname, api.urlparse(stale).hostname)
        self.assertEqual(raw_links[1:], hy_links)
        rendered = api.yaml.safe_load(handler.send_clash.call_args.args[0])
        self.assertEqual(rendered["proxy-groups"][0]["proxies"], ["old-8447", "hy-1"])
        self.assertEqual(rendered["proxy-groups"][0]["url"], "https://www.gstatic.com/generate_204")
        self.assertIn("DIRECT", rendered["proxy-groups"][1]["proxies"])
        self.assertEqual(len(rendered["proxies"]), 3)

    def test_shipped_template_fresh_defaults_render_to_tls_failover_without_direct(self):
        template_path = MODULE_PATH.parents[1] / "k4q8c" / "sub" / "config" / "3.5.yaml"
        template = template_path.read_text(encoding="utf-8")
        hy = "hysteria2://password@example.com:8443#hy"
        rendered = api.yaml.safe_load(api.render_clash_config(template, [VLESS, hy], managed=True))
        groups = {group["name"]: group for group in rendered["proxy-groups"]}
        self.assertEqual(len(groups), len(rendered["proxy-groups"]))
        fallback_name = "🔯 故障转移"
        for group in ("🚀 节点选择", "📹 油管视频"):
            self.assertEqual(groups[group]["proxies"], [
                fallback_name, "♻️ 自动选择", "🔮 负载均衡", "⚖️ 负载均衡-轮询",
                "🚀 手动切换", "DIRECT",
            ])
        self.assertEqual(groups[fallback_name]["url"], "https://www.gstatic.com/generate_204")
        self.assertEqual(groups[fallback_name]["proxies"], ["node-a", "hy"])
        self.assertIn("GEOIP,CN,🎯 全球直连", rendered["rules"])

    def test_same_email_in_another_subscription_prevents_port_rewrite(self):
        comment = "domain-node:example.com; generated by 3xui-selfhost-kit"
        inbounds = [
            {"protocol": "vless", "remark": f"auto-vless-reality-{port}", "port": port,
             "settings": {"clients": [{"email": "shared", "subId": sub_id, "comment": comment}]}}
            for port, sub_id in ((8456, "all"), (8443, "private"))
        ]
        def xui(path):
            if path.endswith("/list"):
                return {"obj": inbounds}
            return {"success": True, "obj": [VLESS]}
        with mock.patch.object(api, "xui_json", side_effect=xui), \
                mock.patch.object(api, "ALL_NODES_SUB_ID", "all"):
            self.assertEqual(api.fetch_xui_links(), [VLESS])
            self.assertEqual(api.fetch_xui_links_for_sub_id("all"), [VLESS])

    def test_managed_port_alignment_leaves_custom_external_gateway_untouched(self):
        inbound = {"protocol": "vless", "port": 8456, "remark": "auto-vless-reality-8447"}
        client = {"comment": "domain-node:example.com; generated by 3xui-selfhost-kit"}
        for gateway in (
            {"streamSettings": {"externalProxy": [{"port": 443}]}},
            {"shareAddr": "gateway.example:443"},
            {"shareAddr": "[2001:db8::1]:443"},
        ):
            self.assertEqual(api.align_managed_link_port(VLESS, [(dict(inbound, **gateway), client)]), VLESS)
        ambiguous = [(inbound, client), (dict(inbound, port=8457), client)]
        self.assertIsNone(api.align_managed_link_port(VLESS, ambiguous))


class ShortLinkTests(unittest.TestCase):
    def test_short_link_persists_direct_nodes(self):
        with tempfile.TemporaryDirectory() as tmp:
            with mock.patch.object(api, "SHORT_LINK_DIR", Path(tmp)):
                short_id, count = api.save_short_link(VLESS + "\n" + TROJAN)
                source, config = api.load_short_link(short_id)
                self.assertEqual(count, 2)
                self.assertEqual(source, VLESS + "\n" + TROJAN)
                self.assertEqual(config, "")
                self.assertLessEqual(len(short_id), 32)

    def test_short_link_rejects_path_traversal(self):
        with self.assertRaisesRegex(ValueError, "Invalid short link id"):
            api.short_link_path("../../secret")

    def test_managed_short_link_uses_current_subscription(self):
        with tempfile.TemporaryDirectory() as tmp:
            with mock.patch.object(api, "SHORT_LINK_DIR", Path(tmp)), mock.patch.object(
                api, "refresh_public_subscription_links"
            ) as refresh, mock.patch.object(api, "read_subscription_links", return_value=[VLESS]):
                short_id, count = api.save_short_link("", managed=True)
                source, config = api.load_short_link(short_id)
                self.assertEqual(count, 1)
                self.assertEqual(source, api.MANAGED_SOURCE)
                self.assertEqual(config, "")
                refresh.assert_called_once()


class DomainNodeTests(unittest.TestCase):
    def test_domain_node_groups_align_without_cartesian_expansion(self):
        links = [
            VLESS.replace("example.com", "source.example", 1) + str(index)
            for index in range(4)
        ]
        aliases = "a.example,b.example"
        with mock.patch.object(api, "DOMAIN_NODE_MODE", True), mock.patch.object(
            api, "SERVER_ALIASES", aliases
        ):
            aligned = api.align_links_to_aliases(links)
        self.assertEqual(len(aligned), 4)
        self.assertEqual([api.urlparse(link).hostname for link in aligned], [
            "a.example", "b.example", "a.example", "b.example"
        ])

    def test_single_link_still_expands_to_each_domain(self):
        with mock.patch.object(api, "DOMAIN_NODE_MODE", True), mock.patch.object(
            api, "SERVER_ALIASES", "a.example,b.example"
        ):
            self.assertIsNone(api.align_links_to_aliases([VLESS]))
            expanded = api.expand_links_for_aliases([VLESS])
        self.assertEqual(len(expanded), 2)


class NodeParserTests(unittest.TestCase):
    def test_vless_reality_is_rendered_for_clash(self):
        node = api.parse_node(VLESS)
        text = ", ".join(node)
        self.assertIn("type: vless", text)
        self.assertIn("reality-opts:", text)
        self.assertIn('servername: "www.example.com"', text)

    def test_vmess_and_hysteria2_are_supported(self):
        payload = {
            "v": "2",
            "ps": "vmess-node",
            "add": "vmess.example",
            "port": "443",
            "id": "22222222-2222-2222-2222-222222222222",
            "aid": "0",
            "scy": "auto",
            "net": "ws",
            "host": "cdn.example",
            "path": "/ws",
            "tls": "tls",
            "sni": "cdn.example",
        }
        vmess = "vmess://" + base64.b64encode(json.dumps(payload).encode()).decode()
        self.assertIn("type: vmess", api.parse_node(vmess))

        hysteria = "hysteria2://password@hy.example:8443?sni=hy.example&insecure=1#hy-node"
        self.assertIn("type: hysteria2", api.parse_node(hysteria))

    def test_legacy_base64_shadowsocks_is_supported(self):
        body = base64.urlsafe_b64encode(b"aes-256-gcm:secret@ss.example:8388").decode().rstrip("=")
        node = api.parse_node("ss://" + body + "#ss-node")
        text = ", ".join(node)
        self.assertIn('server: "ss.example"', text)
        self.assertIn('cipher: "aes-256-gcm"', text)


class ClashRenderTests(unittest.TestCase):
    def test_source_nodes_replace_placeholders_and_expand_groups(self):
        config = """port: 7890
proxies:
  - {name: placeholder-a, server: example.com, port: 443, type: vmess}
proxy-groups:
  - name: select
    type: select
    proxies:
      - placeholder-a
rules:
  - MATCH,select
"""
        rendered = api.render_clash_config(config, [VLESS, TROJAN])
        self.assertIn("type: vless", rendered)
        self.assertIn("type: trojan", rendered)
        self.assertIn("node-b", rendered)
        self.assertNotIn("placeholder-a@example.net", rendered)
        self.assertNotIn("server: example.com", rendered)

    def test_extra_hysteria2_keeps_its_own_name_and_type(self):
        config = """port: 7890
proxies:
  - {name: placeholder-a, server: example.com, port: 443, type: vmess}
proxy-groups:
  - name: select
    type: select
    proxies:
      - placeholder-a
rules:
  - MATCH,select
"""
        hysteria = "hysteria2://password@hy.example:8443?sni=hy.example&alpn=h3#hy2-node"
        parsed = api.yaml.safe_load(api.render_clash_config(config, [VLESS, hysteria]))
        self.assertEqual([proxy["name"] for proxy in parsed["proxies"]], ["placeholder-a", "hy2-node"])
        self.assertEqual(parsed["proxies"][1]["type"], "hysteria2")
        self.assertIn("hy2-node", parsed["proxy-groups"][0]["proxies"])

    def test_node_count_and_groups_match_input(self):
        proxies = "\n".join(
            f"  - {{name: {index}, server: old.example, port: 443, type: vmess}}"
            for index in range(1, 21)
        )
        group_nodes = "\n".join(f"      - {index}" for index in range(1, 21))
        config = (
            "port: 7890\nproxies:\n" + proxies + "\nproxy-groups:\n"
            "  - name: manual\n    type: select\n    proxies:\n" + group_nodes +
            "\nrules:\n  - MATCH,manual\n"
        )
        link_base = VLESS.rsplit("#", 1)[0]
        for count in (1, 5, 20, 21):
            with self.subTest(count=count):
                rendered = api.render_clash_config(
                    config,
                    [f"{link_base}#node-{index}" for index in range(1, count + 1)],
                )
                parsed = api.yaml.safe_load(rendered)
                expected = [str(i) for i in range(1, count + 1)]
                self.assertEqual([proxy["name"] for proxy in parsed["proxies"]], expected)
                self.assertEqual(parsed["proxy-groups"][0]["proxies"], expected)

    def test_config_requires_expected_sections(self):
        with self.assertRaisesRegex(ValueError, "proxy-groups"):
            api.validate_config_text("proxies:\n  []\nrules:\n  []\n")

    def test_config_reports_yaml_error_location(self):
        broken = "proxies:\n  - {name: broken server: x}\nproxy-groups:\nrules:\n"
        with self.assertRaisesRegex(ValueError, r"line 2, column 25"):
            api.validate_config_text(broken)


class ManagedClashRuleRefreshTests(unittest.TestCase):
    def test_rule_updater_is_called_once_and_success_is_cached(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            updater = root / "upgrade-clash-rules.py"
            updater.write_text("# updater stub\n", encoding="utf-8")
            config = root / "3.5.yaml"
            config.write_text("proxies: []\nproxy-groups: []\nrules: []\n", encoding="utf-8")
            state = root / "clash-rules-refresh.json"
            completed = api.subprocess.CompletedProcess(["python"], 0, stdout="ok", stderr="")
            with mock.patch.object(api, "CLASH_RULES_UPDATER", updater), \
                    mock.patch.object(api, "CONFIG_PATH", config), \
                    mock.patch.object(api, "CLASH_RULES_DIR", root / "rules"), \
                    mock.patch.object(api, "CLASH_RULES_BACKUP_DIR", root / "backups"), \
                    mock.patch.object(api, "CLASH_RULES_LOCK_FILE", root / "clash-rules.lock"), \
                    mock.patch.object(api, "CLASH_RULES_REFRESH_STATE_FILE", state), \
                    mock.patch.object(api, "CLASH_RULES_REFRESH_INTERVAL", 3600), \
                    mock.patch.object(api.subprocess, "run", return_value=completed) as run:
                first = api.refresh_managed_clash_rules()
                second = api.refresh_managed_clash_rules()

        self.assertTrue(first["success"])
        self.assertTrue(first["updated"])
        self.assertTrue(second["success"])
        self.assertTrue(second["cached"])
        run.assert_called_once()
        command = run.call_args.args[0]
        self.assertIn("--refresh", command)
        self.assertIn(str(config), command)
        self.assertIn(str(root / "rules"), command)
        self.assertIn(str(root / "backups"), command)
        self.assertIn(str(root / "clash-rules.lock"), command)

    def test_failed_rule_refresh_keeps_last_successful_state_and_backs_off(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            updater = root / "upgrade-clash-rules.py"
            updater.write_text("# updater stub\n", encoding="utf-8")
            config = root / "3.5.yaml"
            config.write_text("proxies: []\nproxy-groups: []\nrules: []\n", encoding="utf-8")
            state = root / "clash-rules-refresh.json"
            failed = api.subprocess.CompletedProcess(["python"], 1, stdout="", stderr="upstream unavailable")
            with mock.patch.object(api, "CLASH_RULES_UPDATER", updater), \
                    mock.patch.object(api, "CONFIG_PATH", config), \
                    mock.patch.object(api, "CLASH_RULES_DIR", root / "rules"), \
                    mock.patch.object(api, "CLASH_RULES_BACKUP_DIR", root / "backups"), \
                    mock.patch.object(api, "CLASH_RULES_LOCK_FILE", root / "clash-rules.lock"), \
                    mock.patch.object(api, "CLASH_RULES_REFRESH_STATE_FILE", state), \
                    mock.patch.object(api, "CLASH_RULES_REFRESH_RETRY_INTERVAL", 900), \
                    mock.patch.object(api.subprocess, "run", return_value=failed) as run:
                first = api.refresh_managed_clash_rules()
                second = api.refresh_managed_clash_rules()

        self.assertFalse(first["success"])
        self.assertIn("upstream unavailable", first["error"])
        self.assertFalse(second["success"])
        self.assertTrue(second["cached"])
        self.assertIn("upstream unavailable", second["error"])
        run.assert_called_once()


    def test_client_short_subscription_fetch_checks_managed_rules_before_render(self):
        handler = mock.Mock()
        with mock.patch.object(api, "load_short_link", return_value=("source", "")), \
                mock.patch.object(api, "refresh_managed_clash_rules") as refresh_rules, \
                mock.patch.object(api, "load_config_text", return_value="config"), \
                mock.patch.object(api, "load_source_links", return_value=[VLESS]), \
                mock.patch.object(api, "render_clash_config", return_value="rendered"):
            api.Handler.render_short_link(handler, "abcdefgh")
        refresh_rules.assert_called_once_with()
        handler.send_clash.assert_called_once_with("rendered")

    def test_public_subscription_refresh_reports_managed_35_rule_status(self):
        handler = mock.Mock()
        rules_status = {"success": True, "updated": True, "cached": False}
        with mock.patch.object(api, "refresh_public_subscription_links", return_value=(7, False)), \
                mock.patch.object(api, "refresh_managed_clash_rules", return_value=rules_status) as refresh_rules:
            api.Handler.refresh_public_links(handler)
        handler.send_json.assert_called_once_with(
            200,
            {"success": True, "count": 7, "cached": False, "rules": rules_status},
        )
        refresh_rules.assert_called_once_with(force=True)


if __name__ == "__main__":
    unittest.main()

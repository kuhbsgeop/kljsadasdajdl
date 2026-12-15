import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "n6j0p" / "apply-presets.sh"


class ApplyPresetsTests(unittest.TestCase):
    def test_saved_api_token_is_validated_before_reuse(self):
        source = SCRIPT.read_text(encoding="utf-8")
        token_fn = source.split("api_token() {", 1)[1].split("\n}\n\nTOKEN=", 1)[0]
        self.assertIn("Authorization: Bearer ${existing}", token_fn)
        self.assertIn("$API_BASE/panel/api/server/status", token_fn)
        self.assertIn('if [ "$status" = "200" ]', token_fn)
        self.assertIn("refreshing it from the local panel CLI", token_fn)
        self.assertIn("/app/x-ui setting -getApiToken true", token_fn)
        self.assertLess(token_fn.index('status="$(curl'), token_fn.index('printf \'%s\' "$existing"'))

    def test_builtin_subscription_also_refreshes_stale_api_token(self):
        source = (ROOT / "n6j0p" / "xui-builtin-subscription.sh").read_text(encoding="utf-8")
        token_fn = source.split("api_token() {", 1)[1].split("\n}\n\nwait_api()", 1)[0]
        self.assertIn("Authorization: Bearer ${existing}", token_fn)
        self.assertIn("$base/panel/api/server/status", token_fn)
        self.assertIn('if [ "$status" = "200" ]', token_fn)
        self.assertIn("refreshing it from the local panel CLI", token_fn)
        self.assertIn("/app/x-ui setting -getApiToken true", token_fn)


    def test_builtin_token_warning_does_not_pollute_command_substitution(self):
        source = (ROOT / "n6j0p" / "xui-builtin-subscription.sh").read_text(encoding="utf-8")
        token_fn = source.split("api_token() {", 1)[1].split("\n}\n\nwait_api()", 1)[0]
        self.assertIn(">&2", token_fn)
        self.assertNotIn('log "Saved panel API token is stale', token_fn)

    def test_domain_port_remap_moves_only_the_exact_blocked_port(self):
        source = SCRIPT.read_text(encoding="utf-8")

        def function(name):
            start = source.index(f"{name}() {{")
            end = source.index("\n}\n", start) + 2
            return source[start:end]

        script = "\n".join([
            function("apply_domain_port_remap"),
            function("domain_port_base"),
            function("domain_port_for_index"),
            "DOMAIN_PORT_START=444 DOMAIN_PORT_STEP=1 DOMAIN_PORT_REMAP=445:8454,8447:8455",
            'for i in 0 1 2; do domain_port_for_index "$i"; echo; done',
            "DOMAIN_PORT_START=8443",
            'for i in 0 1 2 3 4; do domain_port_for_index "$i"; echo; done',
        ])
        result = subprocess.run(["bash", "-c", script], text=True, capture_output=True, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), ["444", "8454", "446", "8443", "8444", "8445", "8446", "8455"])

    def test_trojan_ws_tls_inbound_is_hard_disabled(self):
        source = SCRIPT.read_text(encoding="utf-8")
        self.assertIn("ENABLE_TROJAN=0", source)
        function = source.split("write_trojan_optional() {", 1)[1].split("\n}", 1)[0]
        self.assertTrue(function.lstrip().startswith("return 0"))

if __name__ == "__main__":
    unittest.main()

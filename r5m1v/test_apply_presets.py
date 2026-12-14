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


if __name__ == "__main__":
    unittest.main()

import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "n6j0p" / "start-services.sh"


class StartServicesTests(unittest.TestCase):
    def test_caddy_starts_before_builtin_subscription_caddy_validation(self):
        source = SCRIPT.read_text(encoding="utf-8")
        mask_block = source.split('if [ "${ENABLE_MASK_SITE:-1}" = "1" ]; then', 1)[1].split("\nfi", 1)[0]
        self.assertLess(mask_block.index("compose_up_or_start"), mask_block.index("./scripts/xui-builtin-subscription.sh"))
        self.assertIn("Start the selected Caddy container before the built-in subscription", mask_block)


if __name__ == "__main__":
    unittest.main()

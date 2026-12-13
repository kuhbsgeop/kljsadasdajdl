import os
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "n6j0p" / "xui-builtin-subscription.sh"


class XuiCaddyInsertionTests(unittest.TestCase):
    def run_caddy_only(self, fail_validate=False):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            script_dir = root / "n6j0p"
            script_dir.mkdir()
            script_copy = script_dir / "xui-builtin-subscription.sh"
            script_copy.write_text(SCRIPT.read_text(encoding="utf-8"), encoding="utf-8")

            (root / ".env").write_text(
                "\n".join(
                    [
                        "HTTPS_SITE_ENABLE=1",
                        "XUI_BUILTIN_SUB_ENABLE=1",
                        "XUI_BUILTIN_SUB_PORT=2096",
                        "XUI_BUILTIN_SUB_PATH=/sub-abc/",
                        "XUI_BUILTIN_JSON_PATH=/json-abc/",
                        "XUI_BUILTIN_CLASH_PATH=/clash-abc/",
                        "CADDY_HTTPS_CONTAINER=3xui_https_site",
                    ]
                )
                + "\n",
                encoding="utf-8",
            )

            original = """{
    auto_https off
}

:80 {
    @notAcme not path /.well-known/acme-challenge/*
    handle /.well-known/acme-challenge/* {
        root * /usr/share/caddy
        file_server
    }
    redir @notAcme https://{host}{uri} 308
}

:443 {
    tls /cert/domains/fullchain.pem /cert/domains/privkey.pem
    handle_path /subconverter/* {
        reverse_proxy 127.0.0.1:25500
    }
    root * /usr/share/caddy
    file_server
}
"""
            caddyfile = root / "caddy" / "Caddyfile"
            caddyfile.parent.mkdir()
            caddyfile.write_text(original, encoding="utf-8")

            fake_bin = root / "bin"
            fake_bin.mkdir()
            docker = fake_bin / "docker"
            docker.write_text(
                """#!/bin/sh
printf '%s\\n' "$*" >> "$FAKE_DOCKER_LOG"
case "$*" in
  *"caddy validate"*)
    if [ "$FAIL_VALIDATE" = "1" ]; then exit 1; fi
    ;;
esac
exit 0
""",
                encoding="utf-8",
            )
            docker.chmod(0o755)

            log_path = root / "docker.log"
            env = os.environ.copy()
            env["PATH"] = str(fake_bin) + os.pathsep + env.get("PATH", "")
            env["FAKE_DOCKER_LOG"] = str(log_path)
            if fail_validate:
                env["FAIL_VALIDATE"] = "1"

            result = subprocess.run(
                ["bash", str(script_copy), "--caddy-only"],
                cwd=root,
                text=True,
                capture_output=True,
                env=env,
                check=False,
            )
            rendered = caddyfile.read_text(encoding="utf-8")
            docker_log = log_path.read_text(encoding="utf-8") if log_path.exists() else ""
            return result, original, rendered, docker_log

    def test_subscription_routes_are_inserted_inside_https_site(self):
        result, original, rendered, docker_log = self.run_caddy_only()
        self.assertEqual(result.returncode, 0, result.stderr)
        http_block, https_block = rendered.split(":443 {", 1)
        self.assertNotIn("# 3xui builtin subscription start", http_block)
        self.assertIn("# 3xui builtin subscription start", https_block)
        self.assertLess(
            https_block.index("tls /cert/domains/fullchain.pem"),
            https_block.index("# 3xui builtin subscription start"),
        )
        self.assertEqual(rendered.count("# 3xui builtin subscription start"), 1)
        self.assertIn("caddy validate", docker_log)
        self.assertIn("caddy reload", docker_log)
        self.assertNotIn("restart", docker_log)
        self.assertIn("handle /.well-known/acme-challenge/*", rendered)

    def test_caddyfile_update_preserves_single_file_bind_mount_inode(self):
        source = SCRIPT.read_text(encoding="utf-8")
        self.assertIn('cat "$tmp" > caddy/Caddyfile', source)
        self.assertNotIn('mv "$tmp" caddy/Caddyfile', source)

    def test_invalid_caddyfile_is_rolled_back_without_reload(self):
        result, original, rendered, docker_log = self.run_caddy_only(fail_validate=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(rendered, original)
        self.assertIn("caddy validate", docker_log)
        self.assertNotIn("caddy reload", docker_log)
        self.assertNotIn("restart", docker_log)


if __name__ == "__main__":
    unittest.main()

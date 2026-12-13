import os
import signal
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

import yaml


ROOT = Path(__file__).resolve().parents[1]
SUPERVISOR = ROOT / "n6j0p" / "docker-supervisor.sh"
RC_SERVICE = ROOT / "n6j0p" / "docker-rc-service.sh"
RC_UPDATE = ROOT / "n6j0p" / "docker-rc-update.sh"
COMPOSE = yaml.safe_load((ROOT / "compose.yaml").read_text(encoding="utf-8"))


class DockerPanelUpdaterTests(unittest.TestCase):
    def test_compose_uses_supervisor_without_host_docker_socket(self):
        service = COMPOSE["services"]["3xui"]
        self.assertEqual(service["entrypoint"], ["/usr/local/bin/3xui-supervisor"])
        mounts = service["volumes"]
        self.assertIn("./scripts/docker-supervisor.sh:/usr/local/bin/3xui-supervisor:ro", mounts)
        self.assertIn("./scripts/docker-rc-service.sh:/usr/local/bin/rc-service:ro", mounts)
        self.assertIn("./scripts/docker-rc-update.sh:/usr/local/bin/rc-update:ro", mounts)
        self.assertIn("./runtime/docker-init:/etc/init.d", mounts)
        self.assertNotIn("/var/run/docker.sock", "\n".join(mounts))

    def test_installer_and_safe_update_ship_the_compatibility_files(self):
        installer = (ROOT / "install.sh").read_text(encoding="utf-8")
        safe_update = (ROOT / "n6j0p" / "safe-update.sh").read_text(encoding="utf-8")
        for path in ("scripts/docker-supervisor.sh", "scripts/docker-rc-service.sh", "scripts/docker-rc-update.sh"):
            with self.subTest(path=path):
                self.assertIn(f'"{path}"', installer)
                self.assertIn(f'"{path}"', safe_update)
        self.assertIn("prepare_docker_update_compat", installer)
        self.assertIn("runtime/docker-init/x-ui", safe_update)
        self.assertIn("Required Docker panel-updater compatibility file is missing", safe_update)
        self.assertIn("Docker panel-update compatibility is active", safe_update)
        self.assertIn("test -x /usr/local/bin/rc-service", safe_update)

    def test_shell_scripts_parse(self):
        for path in (SUPERVISOR, RC_SERVICE, RC_UPDATE):
            with self.subTest(path=path.name):
                result = subprocess.run(["sh", "-n", str(path)], capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)

    def test_rc_update_stub_only_accepts_xui_add_and_delete(self):
        env = os.environ.copy()
        self.assertEqual(subprocess.run([str(RC_UPDATE), "x-ui", "add"], env=env).returncode, 0)
        self.assertEqual(subprocess.run([str(RC_UPDATE), "x-ui", "del"], env=env).returncode, 0)
        self.assertNotEqual(subprocess.run([str(RC_UPDATE), "docker", "add"], env=env).returncode, 0)

    def test_supervisor_stops_replaces_and_restarts_panel_process(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            app = root / "app"
            run = root / "run"
            app.mkdir()
            run.mkdir()
            event_log = root / "events.log"
            entrypoint = app / "DockerEntrypoint.sh"
            panel = app / "x-ui"

            entrypoint.write_text(
                '#!/bin/sh\n'
                'echo entrypoint >> "$EVENT_LOG"\n'
                'exec "$XUI_MAIN_FOLDER/x-ui"\n',
                encoding="utf-8",
            )
            entrypoint.chmod(0o755)

            def write_panel(version):
                panel.write_text(
                    '#!/bin/sh\n'
                    f'echo {version} >> "$EVENT_LOG"\n'
                    'trap \'echo stopped >> "$EVENT_LOG"; exit 0\' TERM\n'
                    'while :; do sleep 0.05; done\n',
                    encoding="utf-8",
                )
                panel.chmod(0o755)

            write_panel("v1")
            state_file = run / "panel-state"
            env = os.environ.copy()
            env.update(
                {
                    "XUI_MAIN_FOLDER": str(app),
                    "XUI_SUPERVISOR_RUN_DIR": str(run),
                    "XUI_SUPERVISOR_STATE_FILE": str(state_file),
                    "XUI_ENTRYPOINT_MARKER": str(run / "entrypoint-initialized"),
                    "EVENT_LOG": str(event_log),
                }
            )
            supervisor = subprocess.Popen(["sh", str(SUPERVISOR)], env=env)
            rc_env = env.copy()
            rc_env["XUI_SUPERVISOR_PID"] = str(supervisor.pid)
            rc_env["XUI_SUPERVISOR_UPDATE_LOCK"] = str(run / "panel-update.lock")

            def wait_for(predicate, message):
                deadline = time.monotonic() + 8
                while time.monotonic() < deadline:
                    if predicate():
                        return
                    time.sleep(0.05)
                self.fail(message)

            def events():
                return event_log.read_text(encoding="utf-8").splitlines() if event_log.exists() else []

            try:
                wait_for(lambda: "v1" in events(), "initial Docker entrypoint did not start panel v1")
                self.assertEqual(events().count("entrypoint"), 1)

                stopped = subprocess.run([str(RC_SERVICE), "x-ui", "stop"], env=rc_env, capture_output=True, text=True, timeout=8)
                self.assertEqual(stopped.returncode, 0, stopped.stderr)
                self.assertEqual(state_file.read_text(encoding="utf-8").strip(), "stopped")
                self.assertTrue((run / "panel-update.lock").is_file())

                write_panel("v2")
                started = subprocess.run([str(RC_SERVICE), "x-ui", "start"], env=rc_env, capture_output=True, text=True, timeout=8)
                self.assertEqual(started.returncode, 0, started.stderr)
                wait_for(lambda: "v2" in events(), "supervisor did not start the replacement panel binary")
                self.assertFalse((run / "panel-update.lock").exists())
                self.assertEqual(events().count("entrypoint"), 1, "Docker entrypoint setup should run only once per container")

                restarted = subprocess.run([str(RC_SERVICE), "x-ui", "restart"], env=rc_env, capture_output=True, text=True, timeout=8)
                self.assertEqual(restarted.returncode, 0, restarted.stderr)
                wait_for(lambda: events().count("v2") >= 2, "rc-service restart did not relaunch the panel")
                self.assertEqual(state_file.read_text(encoding="utf-8").strip(), "running")
            finally:
                if supervisor.poll() is None:
                    supervisor.send_signal(signal.SIGTERM)
                    supervisor.wait(timeout=8)

    def test_supervisor_recovers_panel_if_updater_never_sends_start(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            app = root / "app"
            run = root / "run"
            app.mkdir()
            run.mkdir()
            event_log = root / "events.log"
            entrypoint = app / "DockerEntrypoint.sh"
            panel = app / "x-ui"
            entrypoint.write_text(
                '#!/bin/sh\nexec "$XUI_MAIN_FOLDER/x-ui"\n', encoding="utf-8"
            )
            entrypoint.chmod(0o755)
            panel.write_text(
                '#!/bin/sh\n'
                'echo started >> "$EVENT_LOG"\n'
                'trap \'echo stopped >> "$EVENT_LOG"; exit 0\' TERM\n'
                'while :; do sleep 0.05; done\n',
                encoding="utf-8",
            )
            panel.chmod(0o755)
            state_file = run / "panel-state"
            update_lock = run / "panel-update.lock"
            env = os.environ.copy()
            env.update(
                {
                    "XUI_MAIN_FOLDER": str(app),
                    "XUI_SUPERVISOR_RUN_DIR": str(run),
                    "XUI_SUPERVISOR_STATE_FILE": str(state_file),
                    "XUI_SUPERVISOR_UPDATE_LOCK": str(update_lock),
                    "XUI_SUPERVISOR_UPDATE_TIMEOUT_SECS": "1",
                    "XUI_ENTRYPOINT_MARKER": str(run / "entrypoint-initialized"),
                    "EVENT_LOG": str(event_log),
                }
            )
            supervisor = subprocess.Popen(["sh", str(SUPERVISOR)], env=env)
            rc_env = env.copy()
            rc_env["XUI_SUPERVISOR_PID"] = str(supervisor.pid)

            def events():
                return event_log.read_text(encoding="utf-8").splitlines() if event_log.exists() else []

            def wait_for(predicate, message):
                deadline = time.monotonic() + 8
                while time.monotonic() < deadline:
                    if predicate():
                        return
                    time.sleep(0.05)
                self.fail(message)

            try:
                wait_for(lambda: events().count("started") >= 1, "panel did not start initially")
                stopped = subprocess.run(
                    [str(RC_SERVICE), "x-ui", "stop"],
                    env=rc_env,
                    capture_output=True,
                    text=True,
                    timeout=8,
                )
                self.assertEqual(stopped.returncode, 0, stopped.stderr)
                wait_for(
                    lambda: events().count("started") >= 2,
                    "supervisor did not recover the panel after an abandoned update",
                )
                self.assertEqual(state_file.read_text(encoding="utf-8").strip(), "running")
                self.assertFalse(update_lock.exists())
            finally:
                if supervisor.poll() is None:
                    supervisor.send_signal(signal.SIGTERM)
                    supervisor.wait(timeout=8)


if __name__ == "__main__":
    unittest.main()

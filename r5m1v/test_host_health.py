import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "n6j0p/host-health.sh"

class HostHealthTests(unittest.TestCase):
    def test_capacity_scales_with_ram(self):
        for kib, expected in [(458*1024,32768),(1048576,65536),(2097152,131072),(4194304,262144),(16777216,262144)]:
            with self.subTest(kib=kib):
                self.assertEqual(subprocess.check_output(["bash", str(SCRIPT), "--capacity", str(kib)], text=True).strip(),str(expected))

    def test_install_and_update_include_protection(self):
        for name in ["install.sh","n6j0p/safe-update.sh"]:
            source = (ROOT / name).read_text()
            self.assertIn('"scripts/host-health.sh"',source)
            self.assertIn("./scripts/host-health.sh --install",source)

    def test_no_disruptive_flush_or_restart(self):
        source=SCRIPT.read_text()
        self.assertNotIn("conntrack -F",source)
        self.assertNotIn("systemctl restart",source)
        self.assertIn("OnUnitActiveSec=1min",source)
        self.assertIn("pct >= 80",source)

    def test_udp_buffer_tuning_preserves_higher_admin_values(self):
        source = SCRIPT.read_text()
        block = "ensure_sysctl_minimum() {" + source.split("ensure_sysctl_minimum() {", 1)[1].split("\n}\n", 1)[0] + "\n}"
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bindir = root / "bin"
            bindir.mkdir()
            fake_sysctl = bindir / "sysctl"
            fake_sysctl.write_text("""#!/bin/sh
case "$1" in
  -n) awk -F= -v key="$2" '$1==key {print $2; found=1} END {if (!found) exit 1}' "$FAKE_SYSCTL_STATE" ;;
  -w) key=${2%%=*}; value=${2#*=}; tmp=${FAKE_SYSCTL_STATE}.tmp; awk -F= -v key="$key" -v value="$value" 'BEGIN{done=0} $1==key {print key"="value; done=1; next} {print} END{if(!done) print key"="value}' "$FAKE_SYSCTL_STATE" > "$tmp"; mv "$tmp" "$FAKE_SYSCTL_STATE" ;;
esac
""")
            fake_sysctl.chmod(0o755)
            state = root / "sysctl.state"
            state.write_text("net.core.rmem_default=212992\nnet.core.rmem_max=33554432\n")
            script = "\n".join([
                "log() { printf '%s\\n' \"$*\"; }",
                block,
                f'export FAKE_SYSCTL_STATE="{state}"',
                'ensure_sysctl_minimum net.core.rmem_default 524288',
                'ensure_sysctl_minimum net.core.rmem_max 16777216',
            ])
            import os
            result = subprocess.run(["bash", "-c", script], text=True, capture_output=True,
                                    env={**os.environ, "PATH": f"{bindir}:{os.environ['PATH']}"}, check=True)
            self.assertIn("net.core.rmem_default = 524288", result.stdout)
            self.assertIn("net.core.rmem_max = 33554432", result.stdout)
            self.assertIn("net.core.rmem_default=524288", state.read_text())
            self.assertIn("net.core.rmem_max=33554432", state.read_text())

    def test_udp_buffer_tuning_is_installed_and_reported(self):
        source = SCRIPT.read_text()
        self.assertIn("99-3xui-udp-buffers.conf", source)
        for key in ("net.core.rmem_default", "net.core.rmem_max", "net.core.wmem_default", "net.core.wmem_max", "net.core.netdev_max_backlog"):
            self.assertIn(key, source)
        self.assertIn("existing higher values preserved", source)
        self.assertIn("udp_buffers${udp_buffers}", source)

    def test_tcp_path_mtu_blackhole_recovery_is_installed_and_monitored(self):
        source = SCRIPT.read_text()
        self.assertIn("net.ipv4.tcp_mtu_probing", source)
        self.assertIn("99-3xui-tcp-mtu-probing.conf", source)
        self.assertIn("sysctl -w net.ipv4.tcp_mtu_probing=1", source)
        self.assertIn('log "tcp_mtu_probing=$mtu_probe"', source)
        self.assertIn("does not\n  # redirect traffic", source)

    def test_health_snapshots_distinguish_core_and_host(self):
        source = SCRIPT.read_text()
        for field in ("core_pids=", "boot=", "uptime_s=", "network_counters", "UdpRcvbufErrors", "rx_dropped"):
            self.assertIn(field, source)

    def test_network_watchdog_checks_local_route_link_and_xray_listener_without_probing_outside(self):
        source = SCRIPT.read_text()
        for field in ("default_route=present", "default IPv4 route is missing", "carrier is down", "xray_tcp_listeners="):
            self.assertIn(field, source)
        self.assertIn("no blind restart attempted", source)
        self.assertIn("network_watchdog=local-only", source)
        for external_probe in ("tcpdump", "ping -", "curl ", "wget ", "nc ", "mtr "):
            self.assertNotIn(external_probe, source)
        self.assertNotIn("conntrack -F", source)

    def test_domain_remap_targets_are_checked_against_local_xray_listeners(self):
        source = SCRIPT.read_text()
        start = source.index("check_domain_remap_xray_ports() {")
        end = source.index("\n}\n\ncase ", start) + 3
        block = 'log() { printf "%s\\n" "$*"; }\n' + source[start:end]
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bindir = root / "bin"
            bindir.mkdir()
            fake_ss = bindir / "ss"
            fake_ss.write_text('#!/bin/sh\ncat "$SS_OUTPUT"\n')
            fake_ss.chmod(0o755)
            env_file = root / ".env"
            env_file.write_text("DOMAIN_NODE_MODE=1\nDOMAIN_PORT_REMAP=445:8454,8447:8456\n")
            output = root / "ss.txt"
            output.write_text('LISTEN 0 4096 *:8456 *:* users:(("xray-linux-amd64",pid=100,fd=7))\n')
            import os
            result = subprocess.run(
                ["bash", "-c", block + "\ncheck_domain_remap_xray_ports\n"],
                text=True, capture_output=True, check=True,
                env={**os.environ, "PATH": f"{bindir}:{os.environ['PATH']}",
                     "HOST_HEALTH_ENV_FILE": str(env_file), "SS_OUTPUT": str(output)},
            )
            self.assertIn("domain_remap_xray_listener port=8456 present", result.stdout)
            self.assertIn("WARNING: DOMAIN_PORT_REMAP target TCP port 8454 has no local Xray listener", result.stdout)
            self.assertNotIn("curl ", source)
            self.assertNotIn("tcpdump", source)

    def test_network_counter_delta_warnings_detect_spikes_without_external_probes(self):
        source = SCRIPT.read_text()
        block = "network_counter_deltas() {" + source.split("network_counter_deltas() {", 1)[1].split("\n}\n", 1)[0] + "\n}"
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bindir = root / "bin"
            bindir.mkdir()
            fake_nstat = bindir / "nstat"
            fake_nstat.write_text("#!/bin/sh\ncat \"$NSTAT_OUTPUT\"\n")
            fake_nstat.chmod(0o755)
            output = root / "nstat.txt"
            output.write_text("UdpRcvbufErrors 100\nUdpSndbufErrors 0\nTcpRetransSegs 100\nIpOutDiscards 0\n")
            script = "\n".join([
                "log() { printf '%s\\n' \"$*\"; }",
                block,
                f'export HOST_HEALTH_STATE_DIR="{root / "state"}"',
                f'export NSTAT_OUTPUT="{output}"',
                'network_counter_deltas',
                f'printf "UdpRcvbufErrors 160\\nUdpSndbufErrors 0\\nTcpRetransSegs 1200\\nIpOutDiscards 0\\n" > "{output}"',
                'network_counter_deltas',
            ])
            result = subprocess.run(["bash", "-c", script], text=True, capture_output=True,
                                    env={**__import__("os").environ, "PATH": f"{bindir}:{__import__('os').environ['PATH']}"},
                                    check=True)
            self.assertIn("network_counter_delta=baseline", result.stdout)
            self.assertIn("network_counter_delta UdpRcvbufErrors=60", result.stdout)
            self.assertIn("WARNING: UdpRcvbufErrors increased by 60", result.stdout)
            self.assertIn("WARNING: TCP retransmissions increased by 1100", result.stdout)

    def test_presets_and_subscription_skip_unneeded_restart(self):
        presets = (ROOT / "n6j0p/apply-presets.sh").read_text()
        sub = (ROOT / "n6j0p/xui-builtin-subscription.sh").read_text()
        reconcile = (ROOT / "n6j0p/reconcile.sh").read_text()
        self.assertIn('if [ ! -s "$CORE_CHANGE_MARKER" ]; then', presets)
        self.assertIn('record_core_change "$path" "$response"', presets)
        self.assertIn("restart_core_if_changed", presets)
        self.assertIn('SUB_SETTINGS_CHANGED:-0', sub)
        self.assertIn("APPLY_AFTER_DOMAIN=0 RECREATE_MANAGED_INBOUNDS=0", reconcile)

    @unittest.skipUnless(shutil.which("jq"), "jq required")
    def test_core_restart_only_after_successful_mutation(self):
        source = (ROOT / "n6j0p/apply-presets.sh").read_text()
        block = source[source.index("record_core_change() {"):source.index("api_post_json() {")]
        with tempfile.TemporaryDirectory() as tmp:
            marker = Path(tmp) / "change"
            count = Path(tmp) / "restarts"
            script = block + """
set -e
CORE_CHANGE_MARKER="$1"
COUNT="$2"
: > "$CORE_CHANGE_MARKER"
api_post_form() {
  printf 'restart\\n' >> "$COUNT"
  printf '{"success":true}\\n'
}
restart_core_if_changed
record_core_change "/panel/api/inbounds/update/3" '{"success":false}'
restart_core_if_changed
record_core_change "/panel/api/xray/" '{"success":true}'
restart_core_if_changed
record_core_change "/panel/api/inbounds/update/3" '{"success":true}'
restart_core_if_changed
restart_core_if_changed
"""
            subprocess.run(["bash", "-c", script, "test", str(marker), str(count)], check=True, capture_output=True)
            self.assertEqual(count.read_text().splitlines(), ["restart"])

    def test_log_rotation_for_all_services(self):
        source=(ROOT / "compose.yaml").read_text()
        self.assertEqual(source.count("logging: *bounded-logging"),source.count("restart: unless-stopped"))
        self.assertIn('max-size: "10m"',source)
        self.assertIn('max-file: "3"',source)

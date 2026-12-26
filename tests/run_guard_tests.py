#!/usr/bin/env python3
"""Isolated macOS harness for gcp-egress-guard.sh; uses only mocks and temp dirs."""
from __future__ import annotations

import argparse
import os
import re
import stat
import subprocess
import tempfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
SOURCE = REPO_ROOT / "vps" / "gcp-egress-guard.sh"
LIMIT = 214748364800


def parse_state(path: Path) -> dict[str, str]:
    result: dict[str, str] = {}
    for line in path.read_text().splitlines():
        if "=" in line:
            key, value = line.split("=", 1)
            result[key] = value
    return result


class GuardCase:
    def __init__(self, source: Path, root: Path):
        self.root = root
        self.bin = root / "bin"
        self.bin.mkdir()
        self.state = root / "state"
        self.sentinel = root / "initialized"
        self.lock = root / "guard.lock"
        self.unlock = root / "guard.unlock"
        self.conf = root / "guard.conf"
        self.checkpoints = root / "daily_checkpoints"
        self.calibration = root / "calibration"
        self.boot = root / "boot_id"
        self.sys_net = root / "sys/class/net"
        self.log = root / "commands.log"
        self.xui_active = root / "xui_active"
        self.nft_exists = root / "nft_exists"
        self.boot.write_text("boot-a\n")
        self.xui_active.write_text("0")
        self.nft_exists.write_text("0")
        self.sys_net.mkdir(parents=True)
        self._write_mocks()
        text = source.read_text()
        replacements = {
            'CONF_FILE="/etc/gcp-egress-guard.conf"': f'CONF_FILE="{self.conf}"',
            'STATE_FILE="/var/lib/gcp-egress-guard/state"': f'STATE_FILE="{self.state}"',
            'SENTINEL_FILE="/var/lib/gcp-egress-guard/initialized"': f'SENTINEL_FILE="{self.sentinel}"',
            'LOCK_FILE="/run/gcp-egress-guard.lock"': f'LOCK_FILE="{self.lock}"',
            'UNLOCK_FLAG="/etc/gcp-egress-guard.unlock"': f'UNLOCK_FLAG="{self.unlock}"',
            'NOW_BOOT="$(cat /proc/sys/kernel/random/boot_id)"': f'NOW_BOOT="$(cat {self.boot})"',
            '/sys/class/net': str(self.sys_net),
        }
        optional_replacements = {
            'DAILY_CHECKPOINTS_FILE="/var/lib/gcp-egress-guard/daily_checkpoints"': f'DAILY_CHECKPOINTS_FILE="{self.checkpoints}"',
            'CALIBRATION_FILE="/var/lib/gcp-egress-guard/calibration"': f'CALIBRATION_FILE="{self.calibration}"',
        }
        for old, new in replacements.items():
            if old not in text:
                raise AssertionError(f"source replacement missing: {old}")
            text = text.replace(old, new)
        for old, new in optional_replacements.items():
            if old in text:
                text = text.replace(old, new)
        self.script = root / "guard.sh"
        self.script.write_text(text)
        self.script.chmod(0o755)

    def _executable(self, name: str, text: str) -> None:
        path = self.bin / name
        path.write_text(text)
        path.chmod(path.stat().st_mode | stat.S_IXUSR)

    def _write_mocks(self) -> None:
        self._executable("date", """#!/bin/bash
for arg in "$@"; do
  case "$arg" in
    '+%Y-%m') printf '%s\\n' "$MOCK_NOW_MONTH"; exit 0 ;;
    '+%Y-%m-%dT%H') printf '%s\\n' "${MOCK_NOW_HOUR_UTC:-${MOCK_NOW_DATE:-${MOCK_NOW_MONTH}-15}T12}"; exit 0 ;;
    '+%Y-%m-%d') printf '%s\\n' "${MOCK_NOW_DATE:-${MOCK_NOW_MONTH}-15}"; exit 0 ;;
    '+%s') printf '%s\\n' "${MOCK_NOW_EPOCH:-1797778000}"; exit 0 ;;
  esac
done
exec /bin/date "$@"
""")
        self._executable("ip", "#!/bin/bash\nif [ \"${MOCK_IP_FAIL:-0}\" = \"1\" ]; then exit 127; fi\nprintf 'default via 10.0.0.1 dev %s\\n' \"$MOCK_IFACE\"\n")
        self._executable("logger", "#!/bin/bash\nprintf 'logger %s\\n' \"$*\" >> \"$MOCK_LOG\"\n")
        self._executable("sync", "#!/bin/bash\nexit 0\n")
        self._executable("stat", """#!/usr/bin/python3
import os, sys
args = sys.argv[1:]
path = args[-1]
st = os.stat(path)
# Emulate the deployed root:root owner so symlink/mode checks are isolated.
if '%u:%g:%a' in args:
    env_key = 'MOCK_CAL_META' if os.path.basename(path) == 'calibration' else 'MOCK_CONF_META'
    print(os.environ.get(env_key, f'0:0:{oct(st.st_mode & 0o7777)[2:]}'))
elif '%u:%g' in args:
    print('0:0')
else:
    raise SystemExit(2)
""")
        self._executable("flock", """#!/usr/bin/python3
import fcntl, sys, time
args = sys.argv[1:]
fd = int(args[-1])
timeout = float(args[args.index('-w') + 1]) if '-w' in args else 0
end = time.monotonic() + timeout
while True:
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        raise SystemExit(0)
    except BlockingIOError:
        if time.monotonic() >= end:
            raise SystemExit(1)
        time.sleep(0.01)
""")
        self._executable("systemctl", """#!/usr/bin/python3
import fcntl, os, pathlib, sys
args = sys.argv[1:]
root = pathlib.Path(os.environ['MOCK_ROOT'])
log = pathlib.Path(os.environ['MOCK_LOG'])
with log.open('a') as f:
    f.write('systemctl ' + ' '.join(args) + '\\n')
active = root / 'xui_active'
if args[:2] == ['stop', 'x-ui']:
    if os.environ.get('MOCK_STOP_RC', '0') != '0':
        raise SystemExit(int(os.environ['MOCK_STOP_RC']))
    active.write_text('0')
    raise SystemExit(0)
if args[:2] == ['start', 'x-ui']:
    lock = root / 'guard.lock'
    fd = os.open(lock, os.O_RDWR | os.O_CREAT, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        with log.open('a') as f:
            f.write('START_BLOCKED_BY_PARENT_LOCK\\n')
        raise SystemExit(98)
    finally:
        os.close(fd)
    if os.environ.get('MOCK_START_KILL_PARENT', '0') == '1':
        os.kill(os.getppid(), 9)
        os._exit(137)
    if os.environ.get('MOCK_START_RC', '0') != '0':
        raise SystemExit(int(os.environ['MOCK_START_RC']))
    active.write_text('1')
    raise SystemExit(0)
if args[:2] == ['is-active', '--quiet'] and args[2:] == ['x-ui']:
    raise SystemExit(0 if active.read_text().strip() == '1' else 3)
raise SystemExit(0)
""")
        self._executable("nft", """#!/usr/bin/python3
import os, pathlib, sys
args = sys.argv[1:]
root = pathlib.Path(os.environ['MOCK_ROOT'])
log = pathlib.Path(os.environ['MOCK_LOG'])
with log.open('a') as f:
    f.write('nft ' + ' '.join(args) + '\\n')
flag = root / 'nft_exists'
if args[:1] == ['-f']:
    sys.stdin.read()
    if os.environ.get('MOCK_NFT_RC', '0') != '0':
        raise SystemExit(int(os.environ['MOCK_NFT_RC']))
    flag.write_text('1')
    raise SystemExit(0)
if args[:2] == ['list', 'table']:
    if flag.read_text().strip() != '1':
        raise SystemExit(1)
    print('table inet gcp_egress_guard {')
    print('  chain input { type filter hook input priority -10; policy accept;')
    print('    tcp dport 443 drop')
    if os.environ.get('MOCK_NFT_PARTIAL', '0') != '1':
        print('    udp dport 443 drop')
    print('  }')
    print('  chain output { type filter hook output priority -10; policy accept;')
    if os.environ.get('MOCK_NFT_PARTIAL', '0') != '1':
        print('    tcp sport 443 drop')
        print('    udp sport 443 drop')
    print('  }')
    print('}')
    raise SystemExit(0)
if args[:2] == ['delete', 'table']:
    if os.environ.get('MOCK_NFT_RC', '0') != '0':
        raise SystemExit(int(os.environ['MOCK_NFT_RC']))
    flag.write_text('0')
    raise SystemExit(0)
raise SystemExit(0)
""")

    def set_raw(self, iface: str, raw: int) -> None:
        stats = self.sys_net / iface / "statistics"
        stats.mkdir(parents=True, exist_ok=True)
        (stats / "tx_bytes").write_text(f"{raw}\n")

    def write_state(self, **values: object) -> None:
        if "MONTH_UTC" in values:
            state = {
                "BOOT_ID": "boot-a",
                "LAST_RAW": "1000",
                "USED_BYTES": "0",
                "WARNED": "0",
                "TRIPPED": "0",
            }
        else:
            state = {
                "MONTH_PT": "2026-12",
                "BOOT_ID": "boot-a",
                "LAST_RAW": "1000",
                "USED_BYTES": "0",
                "WARNED": "0",
                "TRIPPED": "0",
            }
        state.update({key: str(value) for key, value in values.items()})
        self.state.write_text("".join(f"{key}={value}\n" for key, value in state.items()))
        self.sentinel.touch()

    def run(self, *args: str, month: str = "2026-12", iface: str = "ens4", extra_env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
        env = {
            "PATH": f"{self.bin}:/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": str(self.root),
            "MOCK_NOW_MONTH": month,
            "MOCK_IFACE": iface,
            "MOCK_ROOT": str(self.root),
            "MOCK_LOG": str(self.log),
            "WARN_BYTES": "190",
            "LIMIT_BYTES": str(LIMIT),
        }
        if extra_env:
            env.update(extra_env)
        return subprocess.run([str(self.script), *args], env=env, text=True, capture_output=True, timeout=15)


def assert_equal(actual: object, expected: object, message: str) -> None:
    if actual != expected:
        raise AssertionError(f"{message}: expected {expected!r}, got {actual!r}")


def snapshot_guard_files(case: GuardCase) -> dict[Path, bytes | None]:
    return {
        path: path.read_bytes() if path.exists() else None
        for path in (case.state, case.sentinel, case.unlock)
    }


def assert_guard_files_unchanged(case: GuardCase, before: dict[Path, bytes | None]) -> None:
    assert_equal(snapshot_guard_files(case), before, "dry-run state/sentinel/unlock files changed")


def assert_no_user_crit(case: GuardCase) -> None:
    log = case.log.read_text() if case.log.exists() else ""
    assert_equal(log.count("-p user.crit"), 0, "dry-run user.crit logger calls")


def test_boot_cross_month(case: GuardCase) -> None:
    case.set_raw("ens4", 1600)
    case.write_state(MONTH_UTC="2026-11", LAST_RAW=1000, USED_BYTES=500)
    result = case.run("--boot")
    assert_equal(result.returncode, 0, "boot return code")
    state = parse_state(case.state)
    assert_equal(state["LAST_RAW"], "1600", "boot must sample current raw")
    case.set_raw("ens4", 1700)
    result = case.run()
    assert_equal(result.returncode, 0, "timer return code")
    assert_equal(parse_state(case.state)["USED_BYTES"], "100", "post-boot delta")


def test_boot_restore_pending(case: GuardCase) -> None:
    case.set_raw("ens4", 1600)
    case.nft_exists.write_text("1")
    case.write_state(MONTH_UTC="2026-11", LAST_RAW=1000, USED_BYTES=LIMIT, TRIPPED=1)
    result = case.run("--boot")
    assert_equal(result.returncode, 0, "tripped boot return code")
    state = parse_state(case.state)
    assert_equal(state.get("RESTORE_PENDING"), "1", "boot must defer restore confirmation")
    result = case.run()
    assert_equal(result.returncode, 0, "timer restore after boot")
    state = parse_state(case.state)
    assert_equal(state.get("RESTORE_PENDING", "0"), "0", "timer confirms boot restore")
    assert_equal(case.xui_active.read_text(), "1", "boot restore starts x-ui")


def test_legacy_state_and_excluded_default(case: GuardCase) -> None:
    case.set_raw("ens4", 1100)
    case.set_raw("wg0", 9000)
    case.write_state(USED_BYTES=100)
    result = case.run(iface="wg0")
    assert_equal(result.returncode, 0, "legacy state return code")
    state = parse_state(case.state)
    assert_equal(state["USED_BYTES"], "200", "legacy old six-key state delta")
    assert_equal(state.get("IFACE"), "ens4", "virtual default route must be excluded")
    assert_equal(state.get("RESTORE_PENDING", "0"), "0", "legacy pending default")


def test_boot_counter_deferred(case: GuardCase) -> None:
    case.set_raw("wg0", 200)
    case.write_state(MONTH_UTC="2026-11", LAST_RAW=1000, USED_BYTES=500)
    result = case.run("--boot")
    assert_equal(result.returncode, 0, "no-counter boot return code")
    state = parse_state(case.state)
    assert_equal(state["MONTH_UTC"], "2026-11", "boot must leave state untouched without counter")
    case.set_raw("ens4", 5000)
    result = case.run()
    assert_equal(result.returncode, 0, "deferred timer return code")
    state = parse_state(case.state)
    assert_equal(state["USED_BYTES"], "4000", "timer uses safe delta from previous baseline")
    assert_equal(state["LAST_RAW"], "5000", "timer sets new baseline")
    case.set_raw("ens4", 5100)
    result = case.run()
    assert_equal(parse_state(case.state)["USED_BYTES"], "4100", "subsequent timer only adds 100")


def test_boot_failure_keeps_block_until_restore(case: GuardCase) -> None:
    case.set_raw("wg0", 200)
    case.nft_exists.write_text("1")
    case.write_state(MONTH_UTC="2026-11", USED_BYTES=LIMIT, TRIPPED=1)
    result = case.run("--boot")
    assert_equal(result.returncode, 0, "failed boot init return code")
    assert_equal(case.nft_exists.read_text(), "1", "failed boot init must keep old block")
    assert_equal(parse_state(case.state)["MONTH_UTC"], "2026-11", "failed boot state unchanged")
    case.set_raw("ens4", 1100)
    result = case.run()
    assert_equal(result.returncode, 0, "timer restore after deferred boot")
    assert_equal(case.nft_exists.read_text(), "0", "timer clears block after real restore")
    assert_equal(case.xui_active.read_text(), "1", "timer starts x-ui")
    assert_equal(parse_state(case.state)["TRIPPED"], "0", "timer clears trip")


def test_clock_rollback_pending_retries(case: GuardCase) -> None:
    case.set_raw("ens4", 1100)
    case.nft_exists.write_text("1")
    case.xui_active.write_text("0")
    case.write_state(MONTH_PT="2027-01", USED_BYTES=500, RESTORE_PENDING=1)
    result = case.run(month="2026-12")
    assert_equal(result.returncode, 0, "rollback pending retry return code")
    state = parse_state(case.state)
    assert_equal(state["MONTH_PT"], "2027-01", "rollback preserves future state month")
    assert_equal(state["USED_BYTES"], "600", "rollback pending usage preserved")
    assert_equal(state.get("RESTORE_PENDING", "0"), "0", "rollback pending confirmed")
    assert_equal(case.xui_active.read_text(), "1", "rollback pending starts x-ui")
    assert_equal(case.nft_exists.read_text(), "0", "rollback pending clears block")


def test_legacy_month_utc_overlap_clamps_to_month_pt(case: GuardCase) -> None:
    case.set_raw("ens4", 1100)
    case.nft_exists.write_text("1")
    case.write_state(MONTH_UTC="2027-01", USED_BYTES=500, TRIPPED=1)
    result = case.run(month="2026-12")
    assert_equal(result.returncode, 0, "legacy overlap clamp return code")
    state = parse_state(case.state)
    assert_equal(state["MONTH_PT"], "2026-12", "legacy future MONTH_UTC clamps to current MONTH_PT")
    assert_equal(state["USED_BYTES"], "600", "legacy overlap preserves usage")
    assert_equal(state["TRIPPED"], "1", "legacy overlap preserves trip state")
    assert_equal(case.nft_exists.read_text(), "1", "legacy overlap keeps block")


def test_partial_nft_not_effective(case: GuardCase) -> None:
    case.set_raw("ens4", 1000)
    case.nft_exists.write_text("1")
    case.xui_active.write_text("0")
    case.write_state(USED_BYTES=LIMIT, TRIPPED=1)
    result = case.run(extra_env={"MOCK_NFT_PARTIAL": "1"})
    assert_equal(result.returncode, 0, "partial nft return code")
    log = case.log.read_text()
    if "TRIPPED (proxy-cutoff)" not in log or "nft -f -" not in log:
        raise AssertionError("partial/empty nft table must not count as effective block")


def test_dry_run_zero_delta_prints(case: GuardCase) -> None:
    case.set_raw("ens4", 1000)
    case.write_state(LAST_RAW=1000, USED_BYTES=0)
    before = snapshot_guard_files(case)
    result = case.run(extra_env={"DRY_RUN": "1", "WARN_BYTES": "1", "LIMIT_BYTES": "2"})
    assert_equal(result.returncode, 0, "dry-run zero delta return code")
    if "[DRY_RUN]" not in result.stdout or "limit_bytes=2" not in result.stdout:
        raise AssertionError(f"dry-run output missing expected fields: {result.stdout!r}")
    assert_guard_files_unchanged(case, before)
    assert_no_user_crit(case)


def test_restore_crash_recovers(case: GuardCase) -> None:
    case.set_raw("ens4", 1100)
    case.nft_exists.write_text("1")
    case.write_state(MONTH_UTC="2026-11", USED_BYTES=LIMIT, TRIPPED=1)
    result = case.run(extra_env={"MOCK_START_KILL_PARENT": "1"})
    if result.returncode == 0:
        raise AssertionError("simulated crash should terminate guard")
    state = parse_state(case.state)
    assert_equal(state.get("RESTORE_PENDING"), "1", "crash leaves pending marker")
    result = case.run()
    assert_equal(result.returncode, 0, "post-crash retry return code")
    state = parse_state(case.state)
    assert_equal(state.get("RESTORE_PENDING", "0"), "0", "post-crash retry clears pending")
    assert_equal(case.xui_active.read_text(), "1", "post-crash retry starts x-ui")


def test_ip_command_failure_uses_sysfs_fallback(case: GuardCase) -> None:
    case.set_raw("ens4", 1100)
    case.write_state(USED_BYTES=100)
    result = case.run(extra_env={"MOCK_IP_FAIL": "1"})
    assert_equal(result.returncode, 0, "ip failure fallback return code")
    state = parse_state(case.state)
    assert_equal(state.get("IFACE"), "ens4", "sysfs fallback selected physical interface")
    assert_equal(state["USED_BYTES"], "200", "fallback still computes delta")


def test_dry_run_unlock_prints(case: GuardCase) -> None:
    case.set_raw("ens4", 1100)
    case.unlock.touch()
    case.nft_exists.write_text("1")
    case.write_state(USED_BYTES=LIMIT, TRIPPED=1)
    before = snapshot_guard_files(case)
    result = case.run(extra_env={"DRY_RUN": "1", "WARN_BYTES": "1", "LIMIT_BYTES": "2"})
    assert_equal(result.returncode, 0, "dry-run unlock return code")
    if "[DRY_RUN]" not in result.stdout or "limit_bytes=2" not in result.stdout or "UNLOCKED" not in result.stdout:
        raise AssertionError(f"unlock dry-run output missing expected fields: {result.stdout!r}")
    assert_guard_files_unchanged(case, before)
    assert_no_user_crit(case)


def test_dry_run_trip_has_no_side_effects(case: GuardCase) -> None:
    case.set_raw("ens4", 1100)
    case.write_state(USED_BYTES=LIMIT, TRIPPED=1)
    before = snapshot_guard_files(case)
    result = case.run(extra_env={"DRY_RUN": "1"})
    assert_equal(result.returncode, 0, "dry-run trip return code")
    if "TRIPPED (proxy-cutoff)" not in result.stdout:
        raise AssertionError(f"dry-run trip output missing: {result.stdout!r}")
    assert_guard_files_unchanged(case, before)
    assert_no_user_crit(case)


def test_dry_run_fail_closed_has_no_side_effects(case: GuardCase) -> None:
    case.state.write_text("corrupted\n")
    case.sentinel.touch()
    case.unlock.write_text("keep\n")
    before = snapshot_guard_files(case)
    result = case.run(extra_env={"DRY_RUN": "1"})
    assert_equal(result.returncode, 1, "dry-run corrupted state return code")
    assert_guard_files_unchanged(case, before)
    assert_no_user_crit(case)


def test_clock_rollback(case: GuardCase) -> None:
    case.set_raw("ens4", 1100)
    case.unlock.touch()
    case.nft_exists.write_text("1")
    case.write_state(MONTH_PT="2027-01", USED_BYTES=500, TRIPPED=1)
    result = case.run(month="2026-12")
    state = parse_state(case.state)
    assert_equal(state["MONTH_PT"], "2027-01", "rollback month")
    assert_equal(state["USED_BYTES"], "600", "rollback usage")
    assert_equal(state["TRIPPED"], "1", "rollback trip")
    if not case.unlock.exists():
        raise AssertionError("rollback removed unlock flag")
    assert_equal(case.nft_exists.read_text(), "1", "rollback must keep block")
    if "Clock rollback" not in case.log.read_text():
        raise AssertionError("rollback was not logged")


def test_iface_switch(case: GuardCase) -> None:
    case.set_raw("ens4", 1000)
    case.set_raw("ens5", 200)
    case.write_state(USED_BYTES=50, IFACE="ens4")
    result = case.run(iface="ens5")
    assert_equal(result.returncode, 0, "first switch return code")
    state = parse_state(case.state)
    assert_equal(state["USED_BYTES"], "50", "first switch must not add counters")
    assert_equal(state.get("IFACE"), "ens5", "persist switched interface")
    case.set_raw("ens4", 1100)
    result = case.run(iface="ens4")
    assert_equal(result.returncode, 0, "switch-back return code")
    state = parse_state(case.state)
    assert_equal(state["USED_BYTES"], "50", "switch-back must not double count")
    assert_equal(state.get("IFACE"), "ens4", "persist switch-back interface")


def test_restore_success(case: GuardCase) -> None:
    case.set_raw("ens4", 1100)
    case.nft_exists.write_text("1")
    case.write_state(MONTH_UTC="2026-11", USED_BYTES=LIMIT, TRIPPED=1)
    result = case.run()
    assert_equal(result.returncode, 0, "restore return code")
    state = parse_state(case.state)
    assert_equal(state["USED_BYTES"], "100", "restore month delta")
    assert_equal(state["TRIPPED"], "0", "restore trip")
    assert_equal(state.get("RESTORE_PENDING", "0"), "0", "restore pending cleared")
    assert_equal(case.xui_active.read_text(), "1", "x-ui actually started")
    assert_equal(case.nft_exists.read_text(), "0", "restore clears nft")
    log = case.log.read_text()
    if "START_BLOCKED_BY_PARENT_LOCK" in log:
        raise AssertionError("parent held flock while starting x-ui")
    if "auto-restored" not in log:
        raise AssertionError("successful restore was not logged")


def test_restore_failure_then_retry(case: GuardCase) -> None:
    case.set_raw("ens4", 1100)
    case.nft_exists.write_text("1")
    case.write_state(MONTH_UTC="2026-11", USED_BYTES=LIMIT, TRIPPED=1)
    result = case.run(extra_env={"MOCK_START_RC": "1"})
    state = parse_state(case.state)
    assert_equal(state.get("RESTORE_PENDING"), "1", "failed restore stays pending")
    if "auto-restored" in case.log.read_text():
        raise AssertionError("failed restore logged success")
    before = case.log.read_text()
    result = case.run()
    assert_equal(result.returncode, 0, "retry return code")
    state = parse_state(case.state)
    assert_equal(state.get("RESTORE_PENDING", "0"), "0", "retry clears pending")
    assert_equal(case.xui_active.read_text(), "1", "retry starts x-ui")
    if "auto-restored" not in case.log.read_text()[len(before):]:
        raise AssertionError("retry did not log actual success")


def test_repeated_trip_quiet(case: GuardCase) -> None:
    case.set_raw("ens4", 1000)
    case.nft_exists.write_text("1")
    case.xui_active.write_text("0")
    case.write_state(USED_BYTES=LIMIT, TRIPPED=1)
    result = case.run()
    assert_equal(result.returncode, 0, "repeat trip return code")
    log = case.log.read_text()
    if "TRIPPED (" in log or "systemctl stop x-ui" in log:
        raise AssertionError("already-enforced trip repeated side effects/logs")


def test_enforcement_failure_visible(case: GuardCase) -> None:
    case.set_raw("ens4", 1100)
    case.write_state(LAST_RAW=1000, USED_BYTES=LIMIT)
    result = case.run(extra_env={"MOCK_STOP_RC": "1", "MOCK_NFT_RC": "1"})
    if result.returncode == 0:
        raise AssertionError("failed stop+nft returned success")
    log = case.log.read_text()
    if "systemctl stop x-ui failed" not in log or "nft" not in log:
        raise AssertionError("enforcement failures were not logged")


def assert_state_fail_closed(case: GuardCase) -> None:
    result = case.run()
    assert_equal(result.returncode, 1, "STATE_RC=2 fail-closed return code")
    assert_equal(case.xui_active.read_text(), "0", "STATE_RC=2 stops x-ui")
    assert_equal(case.nft_exists.read_text(), "1", "STATE_RC=2 applies nft block")
    log = case.log.read_text()
    if "systemctl stop x-ui" not in log or "nft -f -" not in log:
        raise AssertionError(f"STATE_RC=2 enforcement commands missing: {log!r}")


def test_missing_state_with_sentinel_fails_closed(case: GuardCase) -> None:
    case.sentinel.touch()
    if case.state.exists():
        raise AssertionError("missing-state fixture unexpectedly has a state file")
    assert_state_fail_closed(case)


def test_corrupted_state_with_sentinel_fails_closed(case: GuardCase) -> None:
    case.state.write_text("corrupted\n")
    case.sentinel.touch()
    assert_state_fail_closed(case)


def test_config_non_root_owner_rejected(case: GuardCase) -> None:
    case.conf.write_text("")
    case.conf.chmod(0o644)
    case.set_raw("ens4", 1000)
    case.write_state(USED_BYTES=0)
    result = case.run(extra_env={"MOCK_CONF_META": "1000:1000:644"})
    assert_equal(result.returncode, 1, "non-root config owner return code")
    if "must be owned by root:root" not in result.stderr:
        raise AssertionError(f"non-root config owner diagnostic missing: {result.stderr!r}")
    control = case.run(extra_env={"MOCK_CONF_META": "0:0:644"})
    assert_equal(control.returncode, 0, f"root-owned config control must succeed: {control.stderr}")


def test_config_mode_0644_accepted(case: GuardCase) -> None:
    case.conf.write_text(
        f'WARN_BYTES=190\nLIMIT_BYTES={LIMIT}\nSTATE_FILE="{case.state}"\n'
        f'SENTINEL_FILE="{case.sentinel}"\nLOCK_FILE="{case.lock}"\nUNLOCK_FLAG="{case.unlock}"\n'
    )
    case.conf.chmod(0o644)
    case.set_raw("ens4", 1000)
    case.write_state(USED_BYTES=0)
    result = case.run(extra_env={"WARN_BYTES": "", "LIMIT_BYTES": ""})
    assert_equal(result.returncode, 0, f"0644 root config must be accepted: {result.stderr}")
    case.conf.chmod(0o620)
    result = case.run(extra_env={"WARN_BYTES": "", "LIMIT_BYTES": ""})
    if result.returncode == 0:
        raise AssertionError("group-writable 0620 config accepted")


def test_config_symlink_and_mode(case: GuardCase) -> None:
    real = case.root / "real.conf"
    real.write_text(f"STATE_FILE=\"{case.state}\"\n")
    case.conf.symlink_to(real)
    result = case.run()
    if result.returncode == 0:
        raise AssertionError("symlink config accepted")
    case.conf.unlink()
    case.conf.write_text("")
    case.conf.chmod(0o666)
    result = case.run()
    if result.returncode == 0:
        raise AssertionError("group/other-writable config accepted")


def test_calibration_cap_and_burst_trip(case: GuardCase) -> None:
    # Anti-example 3: 50% exempt and 50% misconfigured ratio must still clamp to <=15% (config) / <=25% (hard cap).
    gib = 1024 ** 3
    limit = 200 * gib
    fifty_pct = int(limit * 0.50)
    fifteen_pct = int(limit * 0.15)
    case.conf.write_text(
        f'WARN_BYTES={190 * gib}\nLIMIT_BYTES={limit}\n'
        f'STATE_FILE="{case.state}"\nSENTINEL_FILE="{case.sentinel}"\n'
        f'DAILY_CHECKPOINTS_FILE="{case.checkpoints}"\nCALIBRATION_FILE="{case.calibration}"\n'
        f'LOCK_FILE="{case.lock}"\nUNLOCK_FLAG="{case.unlock}"\n'
        'CALIBRATION_MODE="daily_writeback"\nCALIBRATION_MAX_EXEMPT_RATIO="0.15"\n'
    )
    case.conf.chmod(0o644)
    case.calibration.write_text(
        'MONTH_PT=2026-12\nCUTOFF_DATE_PT=2026-12-14\n'
        f'CHECKPOINT_USED_BYTES={fifty_pct}\nEXEMPT_BYTES={fifty_pct}\n'
        'SHARED_EXTRA_BYTES=0\nUPDATED_AT=2026-12-15T12:00:00Z\n'
    )
    case.calibration.chmod(0o644)
    case.set_raw("ens4", 1000)
    # Raw used = 210 GiB -> clamped 15% exempt = 30 GiB -> effective = 180 GiB (below warn)
    case.write_state(LAST_RAW=1000, USED_BYTES=210 * gib)
    r = case.run(extra_env={"DRY_RUN": "1", "WARN_BYTES": "", "LIMIT_BYTES": ""})
    assert_equal(r.returncode, 0, f"cap dry-run failed: {r.stderr}")
    assert f"exempt_bytes={fifteen_pct}" in r.stdout, r.stdout
    assert "OK used_bytes=" in r.stdout, r.stdout

    # Sudden burst to 235 GiB raw -> 235 - 30 = 205 GiB effective -> MUST trip!
    case.write_state(LAST_RAW=1000, USED_BYTES=235 * gib)
    r2 = case.run(extra_env={"DRY_RUN": "1", "WARN_BYTES": "", "LIMIT_BYTES": ""})
    assert_equal(r2.returncode, 0, f"burst dry-run failed: {r2.stderr}")
    assert "TRIPPED (proxy-cutoff)" in r2.stdout, r2.stdout

    # Misconfigured 0.50 ratio must hard-clamp at 0.25 (50 GiB), NOT 100 GiB.
    case.conf.write_text(
        case.conf.read_text().replace('CALIBRATION_MAX_EXEMPT_RATIO="0.15"', 'CALIBRATION_MAX_EXEMPT_RATIO="0.50"')
    )
    case.calibration.write_text(
        'MONTH_PT=2026-12\nCUTOFF_DATE_PT=2026-12-14\n'
        f'CHECKPOINT_USED_BYTES={120 * gib}\nEXEMPT_BYTES={100 * gib}\n'
        'SHARED_EXTRA_BYTES=0\nUPDATED_AT=2026-12-15T12:00:00Z\n'
    )
    case.write_state(LAST_RAW=1000, USED_BYTES=210 * gib)
    r3 = case.run(extra_env={"DRY_RUN": "1", "WARN_BYTES": "", "LIMIT_BYTES": ""})
    assert f"exempt_bytes={50 * gib}" in r3.stdout, r3.stdout


def test_calibration_shared_extra_tightens_cutoff(case: GuardCase) -> None:
    # Anti-example 4: multi-VM shared pool forces early trip.
    gib = 1024 ** 3
    limit = 200 * gib
    case.conf.write_text(
        f'WARN_BYTES={190 * gib}\nLIMIT_BYTES={limit}\n'
        f'STATE_FILE="{case.state}"\nSENTINEL_FILE="{case.sentinel}"\n'
        f'DAILY_CHECKPOINTS_FILE="{case.checkpoints}"\nCALIBRATION_FILE="{case.calibration}"\n'
        f'LOCK_FILE="{case.lock}"\nUNLOCK_FLAG="{case.unlock}"\n'
        'CALIBRATION_MODE="daily_writeback"\nCALIBRATION_MAX_EXEMPT_RATIO="0.15"\n'
    )
    case.conf.chmod(0o644)
    case.calibration.write_text(
        'MONTH_PT=2026-12\nCUTOFF_DATE_PT=2026-12-14\n'
        f'CHECKPOINT_USED_BYTES={100 * gib}\nEXEMPT_BYTES={10 * gib}\n'
        f'SHARED_EXTRA_BYTES={30 * gib}\nUPDATED_AT=2026-12-15T12:00:00Z\n'
    )
    case.calibration.chmod(0o644)
    case.set_raw("ens4", 1000)
    # Local raw 175 GiB + shared extra 30 GiB = 205 GiB (EXEMPT forced to 0 when SHARED_EXTRA > 0) -> TRIP!
    case.write_state(LAST_RAW=1000, USED_BYTES=175 * gib)
    r = case.run(extra_env={"DRY_RUN": "1", "WARN_BYTES": "", "LIMIT_BYTES": ""})
    assert_equal(r.returncode, 0, r.stderr)
    assert "TRIPPED (proxy-cutoff)" in r.stdout, r.stdout


def test_calibration_cross_month_and_fail_closed(case: GuardCase) -> None:
    # Anti-example 5: symlink, non-root, group-writable, corrupt, checkpoint>used, and cross-month rollover.
    gib = 1024 ** 3
    limit = 200 * gib
    case.conf.write_text(
        f'WARN_BYTES={190 * gib}\nLIMIT_BYTES={limit}\n'
        f'STATE_FILE="{case.state}"\nSENTINEL_FILE="{case.sentinel}"\n'
        f'DAILY_CHECKPOINTS_FILE="{case.checkpoints}"\nCALIBRATION_FILE="{case.calibration}"\n'
        f'LOCK_FILE="{case.lock}"\nUNLOCK_FLAG="{case.unlock}"\n'
        'CALIBRATION_MODE="daily_writeback"\nCALIBRATION_MAX_EXEMPT_RATIO="0.15"\n'
    )
    case.conf.chmod(0o644)
    case.set_raw("ens4", 1000)
    case.write_state(LAST_RAW=1000, USED_BYTES=201 * gib)

    valid_cal = (
        'MONTH_PT=2026-12\nCUTOFF_DATE_PT=2026-12-14\n'
        f'CHECKPOINT_USED_BYTES={50 * gib}\nEXEMPT_BYTES={20 * gib}\n'
        'SHARED_EXTRA_BYTES=0\nUPDATED_AT=2026-12-15T12:00:00Z\n'
    )
    # 1) symlink ignored -> raw 201 GiB trips
    target = case.root / "real_cal"
    target.write_text(valid_cal)
    case.calibration.symlink_to(target)
    r = case.run(extra_env={"DRY_RUN": "1", "WARN_BYTES": "", "LIMIT_BYTES": ""})
    assert "TRIPPED (proxy-cutoff)" in r.stdout, f"symlink calibration must fail-closed: {r.stdout}"
    case.calibration.unlink()

    # 2) non-root owner ignored -> trips
    case.calibration.write_text(valid_cal)
    case.calibration.chmod(0o644)
    r = case.run(extra_env={"DRY_RUN": "1", "WARN_BYTES": "", "LIMIT_BYTES": "", "MOCK_CAL_META": "1000:1000:644"})
    assert "TRIPPED (proxy-cutoff)" in r.stdout, f"non-root calibration must fail-closed: {r.stdout}"

    # 3) group-writable ignored -> trips
    case.calibration.chmod(0o664)
    r = case.run(extra_env={"DRY_RUN": "1", "WARN_BYTES": "", "LIMIT_BYTES": ""})
    assert "TRIPPED (proxy-cutoff)" in r.stdout, f"group-writable calibration must fail-closed: {r.stdout}"

    # 4) corrupt / checkpoint > used ignored -> trips
    case.calibration.chmod(0o644)
    case.calibration.write_text("CORRUPT=true\n")
    r = case.run(extra_env={"DRY_RUN": "1", "WARN_BYTES": "", "LIMIT_BYTES": ""})
    assert "TRIPPED (proxy-cutoff)" in r.stdout, f"corrupt calibration must fail-closed: {r.stdout}"

    case.calibration.write_text(
        'MONTH_PT=2026-12\nCUTOFF_DATE_PT=2026-12-14\n'
        f'CHECKPOINT_USED_BYTES={250 * gib}\nEXEMPT_BYTES={20 * gib}\n'
        'SHARED_EXTRA_BYTES=0\nUPDATED_AT=2026-12-15T12:00:00Z\n'
    )
    r = case.run(extra_env={"DRY_RUN": "1", "WARN_BYTES": "", "LIMIT_BYTES": ""})
    assert "TRIPPED (proxy-cutoff)" in r.stdout, f"checkpoint>used must fail-closed: {r.stdout}"

    # 5) cross-month rollover deletes old calibration and resets daily_checkpoints
    case.calibration.write_text(valid_cal)
    case.checkpoints.write_text("MONTH_PT=2026-12\n2026-12-15=1000:1797300000\n")
    case.write_state(MONTH_PT="2026-12", LAST_RAW=1000, USED_BYTES=50 * gib)
    r = case.run(month="2027-01", extra_env={"WARN_BYTES": "", "LIMIT_BYTES": "", "MOCK_NOW_DATE": "2027-01-01", "MOCK_NOW_EPOCH": "1798790400"})
    assert_equal(r.returncode, 0, r.stderr)
    assert not case.calibration.exists(), "cross-month rollover must remove stale calibration file"
    cp_text = case.checkpoints.read_text()
    assert cp_text.startswith("MONTH_PT=2027-01\n") and "2026-12-15" not in cp_text, cp_text
    assert "2027-01-01=0:1798790400" in cp_text, cp_text


def test_daily_checkpoints_write_once_per_day(case: GuardCase) -> None:
    case.set_raw("ens4", 1500)
    case.write_state(LAST_RAW=1000, USED_BYTES=500)
    r = case.run(month="2026-12", extra_env={"MOCK_NOW_DATE": "2026-12-20", "MOCK_NOW_EPOCH": "1797753600"})
    assert_equal(r.returncode, 0, r.stderr)
    first = case.checkpoints.read_text()
    assert "MONTH_PT=2026-12" in first and "2026-12-20=1000:1797753600" in first, first
    case.set_raw("ens4", 2500)
    r2 = case.run(month="2026-12", extra_env={"MOCK_NOW_DATE": "2026-12-20", "MOCK_NOW_EPOCH": "1797753900"})
    assert_equal(r2.returncode, 0, r2.stderr)
    assert_equal(case.checkpoints.read_text(), first, "same-day checkpoint must be preserved unchanged")


def test_calibration_display_mode_ignores_file(case: GuardCase) -> None:
    gib = 1024 ** 3
    limit = 200 * gib
    case.conf.write_text(
        f'WARN_BYTES={190 * gib}\nLIMIT_BYTES={limit}\n'
        f'STATE_FILE="{case.state}"\nSENTINEL_FILE="{case.sentinel}"\n'
        f'DAILY_CHECKPOINTS_FILE="{case.checkpoints}"\nCALIBRATION_FILE="{case.calibration}"\n'
        f'LOCK_FILE="{case.lock}"\nUNLOCK_FLAG="{case.unlock}"\n'
        'CALIBRATION_MODE="display"\nCALIBRATION_MAX_EXEMPT_RATIO="0.15"\n'
    )
    case.conf.chmod(0o644)
    case.calibration.write_text(
        'MONTH_PT=2026-12\nCUTOFF_DATE_PT=2026-12-14\n'
        f'CHECKPOINT_USED_BYTES={50 * gib}\nEXEMPT_BYTES={25 * gib}\n'
        'SHARED_EXTRA_BYTES=0\nUPDATED_AT=2026-12-15T12:00:00Z\n'
    )
    case.calibration.chmod(0o644)
    case.set_raw("ens4", 1000)
    case.write_state(LAST_RAW=1000, USED_BYTES=201 * gib)
    r = case.run(extra_env={"DRY_RUN": "1", "WARN_BYTES": "", "LIMIT_BYTES": ""})
    assert_equal(r.returncode, 0, r.stderr)
    assert "TRIPPED (proxy-cutoff)" in r.stdout, f"display mode must ignore calibration file: {r.stdout}"
    assert "exempt_bytes=" not in r.stdout, r.stdout


def test_usage_history_hourly_daily_and_cross_month(case: GuardCase) -> None:
    hist = case.state.parent / "usage_history"
    case.xui_active.write_text("1")
    case.set_raw("ens4", 1000)
    case.write_state(MONTH_PT="2026-12", LAST_RAW=1000, USED_BYTES=10)

    # DRY_RUN must not create or mutate usage_history
    r_dry = case.run(extra_env={"DRY_RUN": "1", "MOCK_NOW_DATE": "2026-12-31", "MOCK_NOW_HOUR_UTC": "2026-12-31T23"})
    assert_equal(r_dry.returncode, 0, r_dry.stderr)
    assert not hist.exists(), "DRY_RUN must not write usage_history"

    # First delta in Dec (stays below LIMIT=200)
    case.set_raw("ens4", 1050)
    r1 = case.run(extra_env={"MOCK_NOW_DATE": "2026-12-31", "MOCK_NOW_HOUR_UTC": "2026-12-31T23"})
    assert_equal(r1.returncode, 0, r1.stderr)
    assert hist.exists(), "usage_history should be created"
    assert oct(hist.stat().st_mode & 0o777) == "0o600", oct(hist.stat().st_mode & 0o777)
    lines1 = dict(l.split("=", 1) for l in hist.read_text().splitlines() if "=" in l)
    assert_equal(lines1.get("H:2026-12-31T23"), "50", "first hourly delta")
    assert_equal(lines1.get("D:2026-12-31"), "50", "first daily delta")

    # Inject corrupted line + >72 hourly + >35 daily lines to verify resilience and retention caps
    seed = ["GARBAGE_LINE", "H:bad=999", "D:2026-12-01=notnum"]
    for i in range(80):
        day = 1 + (i // 24)
        hr = i % 24
        seed.append(f"H:2026-10-{day:02d}T{hr:02d}=10")
    for i in range(40):
        mo = 9 if i < 20 else 10
        d = (i % 20) + 1
        seed.append(f"D:2026-{mo:02d}-{d:02d}=20")
    seed.extend(hist.read_text().splitlines())
    hist.write_text("\n".join(seed) + "\n")

    # Cross-month rollover MUST preserve usage_history and accumulate new-month delta safely
    case.set_raw("ens4", 1080)
    r2 = case.run(month="2027-01", extra_env={"MOCK_NOW_DATE": "2027-01-01", "MOCK_NOW_HOUR_UTC": "2027-01-01T00"})
    assert_equal(r2.returncode, 0, r2.stderr)
    raw_lines = [l for l in hist.read_text().splitlines() if l.strip()]
    h_lines = [l for l in raw_lines if l.startswith("H:")]
    d_lines = [l for l in raw_lines if l.startswith("D:")]
    assert len(h_lines) == 72, f"expected 72 hourly lines, got {len(h_lines)}"
    assert len(d_lines) == 35, f"expected 35 daily lines, got {len(d_lines)}"
    parsed = dict(l.split("=", 1) for l in raw_lines if "=" in l)
    assert_equal(parsed.get("H:2026-12-31T23"), "50", "prior month hourly preserved across rollover")
    assert_equal(parsed.get("D:2026-12-31"), "50", "prior month daily preserved across rollover")
    assert_equal(parsed.get("H:2027-01-01T00"), "30", "new month hourly delta")
    assert_equal(parsed.get("D:2027-01-01"), "30", "new month daily delta")
    assert_equal(case.xui_active.read_text(), "1", "corrupted history line must not trip fail-closed")
    assert_equal(parse_state(case.state)["TRIPPED"], "0", "corrupted history line must not trip guard")


TESTS = {
    "boot_cross_month": test_boot_cross_month,
    "boot_restore_pending": test_boot_restore_pending,
    "legacy_state_and_excluded_default": test_legacy_state_and_excluded_default,
    "boot_counter_deferred": test_boot_counter_deferred,
    "boot_failure_keeps_block_until_restore": test_boot_failure_keeps_block_until_restore,
    "clock_rollback_pending_retries": test_clock_rollback_pending_retries,
    "legacy_month_utc_overlap_clamps_to_month_pt": test_legacy_month_utc_overlap_clamps_to_month_pt,
    "partial_nft_not_effective": test_partial_nft_not_effective,
    "dry_run_zero_delta_prints": test_dry_run_zero_delta_prints,
    "dry_run_trip_has_no_side_effects": test_dry_run_trip_has_no_side_effects,
    "dry_run_fail_closed_has_no_side_effects": test_dry_run_fail_closed_has_no_side_effects,
    "restore_crash_recovers": test_restore_crash_recovers,
    "ip_command_failure_uses_sysfs_fallback": test_ip_command_failure_uses_sysfs_fallback,
    "clock_rollback": test_clock_rollback,
    "iface_switch": test_iface_switch,
    "restore_success": test_restore_success,
    "restore_failure_then_retry": test_restore_failure_then_retry,
    "repeated_trip_quiet": test_repeated_trip_quiet,
    "enforcement_failure_visible": test_enforcement_failure_visible,
    "missing_state_with_sentinel_fails_closed": test_missing_state_with_sentinel_fails_closed,
    "corrupted_state_with_sentinel_fails_closed": test_corrupted_state_with_sentinel_fails_closed,
    "config_non_root_owner_rejected": test_config_non_root_owner_rejected,
    "config_mode_0644_accepted": test_config_mode_0644_accepted,
    "dry_run_unlock_prints": test_dry_run_unlock_prints,
    "config_symlink_and_mode": test_config_symlink_and_mode,
    "calibration_cap_and_burst_trip": test_calibration_cap_and_burst_trip,
    "calibration_shared_extra_tightens_cutoff": test_calibration_shared_extra_tightens_cutoff,
    "calibration_cross_month_and_fail_closed": test_calibration_cross_month_and_fail_closed,
    "daily_checkpoints_write_once_per_day": test_daily_checkpoints_write_once_per_day,
    "calibration_display_mode_ignores_file": test_calibration_display_mode_ignores_file,
    "usage_history_hourly_daily_and_cross_month": test_usage_history_hourly_daily_and_cross_month,
}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--source", type=Path, default=SOURCE)
    parser.add_argument("--test", action="append", choices=sorted(TESTS))
    args = parser.parse_args()
    selected = args.test or list(TESTS)
    failures = 0
    for name in selected:
        with tempfile.TemporaryDirectory(prefix="gcp-guard-test-") as tmp:
            case = GuardCase(args.source, Path(tmp))
            try:
                TESTS[name](case)
            except Exception as exc:
                failures += 1
                print(f"FAIL {name}: {exc}")
            else:
                print(f"PASS {name}")
    print(f"SUMMARY total={len(selected)} failed={failures}")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())

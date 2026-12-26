#!/usr/bin/env python3
"""Behavior tests for the repaired collector using injected fixtures only."""
from __future__ import annotations

import contextlib
import fcntl
import importlib.util
import io
import json
import os
import pathlib
import shlex
import stat
import sys
import tempfile
import time
from datetime import datetime, timedelta, timezone

REPO_ROOT = pathlib.Path(__file__).resolve().parents[1]
COLLECTOR = REPO_ROOT / "mac-widget" / "scripts" / "collect_status.py"
GIB = 1024 ** 3
COUNTER = 0


def load_module(path: pathlib.Path = COLLECTOR):
    global COUNTER
    COUNTER += 1
    name = f"collector_test_{COUNTER}"
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def instance(tier="STANDARD"):
    return {
        "status": "RUNNING",
        "machineType": "projects/p/zones/us-west1-b/machineTypes/e2-micro",
        "scheduling": {"provisioningModel": "STANDARD", "preemptible": False},
        "creationTimestamp": "2026-12-01T00:00:00.67Z",
        "networkInterfaces": [{"accessConfigs": [{"natIP": "203.0.113.10", "networkTier": tier}]}],
        "disks": [{"source": "projects/p/zones/us-west1-b/disks/a"}, {"source": "projects/p/zones/us-west1-b/disks/b"}],
    }


def ssh_fixture(month: str, used_bytes: int, tripped: int = 0, warned: int = 0, xui=True, guard=True, pending: int = 0, state_ok=True):
    return {
        "month_utc": month if state_ok else "",
        "used_bytes": used_bytes if state_ok else None,
        "warn_bytes": 190 * GIB,
        "limit_bytes": 200 * GIB,
        "warned": warned if state_ok else None,
        "tripped": tripped if state_ok else None,
        "restore_pending": pending if state_ok else None,
        "mem_used_mb": 100,
        "mem_total_mb": 1000,
        "swap_used_mb": 10,
        "swap_total_mb": 2048,
        "xui_active": xui,
        "guard_active": guard,
        "state_ok": state_ok,
        "state_error": "" if state_ok else "state missing: sudo cat exited 1: No such file",
    }


def run_main(module, local: pathlib.Path, config_text: str, monkey):
    config = local.parent / "prod.env"
    config.write_text(config_text)
    for name, fn in monkey.items():
        setattr(module, name, fn)
    argv = sys.argv
    sys.argv = ["collect_status.py", "--config", str(config), "--local-dir", str(local)]
    out = io.StringIO()
    err = io.StringIO()
    try:
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = module.main()
    finally:
        sys.argv = argv
    payload = json.loads(out.getvalue()) if out.getvalue().strip() else None
    return rc, payload, err.getvalue()


def base_monkey(module, month: str, used_gib: float, tier="STANDARD", state_ok=True, tripped=0, xui=True, guard=True, pending=0):
    return {
        "fetch_instance": lambda *a: instance(tier),
        "fetch_disks": lambda *a: [
            {"type": "projects/p/zones/us-west1-b/diskTypes/pd-standard", "sizeGb": "20"},
            {"type": "projects/p/zones/us-west1-b/diskTypes/pd-standard", "sizeGb": "10"},
        ],
        "fetch_addresses": lambda *a: [],
        "fetch_snapshots": lambda *a: [],
        "fetch_vps_ssh": lambda *a: ssh_fixture(month, int(used_gib * GIB), tripped=tripped, xui=xui, guard=guard, pending=pending, state_ok=state_ok),
    }


def current_month() -> str:
    try:
        from zoneinfo import ZoneInfo

        tz = ZoneInfo("America/Los_Angeles")
    except Exception:
        tz = timezone(timedelta(hours=-8))
    return datetime.now(timezone.utc).astimezone(tz).strftime("%Y-%m")


def test_parse_time_and_config():
    m = load_module()
    parsed = m.parse_rfc3339("2026-12-19T02:16:04.67Z")
    assert parsed and parsed.utcoffset() == timedelta(0) and parsed.microsecond == 670000
    parsed2 = m.parse_rfc3339("2026-12-19T02:16:04.6789123-08:00")
    assert parsed2 and parsed2.microsecond == 678912 and parsed2.utcoffset() == timedelta(hours=-8)
    errors = []
    assert m.parse_rfc3339("bad", errors) is None and errors
    assert m.parse_service_active("active") is True
    assert m.parse_service_active("inactive") is False and m.parse_service_active("failed") is False
    assert m.parse_service_active("") is None and m.parse_service_active("unknown") is None
    with tempfile.TemporaryDirectory() as td:
        temp = pathlib.Path(td)
        local = temp / "local"
        rc, payload, err = run_main(m, local, 'GCP_PROJECT_ID="p"\nVM_NAME="v"\nWARN_GIB="nan"\n', {})
        assert rc == 2 and "finite" in err and payload is None


def test_healthy_multi_disk_and_cost_sum():
    with tempfile.TemporaryDirectory() as td:
        temp = pathlib.Path(td)
        local = temp / "local"
        m = load_module()
        monkey = base_monkey(m, current_month(), 5.0)
        monkey["fetch_addresses"] = lambda *a: [{"addressType": "EXTERNAL", "status": "IN_USE", "address": "203.0.113.10"}]
        rc, p, err = run_main(m, local, 'GCP_PROJECT_ID="proj-12345"\nVM_NAME="vm"\nGCP_ZONE="us-west1-b"\n', monkey)
        assert rc == 0 and p, err
        assert p["state_ok"] is True and p["ssh_ok"] is True
        assert p["disk_type"] == "pd-standard,pd-standard" and p["disk_size_gb"] == 30 and p["disks_ok"] is True
        assert p["health_ok"] is True and p["status"] == "ok", p["alerts"]
        assert p["est_total_gross_usd"] == round(p["est_ip_usd_so_far"] + p["est_unused_ip_usd_so_far"] + p["overage_usd"], 2)
        cache = local / "cache" / "latest_status.json"
        assert cache.exists() and oct(cache.stat().st_mode & 0o777) == "0o600"
        assert oct(cache.parent.stat().st_mode & 0o777) == "0o700"


def test_state_invalid_is_unknown_not_zero():
    with tempfile.TemporaryDirectory() as td:
        temp = pathlib.Path(td)
        local = temp / "local"
        m = load_module()
        monkey = base_monkey(m, current_month(), 5.0, state_ok=False)
        monkey["fetch_vps_ssh"] = lambda *a: ssh_fixture("", 0, state_ok=False, xui=None, guard=None)
        rc, p, err = run_main(m, local, 'GCP_PROJECT_ID="proj-12345"\nVM_NAME="vm"\n', monkey)
        assert rc == 0 and p
        assert p["used_bytes"] is None and p["used_gib"] is None and p["tripped"] is None
        assert p["ssh_ok"] is True and p["state_ok"] is False
        assert p["xui_active"] is None and p["guard_active"] is None
        assert p["health_ok"] is False and p["status"] == "unknown"
        assert p["est_total_gross_usd"] is None
        assert any("真实用量未知" in a for a in p["alerts"])


def test_trip_mismatch_versus_confirmed():
    with tempfile.TemporaryDirectory() as td:
        temp = pathlib.Path(td)
        m = load_module()
        rc, p, _ = run_main(m, temp / "a", 'GCP_PROJECT_ID="proj-12345"\nVM_NAME="vm"\n', base_monkey(m, current_month(), 201.0, tripped=1, xui=True))
        assert rc == 0 and p["status"] == "critical" and any("仍在运行" in a for a in p["alerts"])
        m2 = load_module()
        rc, p2, _ = run_main(m2, temp / "b", 'GCP_PROJECT_ID="proj-12345"\nVM_NAME="vm"\n', base_monkey(m2, current_month(), 201.0, tripped=1, xui=False))
        assert p2["status"] == "critical" and any("已确认代理停用" in a for a in p2["alerts"])


def test_premium_no_free_pool():
    with tempfile.TemporaryDirectory() as td:
        temp = pathlib.Path(td)
        m = load_module()
        rc, p, _ = run_main(m, temp / "local", 'GCP_PROJECT_ID="proj-12345"\nVM_NAME="vm"\n', base_monkey(m, current_month(), 201.0, tier="PREMIUM"))
        assert rc == 0 and p["free_pool_gib"] == 0.0
        assert p["overage_gib"] == 201.0 and p["overage_usd"] == round(201.0 * 0.23, 2)
        assert any("PREMIUM" in a for a in p["alerts"])


def test_future_month_and_bad_month():
    future = (datetime.now(timezone.utc).replace(day=1) + timedelta(days=40)).strftime("%Y-%m")
    with tempfile.TemporaryDirectory() as td:
        temp = pathlib.Path(td)
        m = load_module()
        rc, p, _ = run_main(m, temp / "local", 'GCP_PROJECT_ID="proj-12345"\nVM_NAME="vm"\n', base_monkey(m, future, 12.5))
        assert rc == 0 and p["month_utc"] == future and p["used_gib"] == 12.5
        assert any("晚于本机" in a for a in p["alerts"])
        m2 = load_module()
        fake_config = temp / "fake_ssh_config"
        fake_config.write_text("x")
        m2.SSH_CONFIG = fake_config
        m2.run_cmd = lambda *a, **k: (0, "---STATE---\nMONTH_UTC=2026-99\nUSED_BYTES=1\nWARNED=0\nTRIPPED=0\n__STATE_RC__=0\n---CONF---\n---MEM---\n---SVC---\nXUI=active\nGUARD=active\n", "")
        info = m2.fetch_vps_ssh(190 * GIB, 200 * GIB)
        assert info["state_ok"] is False and info["used_bytes"] is None and "invalid MONTH_UTC" in info["state_error"]


def test_address_snapshot_partial_unknown():
    with tempfile.TemporaryDirectory() as td:
        temp = pathlib.Path(td)
        m = load_module()
        monkey = base_monkey(m, current_month(), 5.0)
        def fail(*a): raise RuntimeError("addresses denied")
        monkey["fetch_addresses"] = fail
        monkey["fetch_snapshots"] = lambda *a: [{"name": "s1"}]
        rc, p, _ = run_main(m, temp / "a", 'GCP_PROJECT_ID="proj-12345"\nVM_NAME="vm"\n', monkey)
        assert p["addr_ok"] is False and p["snap_ok"] is True
        assert p["est_unused_ip_usd_so_far"] is None and p["est_total_gross_usd"] is None
        assert any("静态 IP" in a for a in p["alerts"]) and any("快照" in a for a in p["alerts"])
        m2 = load_module()
        monkey2 = base_monkey(m2, current_month(), 5.0)
        monkey2["fetch_snapshots"] = lambda *a: (_ for _ in ()).throw(RuntimeError("snap denied"))
        monkey2["fetch_addresses"] = lambda *a: [{"addressType": "INTERNAL", "status": "IN_USE", "address": "10.0.0.1"}]
        rc, p2, _ = run_main(m2, temp / "b", 'GCP_PROJECT_ID="proj-12345"\nVM_NAME="vm"\n', monkey2)
        assert p2["addr_ok"] is True and p2["snap_ok"] is False and p2["snap_ok"] is False
        assert p2["static_ip_count"] == 0 and p2["est_unused_ip_usd_so_far"] == 0.0
        assert any("快照" in a for a in p2["alerts"])


def test_service_unknown_and_no_old_cache_fallback():
    with tempfile.TemporaryDirectory() as td:
        temp = pathlib.Path(td)
        local = temp / "local"
        local.mkdir()
        (local / "cache").mkdir()
        (local / "cache" / "latest_status.json").write_text(json.dumps({"project_id": "proj-12345", "instance_name": "vm", "zone": "us-west1-b", "used_gib": 9.9, "vm_status": "RUNNING", "updated_iso": "2000-01-01T00:00:00+00:00"}))
        m = load_module()
        monkey = base_monkey(m, current_month(), 5.0, xui=None, guard=None)

        def fail_ssh(*args):
            raise RuntimeError("ssh down")

        monkey["fetch_vps_ssh"] = fail_ssh
        rc, p, _ = run_main(m, local, 'GCP_PROJECT_ID="proj-12345"\nVM_NAME="vm"\n', monkey)
        assert rc == 0 and p["project_id"] == "proj-12345"
        assert p["used_gib"] is None and p["used_gib"] != 9.9
        assert p["state_ok"] is False and p["ssh_ok"] is False
        assert p["vm_status"] == "RUNNING" and p["month_utc"] == current_month()
        assert p["updated_iso"] != "2000-01-01T00:00:00+00:00"
        assert p["xui_active"] is None and p["guard_active"] is None
        assert any("ssh down" in error for error in p["errors"])
        assert any("真实用量未知" in alert for alert in p["alerts"])


def test_stopped_vm_skips_ssh_without_fake_usage_or_error():
    with tempfile.TemporaryDirectory() as td:
        temp = pathlib.Path(td)
        m = load_module()
        monkey = base_monkey(m, current_month(), 5.0)
        stopped = instance()
        stopped["status"] = "STOPPED"
        monkey["fetch_instance"] = lambda *args: stopped

        def fail_if_called(*args):
            raise AssertionError("SSH must not be attempted while the VM is stopped")

        monkey["fetch_vps_ssh"] = fail_if_called
        rc, p, _ = run_main(m, temp / "local", 'GCP_PROJECT_ID="proj-12345"\nVM_NAME="vm"\n', monkey)
        assert rc == 0 and p["vm_status"] == "STOPPED"
        assert p["ssh_ok"] is False and p["state_ok"] is False and p["used_gib"] is None
        assert not any(error.startswith("ssh:") for error in p["errors"])
        assert not any("真实用量未知" in alert for alert in p["alerts"])


def test_cache_lock_prevents_old_overwrite_and_timeout():
    with tempfile.TemporaryDirectory() as td:
        temp = pathlib.Path(td)
        m = load_module()
        target = temp / "cache" / "status.json"
        scope_a = {"project_id": "a", "zone": "z", "instance_name": "i"}
        scope_b = {"project_id": "b", "zone": "z", "instance_name": "i"}
        m.atomic_write_json(target, {"updated_iso": "2026-12-19T10:00:00+08:00", "value": "new", "cache_scope": scope_a})
        m.atomic_write_json(target, {"updated_iso": "2026-12-19T09:00:00+08:00", "value": "old", "cache_scope": scope_a})
        assert json.loads(target.read_text())["value"] == "new"
        m.atomic_write_json(target, {"updated_iso": "2026-12-19T08:00:00+08:00", "value": "profile-b", "cache_scope": scope_b})
        assert json.loads(target.read_text())["value"] == "profile-b"
        target.write_text("[]")
        m.atomic_write_json(target, {"updated_iso": "2026-12-19T11:00:00+08:00", "value": "recovered", "cache_scope": scope_a})
        assert json.loads(target.read_text())["value"] == "recovered"
        lock = target.with_name(target.name + ".lock")
        assert oct(lock.stat().st_mode & 0o777) == "0o600"

        held_fd = os.open(lock, os.O_RDWR)
        try:
            fcntl.flock(held_fd, fcntl.LOCK_EX)
            started = time.monotonic()
            try:
                m.atomic_write_json(target, {"updated_iso": "2026-12-19T12:00:00+08:00", "value": "blocked", "cache_scope": scope_a})
                raise AssertionError("expected cache lock timeout")
            except RuntimeError as exc:
                assert "timed out waiting for cache lock" in str(exc)
            assert time.monotonic() - started >= 1.5
        finally:
            fcntl.flock(held_fd, fcntl.LOCK_UN)
            os.close(held_fd)
        assert json.loads(target.read_text())["value"] == "recovered"


def test_fetch_vps_ssh_parses_real_remote_output_and_rejects_bad_state():
    with tempfile.TemporaryDirectory() as td:
        m = load_module()
        fake_config = pathlib.Path(td) / "fake_ssh_config"
        fake_config.write_text("x")
        m.SSH_CONFIG = fake_config

        def parse(state, state_rc=0, conf="", mem="", svc="XUI=active\nGUARD=active"):
            output = (
                f"---STATE---\n{state}\n__STATE_RC__={state_rc}\n"
                f"---CONF---\n{conf}\n---MEM---\n{mem}\n---SVC---\n{svc}\n"
            )
            m.run_cmd = lambda *args, **kwargs: (0, output, "")
            return m.fetch_vps_ssh(190 * GIB, 200 * GIB)

        missing = parse("cat: /var/lib/gcp-egress-guard/state: No such file", state_rc=1)
        assert missing["state_ok"] is False and missing["used_bytes"] is None
        assert "state missing" in missing["state_error"]
        denied = parse("cat: /var/lib/gcp-egress-guard/state: Permission denied", state_rc=1)
        assert denied["state_ok"] is False and "permission-denied" in denied["state_error"]

        incomplete = parse("MONTH_UTC=2026-12\nUSED_BYTES=1\nWARNED=0")
        assert incomplete["state_ok"] is False and "TRIPPED" in incomplete["state_error"]
        bad_flags = parse("MONTH_UTC=2026-12\nUSED_BYTES=1\nWARNED=2\nTRIPPED=9")
        assert bad_flags["state_ok"] is False and "WARNED/TRIPPED" in bad_flags["state_error"]
        bad_limits = parse(
            "MONTH_UTC=2026-12\nUSED_BYTES=1\nWARNED=0\nTRIPPED=0",
            conf="WARN_BYTES=300\nLIMIT_BYTES=200",
        )
        assert bad_limits["state_ok"] is False and "exceeds LIMIT_BYTES" in bad_limits["state_error"]
        bad_memory = parse(
            "MONTH_UTC=2026-12\nUSED_BYTES=1\nWARNED=0\nTRIPPED=0",
            mem="Mem: not-a-number 100 50\nSwap: broken output",
        )
        assert bad_memory["state_ok"] is True
        assert bad_memory["mem_total_mb"] is None and bad_memory["mem_used_mb"] is None
        assert bad_memory["swap_total_mb"] is None and bad_memory["swap_used_mb"] is None


def test_collect_futures_timeout_cancels_retries_and_kills_grandchild():
    m = load_module()
    m.CANCEL_EVENT.clear()
    with tempfile.TemporaryDirectory() as td:
        temp = pathlib.Path(td)
        fake_config = temp / "fake_ssh_config"
        fake_config.write_text("x")
        m.SSH_CONFIG = fake_config
        pid_file = temp / "grandchild.pid"
        real_run_cmd = m.run_cmd

        def slow_ssh_command(*args, **kwargs):
            command = f"sleep 30 & echo $! > {shlex.quote(str(pid_file))}; wait"
            return real_run_cmd(["/bin/sh", "-c", command], timeout=25)

        m.run_cmd = slow_ssh_command
        pool = m.concurrent.futures.ThreadPoolExecutor(max_workers=1)
        future = pool.submit(m.fetch_vps_ssh, 190 * GIB, 200 * GIB)
        deadline = time.monotonic() + 2
        while not pid_file.exists() and time.monotonic() < deadline:
            time.sleep(0.01)
        assert pid_file.exists(), "grandchild was not spawned"
        grandchild_pid = int(pid_file.read_text().strip())
        process_group = os.getpgid(grandchild_pid)
        started = time.monotonic()
        try:
            _, failures = m.collect_futures(pool, {future: "ssh"}, timeout=0.3)
            pool.shutdown(wait=True, cancel_futures=True)
            elapsed = time.monotonic() - started
            assert elapsed < 3.0, elapsed
            assert "ssh" in failures and m.CANCEL_EVENT.is_set()
            dead = False
            for _ in range(100):
                try:
                    os.kill(grandchild_pid, 0)
                except ProcessLookupError:
                    dead = True
                    break
                time.sleep(0.02)
            assert dead, f"grandchild {grandchild_pid} survived collection timeout"
        finally:
            m.CANCEL_EVENT.set()
            m.terminate_process_group(process_group)
            pool.shutdown(wait=True, cancel_futures=True)
            m.CANCEL_EVENT.clear()


def test_process_timeout_kills_group():
    m = load_module()
    start = time.monotonic()
    try:
        m.run_cmd(["/bin/sh", "-c", "sleep 30 & wait"], timeout=0.25)
        raise AssertionError("expected timeout")
    except Exception as exc:
        assert type(exc).__name__ == "TimeoutExpired"
    elapsed = time.monotonic() - start
    assert elapsed < 3.0, elapsed


def test_unconfigured_payload_is_unknown():
    with tempfile.TemporaryDirectory() as td:
        temp = pathlib.Path(td)
        m = load_module()
        rc, p, err = run_main(m, temp / "local", "", {})
        assert rc == 0 and p, err
        assert p["vm_status"] == "UNKNOWN" and p["health_ok"] is False
        assert p["used_gib"] is None and p["est_total_gross_usd"] is None
        assert any("尚未运行 deploy.sh" in a for a in p["alerts"])


def test_custom_credit_note_config():
    with tempfile.TemporaryDirectory() as td:
        temp = pathlib.Path(td)
        m = load_module()
        rc, p, err = run_main(
            m,
            temp / "local",
            'GCP_PROJECT_ID="proj-12345"\nVM_NAME="vm"\nCREDIT_NOTE="Always Free + Synthetic Promo"\n',
            base_monkey(m, current_month(), 5.0),
        )
        assert rc == 0 and p, err
        assert p["credit_note"] == "Always Free + Synthetic Promo"
        assert p["health_ok"] is True and p["status"] == "ok", p["alerts"]


def _load_bq():
    path = REPO_ROOT / "scripts" / "billing_bq.py"
    spec = importlib.util.spec_from_file_location("billing_bq_test", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def test_bq_summary_and_ipv4_sku():
    bq = _load_bq()
    rows = [
        {
            "project_id": "proj-1",
            "service_description": "Compute Engine",
            "sku_id": "C054-7F72-A02E",
            "sku_description": "External IP Charge on a Standard VM",
            "usage_unit": "seconds",
            "pricing_unit": "hour",
            "currency": "JPY",
            "usage_amount": "360000",
            "usage_pricing_amount": "100",
            "gross_cost": "100.0",
            "free_tier_credit": "-1.0",
            "promotion_credit": "-99.0",
            "other_credit": "0.0",
            "max_usage_end_time": "2026-12-18T08:00:00Z",
            "max_export_time": "2026-12-19T10:00:00Z",
        },
        {
            "project_id": "proj-1",
            "service_description": "Compute Engine",
            "sku_id": "XXXX-1111-2222",
            "sku_description": "E2 Instance Core running in Americas",
            "usage_unit": "seconds",
            "pricing_unit": "hour",
            "currency": "JPY",
            "usage_amount": "360000",
            "usage_pricing_amount": "100",
            "gross_cost": "50.0",
            "free_tier_credit": "-50.0",
            "promotion_credit": "0.0",
            "other_credit": "0.0",
            "max_usage_end_time": "2026-12-18T08:00:00Z",
            "max_export_time": "2026-12-19T10:00:00Z",
        },
    ]
    s = bq.summarize_billing_rows(rows, project_id="proj-1")
    assert s["currency"] == "JPY"
    assert s["gross_cost"] == 150.0
    assert s["free_tier_credit"] == -51.0
    assert s["promotion_credit"] == -99.0
    assert s["net_cost"] == 0.0
    assert s["gross_cost"] + s["free_tier_credit"] + s["promotion_credit"] + s["other_credit"] == s["net_cost"]
    assert s["ipv4_billed"] is True

    # IPv4 fully free scenario (gross == 0)
    rows[0]["gross_cost"] = "0.0"
    rows[0]["free_tier_credit"] = "0.0"
    rows[0]["promotion_credit"] = "0.0"
    s_free = bq.summarize_billing_rows(rows, project_id="proj-1")
    assert s_free["ipv4_billed"] is False


def test_bq_anti_example_paid_egress_not_exempt():
    bq = _load_bq()
    rows = [
        # Account-wide Standard Tier egress: 40 GiB
        {
            "project_id": "proj-1",
            "sku_description": "Network Internet Egress from Americas to China (Standard Tier)",
            "usage_amount": str(40 * GIB),
            "usage_unit": "byte",
            "gross_cost": "0.0",
            "free_tier_credit": "0.0",
        },
        # Carrier Peering egress covered by PROMOTION (NOT FREE_TIER): 15 GiB
        {
            "project_id": "proj-1",
            "sku_description": "Network Data Transfer Out via Carrier Peering Network - Americas Based",
            "usage_amount": str(15 * GIB),
            "usage_unit": "byte",
            "gross_cost": "2.0",
            "free_tier_credit": "0.0",
        },
        # Premium Tier egress: 5 GiB
        {
            "project_id": "proj-1",
            "sku_description": "Network Internet Egress from Americas (Premium Tier)",
            "usage_amount": str(5 * GIB),
            "usage_unit": "byte",
            "gross_cost": "1.15",
            "free_tier_credit": "0.0",
        },
    ]
    std_b, other_paid_b = bq.classify_cutoff_egress_rows(rows, project_id="proj-1")
    assert std_b == 40 * GIB
    assert other_paid_b == 20 * GIB
    # Local checkpoint 65 GiB -> 65 - 40 - 20 = 5 GiB exempt (NOT 25 GiB!)
    cal = bq.compute_daily_calibration(65 * GIB, std_b, other_paid_b, 70 * GIB, 200 * GIB, max_exempt_ratio=0.15)
    assert cal["settled_exempt_bytes"] == 5 * GIB
    assert cal["shared_extra_bytes"] == 0
    assert cal["effective_used_bytes"] == 65 * GIB


def test_bq_anti_example_delay_skips_settlement():
    bq = _load_bq()
    boundary_utc = datetime(2026, 12, 14, 8, 0, 0, tzinfo=timezone.utc)  # 2026-12-14 00:00 PST
    checkpoints = {"2026-12-14": (50 * GIB, int(boundary_utc.timestamp()) + 30)}
    # Only 20h exported past boundary -> MUST skip settlement!
    cutoff, reason = bq.select_settled_cutoff(
        checkpoints,
        "2026-12",
        boundary_utc + timedelta(hours=30),
        boundary_utc + timedelta(hours=18),
        boundary_utc + timedelta(hours=20),
        60 * GIB,
    )
    assert cutoff is None and reason == "waiting_24h_settlement", (cutoff, reason)
    # 25h exported past boundary -> settles cleanly!
    cutoff2, reason2 = bq.select_settled_cutoff(
        checkpoints,
        "2026-12",
        boundary_utc + timedelta(hours=30),
        boundary_utc + timedelta(hours=24),
        boundary_utc + timedelta(hours=25),
        60 * GIB,
    )
    assert cutoff2 is not None and reason2 == "settled" and cutoff2["cutoff_date_pt"] == "2026-12-13"


def test_bq_anti_example_shared_pool_and_table_not_ready_fallback():
    bq = _load_bq()
    # Multi-VM shared pool: BQ account Standard (60 GiB) > local checkpoint (45 GiB)
    cal = bq.compute_daily_calibration(45 * GIB, 60 * GIB, 0, 50 * GIB, 200 * GIB, max_exempt_ratio=0.15)
    assert cal["settled_exempt_bytes"] == 0
    assert cal["shared_extra_bytes"] == 15 * GIB
    assert cal["effective_used_bytes"] == 65 * GIB

    # Table not ready (404) falls back seamlessly to estimated mode without degrading health_ok
    with tempfile.TemporaryDirectory() as td:
        temp = pathlib.Path(td)
        m = load_module()
        fake_bq = _load_bq()
        fake_bq.query_monthly_billing = lambda *a, **k: {
            "status": "table_not_ready",
            "table": "proj-12345.billing_export.gcp_billing_export_v1_XXXXXX_XXXXXX_XXXXXX",
            "month_pt": current_month(),
            "error": "Not found: Table",
        }
        monkey = base_monkey(m, current_month(), 5.0)
        monkey["load_billing_module"] = lambda: fake_bq
        rc, p, err = run_main(
            m,
            temp / "local",
            'GCP_PROJECT_ID="proj-12345"\nGCP_BILLING_ACCOUNT_ID="XXXXXX-XXXXXX-XXXXXX"\nVM_NAME="vm"\nBILLING_BQ_DATASET="billing_export"\n',
            monkey,
        )
        assert rc == 0 and p, err
        assert p["billing_source"] == "estimated"
        assert p["billing_status"] == "table_not_ready"
        assert p["health_ok"] is True, p["alerts"]


def test_bq_calibration_writeback_idempotent_and_shared_alert():
    with tempfile.TemporaryDirectory() as td:
        temp = pathlib.Path(td)
        m = load_module()
        fake_bq = _load_bq()
        month_pt = current_month()
        y, mo = (int(x) for x in month_pt.split("-"))
        boundary_utc = datetime(y, mo, 2, 8, 0, 0, tzinfo=timezone.utc)
        now_utc = boundary_utc + timedelta(hours=40)
        # Ensure test passes regardless of wall-clock date by injecting parse/time via checkpoint date
        cp_date = f"{month_pt}-02"
        cutoff_date = f"{month_pt}-01"
        fake_bq.query_monthly_billing = lambda *a, **k: {
            "status": "ok",
            "table": "proj-12345.billing_export.gcp_billing_export_v1_XXXXXX_XXXXXX_XXXXXX",
            "month_pt": month_pt,
            "invoice_month": month_pt.replace("-", ""),
            "currency": "JPY",
            "gross_cost": 100.0,
            "free_tier_credit": -40.0,
            "promotion_credit": -60.0,
            "other_credit": 0.0,
            "net_cost": 0.0,
            "ipv4_billed": True,
            "sku_items": [],
            "max_usage_end_time": (now_utc - timedelta(hours=1)).isoformat(),
            "max_export_time": now_utc.isoformat(),
            "synced_at": now_utc.isoformat(),
        }
        fake_bq.select_settled_cutoff = lambda *a, **k: ({
            "anchor_date_pt": cp_date,
            "cutoff_date_pt": cutoff_date,
            "boundary_utc": boundary_utc,
            "checkpoint_used_bytes": 50 * GIB,
        }, "settled")
        fake_bq.query_cutoff_egress = lambda *a, **k: {
            "status": "ok",
            "cutoff_boundary_utc": boundary_utc.strftime("%Y-%m-%dT%H:%M:%SZ"),
            "bq_standard_egress_bytes": 70 * GIB,
            "bq_other_paid_egress_bytes": 0,
        }
        writes = []
        monkey = base_monkey(m, month_pt, 60.0)
        orig_ssh = monkey["fetch_vps_ssh"]
        def ssh_with_cp(*a):
            d = orig_ssh(*a)
            d["checkpoints_month"] = month_pt
            d["daily_checkpoints"] = {cp_date: (50 * GIB, int(boundary_utc.timestamp()))}
            d["vps_calibration"] = None
            return d
        monkey["fetch_vps_ssh"] = ssh_with_cp
        monkey["load_billing_module"] = lambda: fake_bq
        monkey["write_vps_calibration"] = lambda *a: (writes.append(a) or (True, ""))
        cfg = (
            'GCP_PROJECT_ID="proj-12345"\nGCP_BILLING_ACCOUNT_ID="XXXXXX-XXXXXX-XXXXXX"\n'
            'VM_NAME="vm"\nBILLING_BQ_DATASET="billing_export"\nGUARD_CALIBRATION_MODE="daily_writeback"\n'
        )
        rc, p, err = run_main(m, temp / "local", cfg, monkey)
        assert rc == 0 and p, err
        assert p["billing_source"] == "bigquery" and p["billing_net_cost"] == 0.0
        assert p["calibration_active"] is True
        assert p["exempt_hit_gib"] == 0.0 and p["shared_extra_gib"] == 20.0
        assert p["calibrated_pool_used_gib"] == 80.0
        assert any("跨机共享" in a for a in p["alerts"])
        assert len(writes) == 1

        # Second run with identical calibration already on VPS skips writeback
        def ssh_with_existing(*a):
            d = ssh_with_cp(*a)
            d["vps_calibration"] = {
                "month_pt": month_pt,
                "cutoff_date_pt": cutoff_date,
                "checkpoint_used_bytes": 50 * GIB,
                "exempt_bytes": 0,
                "shared_extra_bytes": 20 * GIB,
            }
            return d
        monkey["fetch_vps_ssh"] = ssh_with_existing
        rc2, p2, err2 = run_main(m, temp / "local", cfg, monkey)
        assert rc2 == 0 and p2, err2
        assert len(writes) == 1, "idempotent writeback must skip unchanged calibration"


def test_billing_cache_ttl_and_sync_billing_override():
    with tempfile.TemporaryDirectory() as td:
        temp = pathlib.Path(td)
        local = temp / "local"
        cache_dir = local / "cache"
        cache_dir.mkdir(parents=True)
        month_pt = current_month()
        table = "proj-12345.billing_export.gcp_billing_export_v1_XXXXXX_XXXXXX"
        now_iso = datetime.now(timezone.utc).isoformat()
        m = load_module()
        cache_obj = {
            "schema_version": m.BILLING_CACHE_SCHEMA_VERSION,
            "status": "ok",
            "table": table,
            "month_pt": month_pt,
            "invoice_month": month_pt.replace("-", ""),
            "currency": "JPY",
            "gross_cost": 120.0,
            "free_tier_credit": -20.0,
            "promotion_credit": -100.0,
            "other_credit": 0.0,
            "net_cost": 0.0,
            "ipv4_billed": True,
            "sku_items": [],
            "max_usage_end_time": now_iso,
            "max_export_time": now_iso,
            "synced_at": now_iso,
            "cutoff_cache": {},
        }
        (cache_dir / "billing_cache.json").write_text(json.dumps(cache_obj))
        now_dt = datetime.now(timezone.utc)
        assert m.billing_cache_is_fresh({k: v for k, v in cache_obj.items() if k != "schema_version"}, table, month_pt, 60, now_dt) is False
        assert m.billing_cache_is_fresh(dict(cache_obj, schema_version=1), table, month_pt, 60, now_dt) is False
        calls = []
        fake_bq = _load_bq()
        fake_bq.resolve_billing_table = lambda *a, **k: table
        def fake_query(*a, **k):
            calls.append("query")
            return {
                "status": "ok",
                "table": table,
                "month_pt": month_pt,
                "invoice_month": month_pt.replace("-", ""),
                "currency": "JPY",
                "gross_cost": 200.0,
                "free_tier_credit": -50.0,
                "promotion_credit": -150.0,
                "other_credit": 0.0,
                "net_cost": 0.0,
                "ipv4_billed": True,
                "sku_items": [],
                "max_usage_end_time": now_iso,
                "max_export_time": now_iso,
                "synced_at": now_iso,
            }
        fake_bq.query_monthly_billing = fake_query
        monkey = base_monkey(m, month_pt, 5.0)
        monkey["load_billing_module"] = lambda: fake_bq
        cfg = (
            'GCP_PROJECT_ID="proj-12345"\nGCP_BILLING_ACCOUNT_ID="XXXXXX-XXXXXX-XXXXXX"\n'
            f'VM_NAME="vm"\nBILLING_BQ_TABLE="{table}"\nBILLING_SYNC_INTERVAL_MINUTES="60"\n'
        )
        # Normal poll hits fresh cache (no BQ call)
        rc, p, err = run_main(m, local, cfg, monkey)
        assert rc == 0 and p and p["billing_gross_cost"] == 120.0, err
        assert calls == [], f"expected cache hit, got calls={calls}"

        # --sync-billing forces live query
        config_file = local.parent / "prod.env"
        config_file.write_text(cfg)
        argv = sys.argv
        sys.argv = ["collect_status.py", "--config", str(config_file), "--local-dir", str(local), "--sync-billing"]
        out = io.StringIO()
        try:
            with contextlib.redirect_stdout(out):
                rc2 = m.main()
        finally:
            sys.argv = argv
        p2 = json.loads(out.getvalue())
        assert rc2 == 0 and p2["billing_gross_cost"] == 200.0
        assert len(calls) == 1, f"expected forced BQ call, got {calls}"
        persisted = json.loads((cache_dir / "billing_cache.json").read_text())
        assert persisted.get("schema_version") == m.BILLING_CACHE_SCHEMA_VERSION

        # Legacy cache without schema_version triggers immediate refresh even within TTL
        stale_obj = dict(persisted)
        stale_obj.pop("schema_version", None)
        stale_obj["gross_cost"] = 123.0
        (cache_dir / "billing_cache.json").write_text(json.dumps(stale_obj))
        rc3, p3, err3 = run_main(m, local, cfg, monkey)
        assert rc3 == 0 and p3 and p3["billing_gross_cost"] == 200.0, err3
        assert len(calls) == 2, f"expected stale schema refresh, got {calls}"


def test_non_midnight_checkpoint_skipped():
    bq = _load_bq()
    boundary_utc = datetime(2026, 12, 14, 8, 0, 0, tzinfo=timezone.utc)  # 2026-12-14 00:00 PST
    # Captured 15 min (900s) after PT midnight -> exceeds 600s tolerance -> must skip
    checkpoints = {"2026-12-14": (50 * GIB, int(boundary_utc.timestamp()) + 900)}
    cutoff, reason = bq.select_settled_cutoff(
        checkpoints,
        "2026-12",
        boundary_utc + timedelta(hours=36),
        boundary_utc + timedelta(hours=30),
        boundary_utc + timedelta(hours=30),
        60 * GIB,
    )
    assert cutoff is None and reason == "no_midnight_checkpoint", (cutoff, reason)


def test_bq_real_gcp_formats_and_free_tier_discount_skus():
    bq = _load_bq()
    dt_utc = bq.parse_rfc3339("2026-12-25 23:00:00 UTC")
    assert dt_utc == datetime(2026, 12, 25, 23, 0, 0, tzinfo=timezone.utc), dt_utc
    dt_short_p = bq.parse_rfc3339("2026-12-25 23:00:00.123456+00")
    assert dt_short_p == datetime(2026, 12, 25, 23, 0, 0, 123456, tzinfo=timezone.utc), dt_short_p
    dt_short_m = bq.parse_rfc3339("2026-12-25 15:00:00-08")
    assert dt_short_m == datetime(2026, 12, 25, 23, 0, 0, tzinfo=timezone.utc), dt_short_m

    assert bq.classify_sku_tag("Compute Engine", "4986-FDE4-A69A", "Network Standard Data Transfer Out to Internet from Oregon") == "standard_egress"
    assert bq.classify_sku_tag("Compute Engine", "1A6E-670D-4ED3", "Network Standard Internet Data Transfer In to Oregon") == "ingress"
    assert bq.classify_sku_tag("Compute Engine", "DE9E-AFBC-A15A", "Network Inter Zone Data Transfer Out") == "internal_transfer"
    std_b, other_b = bq.classify_cutoff_egress_rows([
        {
            "project_id": "proj-1",
            "sku_description": "Network Standard Data Transfer Out to Internet from Oregon",
            "usage_amount": str(30 * GIB),
            "usage_unit": "bytes",
            "gross_cost": "0.0",
            "free_tier_credit": "0.0",
        },
        {
            "project_id": "proj-1",
            "sku_description": "Network Standard Internet Data Transfer In to Oregon",
            "usage_amount": str(40 * GIB),
            "usage_unit": "bytes",
            "gross_cost": "0.0",
            "free_tier_credit": "0.0",
        },
        {
            "project_id": "proj-1",
            "sku_description": "Network Data Transfer Out via Carrier Peering Network - Americas Based",
            "usage_amount": str(1 * GIB),
            "usage_unit": "bytes",
            "gross_cost": "1.21",
            "free_tier_credit": "0.0",
        },
    ], project_id="proj-1")
    assert std_b == 30 * GIB and other_b == 1 * GIB, (std_b, other_b)

    summary = bq.summarize_billing_rows([
        {
            "project_id": "proj-1",
            "service_description": "Compute Engine",
            "sku_id": "168E-35F8-9C79",
            "sku_description": "E2 Instance Core running free tier discount",
            "currency": "JPY",
            "gross_cost": "-138.49",
            "free_tier_credit": "0.0",
            "promotion_credit": "0.0",
            "other_credit": "0.0",
            "max_usage_end_time": "2026-12-25 23:00:00 UTC",
            "max_export_time": "2026-12-25 23:30:00+00",
        },
        {
            "project_id": "proj-1",
            "service_description": "Compute Engine",
            "sku_id": "CF4E-A0C7-E3BF",
            "sku_description": "E2 Instance Core running in Americas",
            "currency": "JPY",
            "gross_cost": "138.49",
            "free_tier_credit": "0.0",
            "promotion_credit": "-0.75",
            "other_credit": "0.0",
        },
        {
            "project_id": "proj-1",
            "service_description": "Compute Engine",
            "sku_id": "2E72-F977-86B9",
            "sku_description": "E2 Instance Ram running with free tier discount",
            "currency": "JPY",
            "gross_cost": "-74.25",
            "free_tier_credit": "0.0",
            "promotion_credit": "0.0",
            "other_credit": "0.0",
        },
        {
            "project_id": "proj-1",
            "service_description": "Compute Engine",
            "sku_id": "F449-33EC-A5EF",
            "sku_description": "E2 Instance Ram running in Americas",
            "currency": "JPY",
            "gross_cost": "74.25",
            "free_tier_credit": "0.0",
            "promotion_credit": "-0.40",
            "other_credit": "0.0",
        },
        {
            "project_id": "proj-1",
            "service_description": "Compute Engine",
            "sku_id": "984A-1F27-2D1F",
            "sku_description": "Network Data Transfer Out via Carrier Peering Network - Americas Based",
            "currency": "JPY",
            "gross_cost": "1.21",
            "free_tier_credit": "0.0",
            "promotion_credit": "-0.06",
            "other_credit": "0.0",
        },
    ], project_id="proj-1")
    assert round(summary["gross_cost"], 2) == 213.95, summary["gross_cost"]
    assert round(summary["free_tier_credit"], 2) == -212.74, summary["free_tier_credit"]
    assert round(summary["promotion_credit"], 2) == -1.21, summary["promotion_credit"]
    assert round(summary["net_cost"], 2) == 0.0, summary["net_cost"]
    assert round(summary["gross_cost"] + summary["free_tier_credit"] + summary["promotion_credit"] + summary["other_credit"], 6) == summary["net_cost"]
    assert summary["max_usage_end_time"] == "2026-12-25T23:00:00+00:00"
    assert summary["max_export_time"] == "2026-12-25T23:30:00+00:00"


def test_credit_balance_anchor_and_bq_deduction():
    bq = _load_bq()
    dt_date = bq.parse_baseline_as_of("2026-12-20")
    assert dt_date is not None and dt_date.tzinfo == timezone.utc
    dt_iso = bq.parse_baseline_as_of("2026-12-20T01:30:00Z")
    assert dt_iso == datetime(2026, 12, 20, 1, 30, 0, tzinfo=timezone.utc)
    assert bq.parse_baseline_as_of("not-a-date") is None

    calc = bq.compute_credit_balance(500.00, -12.3456)
    assert calc == {"baseline": 500.0, "consumed_since": 12.35, "remaining": 487.65}, calc
    calc_floor = bq.compute_credit_balance(5.0, -20.0)
    assert calc_floor["remaining"] == 0.0 and calc_floor["consumed_since"] == 20.0

    # Unconfigured default
    with tempfile.TemporaryDirectory() as td:
        m = load_module()
        rc, p, err = run_main(m, pathlib.Path(td) / "local", 'GCP_PROJECT_ID="proj-12345"\nVM_NAME="vm"\n', base_monkey(m, current_month(), 5.0))
        assert rc == 0 and p, err
        assert p["credit_balance_configured"] is False
        assert p["credit_balance_mode"] == "unconfigured"
        assert p["credit_balance_remaining"] is None

    # Baseline-only fallback when BigQuery is not configured
    with tempfile.TemporaryDirectory() as td:
        m = load_module()
        cfg = (
            'GCP_PROJECT_ID="proj-12345"\nVM_NAME="vm"\n'
            'CREDIT_BALANCE_BASELINE="250.50"\nCREDIT_BALANCE_CURRENCY="JPY"\n'
            'CREDIT_BALANCE_AS_OF="2026-12-20T00:00:00Z"\n'
        )
        rc, p, err = run_main(m, pathlib.Path(td) / "local", cfg, base_monkey(m, current_month(), 5.0))
        assert rc == 0 and p, err
        assert p["credit_balance_configured"] is True
        assert p["credit_balance_mode"] == "baseline_only"
        assert p["credit_balance_currency"] == "JPY"
        assert p["credit_balance_remaining"] == 250.5
        assert p["credit_balance_consumed_since"] == 0.0

    # Live BQ auto-deduction mode
    with tempfile.TemporaryDirectory() as td:
        m = load_module()
        fake_bq = _load_bq()
        month_pt = current_month()
        now_iso = datetime.now(timezone.utc).isoformat()
        fake_bq.query_monthly_billing = lambda *a, **k: {
            "status": "ok",
            "table": "proj-12345.billing_export.gcp_billing_export_v1_XXXXXX_XXXXXX",
            "month_pt": month_pt,
            "invoice_month": month_pt.replace("-", ""),
            "currency": "JPY",
            "gross_cost": 100.0,
            "free_tier_credit": -50.0,
            "promotion_credit": -50.0,
            "other_credit": 0.0,
            "net_cost": 0.0,
            "ipv4_billed": False,
            "sku_items": [],
            "max_usage_end_time": now_iso,
            "max_export_time": now_iso,
            "synced_at": now_iso,
        }
        fake_bq.query_promotion_credits_since = lambda *a, **k: {
            "status": "ok",
            "since_utc": "2026-12-20T00:00:00Z",
            "by_currency": {"JPY": -42.25},
            "total_promo_amount": -42.25,
        }
        monkey = base_monkey(m, month_pt, 5.0)
        monkey["load_billing_module"] = lambda: fake_bq
        cfg = (
            'GCP_PROJECT_ID="proj-12345"\nGCP_BILLING_ACCOUNT_ID="XXXXXX-XXXXXX-XXXXXX"\nVM_NAME="vm"\n'
            'BILLING_BQ_DATASET="billing_export"\n'
            'CREDIT_BALANCE_BASELINE="300.00"\nCREDIT_BALANCE_CURRENCY="JPY"\n'
            'CREDIT_BALANCE_AS_OF="2026-12-20T00:00:00Z"\n'
        )
        rc, p, err = run_main(m, pathlib.Path(td) / "local", cfg, monkey)
        assert rc == 0 and p, err
        assert p["credit_balance_configured"] is True
        assert p["credit_balance_mode"] == "bq_live"
        assert p["credit_balance_consumed_since"] == 42.25
        assert p["credit_balance_remaining"] == 257.75


def test_traffic_history_24h_7d_30d_merge_and_fallback():
    bq = _load_bq()
    m = load_module()
    with tempfile.TemporaryDirectory() as td:
        fake_cfg = pathlib.Path(td) / "ssh_config"
        fake_cfg.write_text("x")
        m.SSH_CONFIG = fake_cfg
        output = (
            "---STATE---\nMONTH_PT=2026-12\nUSED_BYTES=5368709120\nWARNED=0\nTRIPPED=0\n__STATE_RC__=0\n"
            "---CONF---\n---CHECKPOINTS---\nMONTH_PT=2026-12\n2026-12-24=1073741824:1798099200\n2026-12-25=3221225472:1798185600\n"
            "---CALIBRATION---\n"
            "---HISTORY---\nH:2026-12-26T10=1073741824\nH:bad=999\nD:2026-12-26=2147483648\n"
            "---MEM---\n---SVC---\nXUI=active\nGUARD=active\n"
        )
        m.run_cmd = lambda *a, **k: (0, output, "")
        parsed = m.fetch_vps_ssh(190 * GIB, 200 * GIB)
        assert parsed["vps_hourly_utc"] == {"2026-12-26T10": 1 * GIB}, parsed["vps_hourly_utc"]
        assert parsed["vps_daily_utc"] == {"2026-12-26": 2 * GIB}, parsed["vps_daily_utc"]

    # Hybrid VPS live + BigQuery backfill (UTC+8 local time)
    cst = timezone(timedelta(hours=8))
    now_local = datetime(2026, 12, 26, 22, 30, 0, tzinfo=cst)
    # 2026-12-26T13Z == 21:00 CST, 2026-12-26T14Z == 22:00 CST
    hist = bq.build_traffic_history(
        now_local,
        vps_hourly_utc={"2026-12-26T13": 2 * GIB, "2026-12-26T14": 1 * GIB},
        vps_daily_utc={"2026-12-26": 5 * GIB},
        bq_egress_buckets=[
            # Covers 2026-12-26 18:00-20:00 CST (2 hours, split 0.5 GiB each)
            {"start": "2026-12-26T10:00:00Z", "end": "2026-12-26T12:00:00Z", "bytes": 1 * GIB},
            # Overlaps 21:00 CST where VPS live says 2.0 GiB -> VPS must win without double count!
            {"start": "2026-12-26T13:00:00Z", "end": "2026-12-26T14:00:00Z", "bytes": 1 * GIB},
            # Earlier day (Dec 24)
            {"start": "2026-12-24T00:00:00Z", "end": "2026-12-24T02:00:00Z", "bytes": 6 * GIB},
        ],
    )
    assert len(hist["hourly_24h"]) == 24
    assert len(hist["daily_7d"]) == 7
    assert len(hist["daily_30d"]) == 30
    assert hist["source_24h"] == "vps_and_bq", hist["source_24h"]
    assert hist["source_daily"] == "bq_and_live", hist["source_daily"]
    h_map = {p["key"]: p["gib"] for p in hist["hourly_24h"]}
    assert h_map["2026-12-26T18"] == 0.5 and h_map["2026-12-26T19"] == 0.5, h_map
    assert h_map["2026-12-26T21"] == 2.0, "VPS live must win over BQ without double-counting"
    assert h_map["2026-12-26T22"] == 1.0
    d_map = {p["key"]: p["gib"] for p in hist["daily_30d"]}
    assert d_map["2026-12-24"] == 6.0
    assert d_map["2026-12-26"] == 5.0, "today must use max(BQ today, VPS today)"

    # Zero-BQ fallback using daily_checkpoints diffs
    hist_cp = bq.build_traffic_history(
        now_local,
        vps_hourly_utc={},
        vps_daily_utc={},
        daily_checkpoints_pt={"2026-12-24": (1 * GIB, None), "2026-12-25": (4 * GIB, None)},
        live_used_bytes=6 * GIB,
        checkpoints_month_pt="2026-12",
        current_month_pt="2026-12",
        bq_egress_buckets=[],
    )
    assert hist_cp["source_daily"] == "checkpoints", hist_cp["source_daily"]
    cp_map = {p["key"]: p["gib"] for p in hist_cp["daily_7d"]}
    assert cp_map["2026-12-24"] == 3.0 and cp_map["2026-12-26"] == 2.0, cp_map


def main() -> int:
    tests = [v for k, v in sorted(globals().items()) if k.startswith("test_") and callable(v)]
    failed = 0
    for test in tests:
        try:
            test()
        except Exception as exc:
            failed += 1
            print(f"FAIL {test.__name__}: {exc}")
        else:
            print(f"PASS {test.__name__}")
    print(f"SUMMARY total={len(tests)} failed={failed}")
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())

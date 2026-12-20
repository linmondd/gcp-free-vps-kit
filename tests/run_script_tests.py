#!/usr/bin/env python3
"""Isolated behavior tests for kit shell scripts; no GCP/VPS access."""
from __future__ import annotations

import json
import os
import pathlib
import stat
import subprocess
import tempfile

REPO = pathlib.Path(__file__).resolve().parents[1]
SCRIPTS = REPO / "scripts"
SYSTEM_PATH = "/usr/bin:/bin:/usr/sbin:/sbin"


def write_exec(path: pathlib.Path, text: str) -> None:
    path.write_text(text)
    path.chmod(path.stat().st_mode | stat.S_IXUSR)


def run_script(name: str, args: list[str], env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    full_env = {"PATH": SYSTEM_PATH, "HOME": os.environ.get("HOME", "/tmp")}
    if env:
        full_env.update(env)
    return subprocess.run([str(SCRIPTS / name), *args], env=full_env, text=True, capture_output=True, timeout=30)


def make_config(tmp: pathlib.Path) -> tuple[pathlib.Path, pathlib.Path]:
    config = tmp / "prod.env"
    local = tmp / "local"
    local.mkdir()
    config.write_text(
        'GCP_PROJECT_ID="synthetic-proj-123"\n'
        'GCP_ZONE="us-west1-b"\n'
        'GCP_REGION="us-west1"\n'
        'VM_NAME="synthetic-vm"\n'
        'STATIC_IP_MODE="ephemeral"\n'
    )
    return config, local


def make_gcloud(tmp: pathlib.Path) -> tuple[pathlib.Path, pathlib.Path]:
    bin_dir = tmp / "bin"
    bin_dir.mkdir()
    log = tmp / "gcloud.log"
    write_exec(
        bin_dir / "gcloud",
        """#!/usr/bin/python3
import json, os, pathlib, sys
args=sys.argv[1:]
root=pathlib.Path(os.environ['MOCK_ROOT'])
with (root/'gcloud.log').open('a') as f: f.write(' '.join(args)+'\\n')
scenario=json.loads((root/'scenario.json').read_text())
if args[:2]==['compute','instances'] and 'describe' in args:
    print(scenario.get('describe_err',''), file=sys.stderr, end='')
    raise SystemExit(int(scenario.get('describe_rc',0)))
if args[:2]==['compute','addresses'] and 'list' in args:
    print(json.dumps(scenario.get('addresses',[])))
    raise SystemExit(0)
if args[:2]==['compute','firewall-rules'] and 'describe' in args:
    fw=args[3]
    if fw in scenario.get('firewalls',[]): raise SystemExit(0)
    print(f'ERROR: ({fw}) NOT_FOUND', file=sys.stderr)
    raise SystemExit(1)
if 'delete' in args:
    raise SystemExit(0)
if args[:2]==['compute','instances'] and 'list' in args:
    raise SystemExit(0)
if args[:2]==['compute','addresses'] and 'list' in args:
    raise SystemExit(0)
if args[:2]==['compute','disks'] or args[:2]==['compute','snapshots']:
    raise SystemExit(0)
raise SystemExit(0)
""",
    )
    return bin_dir, log


def test_generate_refresh() -> None:
    with tempfile.TemporaryDirectory(prefix="kit-qr-") as td:
        tmp = pathlib.Path(td)
        config, local = make_config(tmp)
        bin_dir, log = make_gcloud(tmp)
        (tmp / "scenario.json").write_text(json.dumps({}))
        cred = local / "credentials.txt"
        old_uri = "vless" + "://XXXXXX@[2001:db8::1]:443?encryption=none&security=reality&sni=aws.amazon.com#node"
        cred.write_text(f"CURRENT_IP=2001:db8::1\nSHADOWROCKET_URI={old_uri}\nPANEL_PORT=20530\n")
        mock = bin_dir / "gcloud"
        mock.write_text(mock.read_text().replace("if args[:2]==['compute','instances'] and 'describe' in args:\n    print(scenario.get('describe_err',''), file=sys.stderr, end='')\n    raise SystemExit(int(scenario.get('describe_rc',0)))", "if args[:2]==['compute','instances'] and 'describe' in args:\n    if os.environ.get('MOCK_WARN','0')=='1': print('WARNING: synthetic gcloud notice', file=sys.stderr)\n    print(os.environ.get('MOCK_IP','203.0.113.9'))\n    raise SystemExit(0)"))
        env = {"PATH": f"{bin_dir}:{SYSTEM_PATH}", "MOCK_ROOT": str(tmp), "MOCK_IP": "203.0.113.9", "MOCK_WARN": "1"}
        r = run_script("generate_qr.sh", ["--config", str(config), "--local-dir", str(local), "--refresh-ip", "--uri", "vless" + "://XXXXXX@203.0.113.9:443?x=1", "--out", str(tmp / "x.png"), "--no-terminal"], env)
        assert r.returncode == 0, r.stderr
        body = cred.read_text()
        assert "CURRENT_IP=203.0.113.9" in body and "@203.0.113.9:443?" in body, body
        assert "[2001:db8::1]" not in body
        assert oct(cred.stat().st_mode & 0o777) == "0o600"
        assert not list(local.glob(".cred.*"))
        (tmp / "scenario.json").write_text(json.dumps({}))
        env["MOCK_IP"] = "2001:db8::2"
        r = run_script("generate_qr.sh", ["--config", str(config), "--local-dir", str(local), "--refresh-ip", "--uri", "vless" + "://XXXXXX@[2001:db8::2]:443?x=1", "--out", str(tmp / "x.png"), "--no-terminal"], env)
        assert r.returncode == 0, r.stderr
        body = cred.read_text()
        assert ("vless" + "://XXXXXX@[2001:db8::2]:443?") in body, body
        cred.write_text("CURRENT_IP=198.51.100.1\nSHADOWROCKET_URI=" + "vless" + "://XXXXXX@198.51.100.1:443\n")
        env.pop("MOCK_WARN", None)
        env["MOCK_IP"] = "203.0.113.7"
        r = run_script("generate_qr.sh", ["--config", str(config), "--local-dir", str(local), "--refresh-ip", "--uri", "vless" + "://XXXXXX@203.0.113.7:443", "--out", str(tmp / "x.png"), "--no-terminal"], env)
        assert r.returncode == 0, r.stderr
        assert ("SHADOWROCKET_URI=" + "vless" + "://XXXXXX@203.0.113.7:443\n") in cred.read_text(), cred.read_text()
        bad = local / "bad.txt"
        bad.write_text("CURRENT_IP=1.2.3.4\n")
        r = run_script("generate_qr.sh", ["--config", str(config), "--cred", str(bad), "--refresh-ip", "--out", str(tmp / "x.png"), "--no-terminal"], env)
        assert r.returncode != 0 and "missing required line" in r.stderr, (r.returncode, r.stderr)
        r = run_script("generate_qr.sh", ["--config", str(config), "--local-dir", str(local), "--uri", "https://bad", "--out", str(tmp / "x.png"), "--no-terminal"], env)
        assert r.returncode != 0 and "vless://" in r.stderr


def test_generate_credentials_uri() -> None:
    with tempfile.TemporaryDirectory(prefix="kit-qr-credentials-") as td:
        tmp = pathlib.Path(td)
        config, local = make_config(tmp)
        cred = local / "credentials.txt"
        valid_uri = "vless" + "://XXXXXX@192.0.2.10:443?encryption=none#synthetic"
        cred.write_text(f"CURRENT_IP=192.0.2.10\nSHADOWROCKET_URI={valid_uri}\n")
        args = ["--config", str(config), "--local-dir", str(local), "--out", str(tmp / "x.png"), "--no-terminal"]

        r = run_script("generate_qr.sh", args)
        assert r.returncode == 0, (r.returncode, r.stdout, r.stderr)
        assert valid_uri in r.stdout, r.stdout

        for label, body, inherited_uri in (
            ("missing", "CURRENT_IP=192.0.2.10\n", None),
            ("empty", "CURRENT_IP=192.0.2.10\nSHADOWROCKET_URI=\n", None),
            ("missing with inherited value", "CURRENT_IP=192.0.2.10\n", valid_uri),
            ("empty with inherited value", "CURRENT_IP=192.0.2.10\nSHADOWROCKET_URI=\n", valid_uri),
        ):
            cred.write_text(body)
            env = {} if inherited_uri is None else {"SHADOWROCKET_URI": inherited_uri}
            r = run_script("generate_qr.sh", args, env)
            assert r.returncode != 0, f"{label}: unexpected status 0; stdout={r.stdout!r} stderr={r.stderr!r}"
            assert "SHADOWROCKET_URI is empty" in r.stderr, (label, r.stderr)


def test_generate_refresh_rejects_invalid_userinfo() -> None:
    with tempfile.TemporaryDirectory(prefix="kit-qr-userinfo-") as td:
        tmp = pathlib.Path(td)
        config, local = make_config(tmp)
        bin_dir, _ = make_gcloud(tmp)
        (tmp / "scenario.json").write_text(json.dumps({}))
        mock = bin_dir / "gcloud"
        mock.write_text(mock.read_text().replace("if args[:2]==['compute','instances'] and 'describe' in args:\n    print(scenario.get('describe_err',''), file=sys.stderr, end='')\n    raise SystemExit(int(scenario.get('describe_rc',0)))", "if args[:2]==['compute','instances'] and 'describe' in args:\n    print(os.environ.get('MOCK_IP','203.0.113.9'))\n    raise SystemExit(0)"))
        env = {"PATH": f"{bin_dir}:{SYSTEM_PATH}", "MOCK_ROOT": str(tmp), "MOCK_IP": "203.0.113.20"}
        cred = local / "credentials.txt"

        for malformed_uri in ("vless" + "://1.2.3.4:443", "vless" + "://@1.2.3.4:443"):
            original = f"CURRENT_IP=1.2.3.4\r\nSHADOWROCKET_URI={malformed_uri}\r\nPANEL_PORT=20530\r\n".encode()
            cred.write_bytes(original)
            r = run_script("generate_qr.sh", ["--config", str(config), "--local-dir", str(local), "--refresh-ip", "--out", str(tmp / "x.png"), "--no-terminal"], env)
            assert r.returncode != 0, (malformed_uri, r.stdout, r.stderr)
            assert "VLESS URI must include userinfo@host" in r.stderr, (malformed_uri, r.stderr)
            assert cred.read_bytes() == original, (malformed_uri, cred.read_bytes())
            assert not list(local.glob(".cred.*"))


def test_check_status() -> None:
    with tempfile.TemporaryDirectory(prefix="kit-status-") as td:
        tmp = pathlib.Path(td)
        config, local = make_config(tmp)
        bin_dir = tmp / "bin"
        bin_dir.mkdir()
        write_exec(bin_dir / "python3", """#!/bin/bash
if [[ "${1:-}" == */collect_status.py ]]; then
  /bin/cat "$MOCK_STATUS_JSON"
else
  exec /usr/bin/python3 "$@"
fi
""")
        payload = {
            "updated_at": "2026-12-19T03:00:00Z", "project_id": "synthetic-proj-123", "zone": "us-west1-b", "instance_name": "synthetic-vm",
            "vm_status": "RUNNING", "health_ok": True, "alerts": [], "errors": [], "external_ip": "203.0.113.9",
            "static_ip_count": 1, "unused_static_ip_count": 1, "machine_type": "e2-micro", "provisioning_model": "STANDARD",
            "disk_size_gb": 30, "disk_type": "pd-standard", "snapshot_count": 0, "network_tier": "STANDARD",
            "used_gib": 1.25, "warn_gib": 190, "limit_gib": 200, "days_until_utc_reset": 10,
            "ssh_ok": True, "state_ok": True, "xui_active": True, "guard_active": True,
            "est_ip_usd_full_month": 3.65, "est_unused_ip_usd_full_month": 7.3, "overage_usd": 0.0, "est_total_gross_usd": 10.95,
        }
        status_file = tmp / "status.json"
        env = {"PATH": f"{bin_dir}:{SYSTEM_PATH}", "MOCK_STATUS_JSON": str(status_file)}
        status_file.write_text(json.dumps(payload))
        r = run_script("check_status.sh", ["--config", str(config), "--local-dir", str(local)], env)
        assert r.returncode == 0, r.stderr
        assert "unused IP ~$7.30/mo" in r.stdout and "--local-dir" not in r.stdout, r.stdout
        est_gross_line = next(line for line in r.stdout.splitlines() if line.startswith("Est. Gross"))
        total_segment = est_gross_line.split("; ")[-1]
        assert total_segment.startswith("MTD so far ~$10.95"), total_segment
        assert "/mo" not in total_segment, total_segment
        r = run_script("check_status.sh", ["--config", str(config), "--local-dir", str(local)], env)
        payload["alerts"] = ["demo alert"]
        status_file.write_text(json.dumps(payload))
        r = run_script("check_status.sh", ["--config", str(config), "--local-dir", str(local)], env)
        assert r.returncode == 2 and "ATTENTION REQUIRED" in r.stdout, (r.returncode, r.stdout, r.stderr)
        payload["alerts"] = []
        payload["errors"] = ["demo error"]
        status_file.write_text(json.dumps(payload))
        r = run_script("check_status.sh", ["--config", str(config), "--local-dir", str(local)], env)
        assert r.returncode == 2 and "demo error" in r.stdout, (r.returncode, r.stdout, r.stderr)
        payload["errors"] = []
        payload["health_ok"] = False
        status_file.write_text(json.dumps(payload))
        r = run_script("check_status.sh", ["--config", str(config), "--local-dir", str(local)], env)
        assert r.returncode == 2 and "ATTENTION REQUIRED" in r.stdout, (r.returncode, r.stdout, r.stderr)
        status_file.write_text("{}")
        r = run_script("check_status.sh", ["--config", str(config), "--local-dir", str(local)], env)
        assert r.returncode == 1 and "empty status JSON" in r.stderr, (r.returncode, r.stderr)
        r = run_script("check_status.sh", ["--config", str(tmp / "missing.env"), "--local-dir", str(local)], env)
        assert r.returncode != 0


def test_teardown() -> None:
    with tempfile.TemporaryDirectory(prefix="kit-teardown-") as td:
        tmp = pathlib.Path(td)
        config, local = make_config(tmp)
        bin_dir, log = make_gcloud(tmp)
        base_addr = [
            {"name": "synthetic-vm-static-ip", "addressType": "EXTERNAL", "region": "projects/p/regions/us-west1", "users": ["https://www.googleapis.com/compute/v1/projects/p/zones/us-west1-b/instances/synthetic-vm"]},
            {"name": "other-vm-static-ip", "addressType": "EXTERNAL", "region": "projects/p/regions/us-west1", "users": ["https://www.googleapis.com/compute/v1/projects/p/zones/us-west1-b/instances/other-vm"]},
            {"name": "same-name-other-zone", "addressType": "EXTERNAL", "region": "projects/p/regions/us-west1", "users": ["https://www.googleapis.com/compute/v1/projects/p/zones/us-west1-a/instances/synthetic-vm"]},
            {"name": "attached-other-region", "addressType": "EXTERNAL", "region": "projects/p/regions/us-central1", "users": ["https://www.googleapis.com/compute/v1/projects/p/zones/us-west1-b/instances/synthetic-vm"]},
            {"name": "internal-addr", "addressType": "INTERNAL", "region": "projects/p/regions/us-west1", "users": ["https://www.googleapis.com/compute/v1/projects/p/zones/us-west1-b/instances/synthetic-vm"]},
            {"name": "missing-type-addr", "region": "projects/p/regions/us-west1", "users": ["https://www.googleapis.com/compute/v1/projects/p/zones/us-west1-b/instances/synthetic-vm"]},
        ]
        scenario = {"describe_rc": 0, "addresses": base_addr, "firewalls": ["allow-proxy-443", "allow-ssh-from-iap"]}
        (tmp / "scenario.json").write_text(json.dumps(scenario))
        env = {"PATH": f"{bin_dir}:{SYSTEM_PATH}", "MOCK_ROOT": str(tmp)}
        r = run_script("teardown.sh", ["--config", str(config), "--local-dir", str(local), "--yes"], env)
        assert r.returncode == 0, r.stderr
        calls = log.read_text()
        assert "instances delete synthetic-vm --zone=us-west1-b" in calls, calls
        assert calls.count("addresses delete synthetic-vm-static-ip --region=us-west1") == 1, calls
        assert "addresses delete other-vm-static-ip" not in calls, calls
        assert "addresses delete same-name-other-zone" not in calls and "addresses delete attached-other-region" not in calls and "internal-addr" not in calls and "missing-type-addr" not in calls, calls
        assert "firewall-rules delete" not in calls, calls
        assert "IAM service accounts" in r.stdout and "local" in r.stdout

        log.unlink()
        scenario["describe_rc"] = 1
        scenario["describe_err"] = "ERROR: (gcloud.compute.instances.describe) The resource 'projects/p/zones/us-west1-b/instances/synthetic-vm' was not found"
        (tmp / "scenario.json").write_text(json.dumps(scenario))
        r = run_script("teardown.sh", ["--config", str(config), "--local-dir", str(local), "--yes"], env)
        assert r.returncode == 0 and "continuing with associated resource cleanup" in r.stdout, (r.returncode, r.stderr)
        assert "addresses delete synthetic-vm-static-ip" in log.read_text()

        log.unlink()
        scenario["describe_err"] = "ERROR: (gcloud.compute.instances.describe) The resource 'projects/p/zones/us-west1-b/instances/other-vm' was not found"
        (tmp / "scenario.json").write_text(json.dumps(scenario))
        r = run_script("teardown.sh", ["--config", str(config), "--local-dir", str(local), "--yes"], env)
        assert r.returncode != 0 and "refusing to continue" in r.stderr, (r.returncode, r.stdout, r.stderr)
        assert "delete" not in log.read_text()
        assert "addresses delete other-vm-static-ip" not in log.read_text()

        log.unlink()
        scenario["describe_rc"] = 1
        scenario["describe_err"] = "ERROR: PERMISSION_DENIED"
        (tmp / "scenario.json").write_text(json.dumps(scenario))
        r = run_script("teardown.sh", ["--config", str(config), "--local-dir", str(local), "--yes"], env)
        assert r.returncode != 0 and "refusing to continue" in r.stderr
        assert "delete" not in log.read_text()

        log.unlink()
        scenario.update({"describe_rc": 0, "describe_err": ""})
        (tmp / "scenario.json").write_text(json.dumps(scenario))
        r = run_script("teardown.sh", ["--config", str(config), "--local-dir", str(local), "--yes", "--delete-firewall"], env)
        assert r.returncode == 0, r.stderr
        calls = log.read_text()
        assert "firewall-rules delete allow-proxy-443" in calls and "firewall-rules delete allow-ssh-from-iap" in calls, calls


def test_open_panel_tunnel() -> None:
    with tempfile.TemporaryDirectory(prefix="kit-panel-") as td:
        tmp = pathlib.Path(td)
        config, local = make_config(tmp)
        (local / "credentials.txt").write_text(
            "PANEL_PORT=20530\n"
            "PANEL_USER=synthetic-admin\n"
            "PANEL_LOCAL_TUNNEL_URL=http://127.0.0.1:20530\n"
        )
        (local / "ssh_config").write_text("Host gcp-free-vps\n  HostName 192.0.2.1\n")
        bin_dir = tmp / "bin"
        bin_dir.mkdir()
        log = tmp / "ssh.log"
        write_exec(
            bin_dir / "ssh",
            """#!/bin/bash
printf '%s\n' "$@" > "$MOCK_SSH_LOG"
""",
        )
        env = {"PATH": f"{bin_dir}:{SYSTEM_PATH}", "MOCK_SSH_LOG": str(log)}
        r = run_script("open_panel.sh", ["--config", str(config), "--local-dir", str(local)], env)
        assert r.returncode == 0, (r.returncode, r.stdout, r.stderr)
        args = log.read_text().splitlines()
        forward = "127.0.0.1:20530:127.0.0.1:20530"
        assert "-L" in args and args[args.index("-L") + 1] == forward, args
        assert "gcp-free-vps" in args, args


def test_setup_billing_export_and_check_billing() -> None:
    with tempfile.TemporaryDirectory(prefix="kit-bq-") as td:
        tmp = pathlib.Path(td)
        config, local = make_config(tmp)
        config.write_text(
            'GCP_PROJECT_ID="synthetic-proj-123"\n'
            'GCP_BILLING_ACCOUNT_ID="XXXXXX-123456-XXXXXX"\n'
            'GCP_ZONE="us-west1-b"\n'
            'GCP_REGION="us-west1"\n'
            'VM_NAME="synthetic-vm"\n'
            'BUDGET_CURRENCY="JPY"\n'
        )
        r = run_script("setup_billing_export.sh", ["--config", str(config), "--local-dir", str(local), "--dry-run"])
        assert r.returncode == 0, (r.stdout, r.stderr)
        assert "150 JPY" in r.stdout and "include-all-credits" in r.stdout, r.stdout
        assert "https://console.cloud.google.com/billing/export" in r.stdout, r.stdout

        # check_billing.sh degrades gracefully when not configured
        r2 = run_script("check_billing.sh", ["--config", str(config), "--local-dir", str(local), "--json"])
        assert r2.returncode == 0, (r2.stdout, r2.stderr)
        data = json.loads(r2.stdout)
        assert data["status"] == "not_configured", data


def test_check_status_bigquery_and_calibration_output() -> None:
    with tempfile.TemporaryDirectory(prefix="kit-status-bq-") as td:
        tmp = pathlib.Path(td)
        config, local = make_config(tmp)
        bin_dir = tmp / "bin"
        bin_dir.mkdir()
        arg_log = tmp / "collector_args.txt"
        write_exec(bin_dir / "python3", """#!/bin/bash
if [[ "${1:-}" == */collect_status.py ]]; then
  printf '%s\\n' "$@" > "$MOCK_ARGS_LOG"
  /bin/cat "$MOCK_STATUS_JSON"
else
  exec /usr/bin/python3 "$@"
fi
""")
        payload = {
            "updated_at": "2026-12-20 12:00:00", "project_id": "synthetic-proj-123", "zone": "us-west1-b", "instance_name": "synthetic-vm",
            "vm_status": "RUNNING", "health_ok": True, "alerts": [], "errors": [], "external_ip": "203.0.113.9",
            "static_ip_count": 1, "unused_static_ip_count": 0, "machine_type": "e2-micro", "provisioning_model": "STANDARD",
            "disk_size_gb": 30, "disk_type": "pd-standard", "snapshot_count": 0, "network_tier": "STANDARD",
            "used_gib": 42.5, "warn_gib": 190, "limit_gib": 200, "days_until_utc_reset": 11.0,
            "ssh_ok": True, "state_ok": True, "xui_active": True, "guard_active": True,
            "calibration_active": True, "calibrated_pool_used_gib": 38.0, "exempt_hit_gib": 4.5,
            "calibration_cutoff_date": "2026-12-18", "calibration_capped": False, "shared_extra_gib": 0.0,
            "billing_source": "bigquery", "billing_currency": "JPY",
            "billing_gross_cost": 150.0, "billing_free_tier_credit": -50.0, "billing_promotion_credit": -100.0, "billing_net_cost": 0.0,
        }
        status_file = tmp / "status.json"
        status_file.write_text(json.dumps(payload))
        env = {"PATH": f"{bin_dir}:{SYSTEM_PATH}", "MOCK_STATUS_JSON": str(status_file), "MOCK_ARGS_LOG": str(arg_log)}
        r = run_script("check_status.sh", ["--config", str(config), "--local-dir", str(local), "--sync-billing"], env)
        assert r.returncode == 0, (r.stdout, r.stderr)
        assert "Calibration : Pool 38.000 GiB | Exempt 4.500 GiB | Cutoff 2026-12-18" in r.stdout, r.stdout
        assert "Real Billing: Gross 150.00 JPY | FREE_TIER -50.00 | PROMOTION -100.00 | Net 0.00 JPY" in r.stdout, r.stdout
        assert "--sync-billing" in arg_log.read_text().splitlines(), arg_log.read_text()


def test_options() -> None:
    for name in ("generate_qr.sh", "open_panel.sh", "check_status.sh", "teardown.sh", "setup_billing_export.sh", "check_billing.sh"):
        r = run_script(name, ["--config"])
        assert r.returncode != 0 and "missing value" in r.stderr, (name, r.stderr)
        r = run_script(name, ["--config", "--yes"])
        assert r.returncode != 0 and "missing value" in r.stderr, (name, r.stderr)
        r = run_script(name, ["--", "stray"])
        assert r.returncode != 0 and "positional" in r.stderr, (name, r.stderr)


TESTS = [
    test_generate_refresh,
    test_generate_credentials_uri,
    test_generate_refresh_rejects_invalid_userinfo,
    test_check_status,
    test_teardown,
    test_open_panel_tunnel,
    test_setup_billing_export_and_check_billing,
    test_check_status_bigquery_and_calibration_output,
    test_options,
]


def main() -> int:
    failed = 0
    for test in TESTS:
        try:
            test()
        except Exception as exc:
            failed += 1
            print(f"FAIL {test.__name__}: {exc}")
        else:
            print(f"PASS {test.__name__}")
    print(f"SUMMARY total={len(TESTS)} failed={failed}")
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())

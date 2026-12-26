#!/usr/bin/env python3
"""Isolated tests for deploy redline logic and installer DB/Python blocks."""
from __future__ import annotations

import hashlib
import json
import os
import pathlib
import re
import shutil
import sqlite3
import stat
import subprocess
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
DEPLOY = ROOT / "deploy.sh"
INSTALL = ROOT / "vps" / "install_3xui.sh"


def py_blocks(text: str) -> list[str]:
    return re.findall(r"<<'PY'\n(.*?)\nPY(?:\n|$)", text, flags=re.S)


def test_embedded_python_compiles() -> None:
    for path in (DEPLOY, INSTALL):
        blocks = py_blocks(path.read_text())
        assert blocks, f"no embedded Python found in {path}"
        for i, block in enumerate(blocks):
            compile(block, f"{path.name}:py{i}", "exec")


def extract_validate_function() -> str:
    text = DEPLOY.read_text()
    start = text.index("validate_existing_vm() {")
    end = text.index("\n}\n\n", start) + 2
    return text[start:end]


def run_validate(function: str, instance: dict, disk: dict) -> subprocess.CompletedProcess[str]:
    script = function + '\nvalidate_existing_vm\n'
    env = os.environ.copy()
    env.update({
        "INSTANCE_JSON": json.dumps(instance),
        "BOOT_DISK_JSON": json.dumps(disk),
        "GCP_ZONE": "us-west1-b",
        "GCP_REGION": "us-west1",
        "SA_EMAIL": "vps-minimal-sa@synthetic-proj-123.iam.gserviceaccount.com",
    })
    return subprocess.run(["/bin/bash", "-c", script], env=env, text=True, capture_output=True, timeout=20)


def test_existing_vm_redlines() -> None:
    function = extract_validate_function()
    instance = {
        "zone": "projects/p/zones/us-west1-b",
        "machineType": "projects/p/zones/us-west1-b/machineTypes/e2-micro",
        "scheduling": {"provisioningModel": "STANDARD", "preemptible": False},
        "serviceAccounts": [{"email": "vps-minimal-sa@synthetic-proj-123.iam.gserviceaccount.com", "scopes": []}],
        "disks": [{"boot": True, "diskSizeGb": "30", "source": "projects/p/zones/us-west1-b/disks/vm"}],
        "networkInterfaces": [{"accessConfigs": [{"networkTier": "STANDARD"}]}],
    }
    disk = {"type": "projects/p/zones/us-west1-b/diskTypes/pd-standard", "sizeGb": "30"}
    result = run_validate(function, instance, disk)
    assert result.returncode == 0, result.stderr
    bad_disk = dict(disk, type="projects/p/zones/us-west1-b/diskTypes/pd-ssd")
    result = run_validate(function, instance, bad_disk)
    assert result.returncode != 0 and "violates deployment redlines" in result.stderr
    null_iface = dict(instance, networkInterfaces=None)
    result = run_validate(function, null_iface, disk)
    assert result.returncode != 0 and "violates deployment redlines" in result.stderr and "Traceback" not in result.stderr
    null_access = dict(instance, networkInterfaces=[{"accessConfigs": None}])
    result = run_validate(function, null_access, disk)
    assert result.returncode != 0 and "Traceback" not in result.stderr
    spot = dict(instance, scheduling={"provisioningModel": "SPOT", "preemptible": True})
    result = run_validate(function, spot, disk)
    assert result.returncode != 0 and "scheduling must be non-preemptible STANDARD" in result.stderr
    wrong_sa = dict(instance, serviceAccounts=[{"email": "default-compute@example.com", "scopes": []}])
    result = run_validate(function, wrong_sa, disk)
    assert result.returncode != 0 and "dedicated minimal service account" in result.stderr
    scoped_sa = dict(instance, serviceAccounts=[{
        "email": "vps-minimal-sa@synthetic-proj-123.iam.gserviceaccount.com",
        "scopes": ["https://www.googleapis.com/auth/cloud-platform"],
    }])
    result = run_validate(function, scoped_sa, disk)
    assert result.returncode != 0 and "zero scopes" in result.stderr and "--no-scopes" in result.stderr, (result.returncode, result.stderr)
    extra_disk = dict(instance, disks=instance["disks"] + [{
        "boot": False,
        "diskSizeGb": "10",
        "source": "projects/p/zones/us-west1-b/disks/extra",
    }])
    result = run_validate(function, extra_disk, disk)
    assert result.returncode != 0 and "expected exactly one disk attached (found 2)" in result.stderr, (result.returncode, result.stderr)


def expected_profile(repo: pathlib.Path, config: pathlib.Path) -> pathlib.Path:
    canonical = pathlib.Path(os.path.realpath(config))
    default = pathlib.Path(os.path.realpath(repo / "config.env"))
    if canonical == default:
        return repo / "local"
    stem = canonical.name[:-4] if canonical.name.endswith(".env") else canonical.name
    stem = re.sub(r"[^A-Za-z0-9._-]", "_", stem).strip(".") or "config"
    digest = hashlib.sha256(str(canonical).encode()).hexdigest()[:10]
    return repo / "local" / f"{stem}-{digest}"


def fake_deploy_repo(tmp: pathlib.Path) -> tuple[pathlib.Path, pathlib.Path]:
    repo = tmp / "repo"
    repo.mkdir()
    shutil.copy2(DEPLOY, repo / "deploy.sh")
    (repo / "deploy.sh").chmod(0o755)
    bindir = tmp / "bin"
    bindir.mkdir()
    gcloud = bindir / "gcloud"
    gcloud.write_text("""#!/bin/bash
case "$*" in
  *"auth list"*) echo "synthetic@example.com" ;;
  *"projects describe"*) exit 1 ;;
  *"projects create"*) exit 1 ;;
  *) exit 0 ;;
esac
""")
    gcloud.chmod(0o755)
    return repo, bindir


def deploy_env(bindir: pathlib.Path) -> dict[str, str]:
    env = os.environ.copy()
    env["PATH"] = f"{bindir}:/opt/homebrew/bin:/opt/homebrew/share/google-cloud-sdk/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    env.pop("GCP_VPS_CONFIG", None)
    return env


def write_valid_config(path: pathlib.Path) -> None:
    path.write_text(
        'GCP_PROJECT_ID="synthetic-proj-123"\n'
        'GCP_BILLING_ACCOUNT_ID="XXXXXX-123456-XXXXXX"\n'
        'GCP_REGION="us-west1"\n'
        'GCP_ZONE="us-west1-b"\n'
        'VM_NAME="synthetic-vm"\n'
        'SSH_USER="vpsadmin"\n'
        'STATIC_IP_MODE="ephemeral"\n'
        'REALITY_SNI="aws.amazon.com"\n'
        'NODE_REMARK="GCP-Free-Reality"\n'
        'PANEL_PORT="20530"\n'
        'WARN_GIB="190"\n'
        'LIMIT_GIB="200"\n'
        'BUDGET_AMOUNT="10"\n'
        'BUDGET_CURRENCY="USD"\n'
        'CREDIT_NOTE="Always Free"\n'
    )


def test_deploy_config_profile_alignment() -> None:
    with tempfile.TemporaryDirectory(prefix="kit-deploy-") as td:
        tmp = pathlib.Path(td)
        repo, bindir = fake_deploy_repo(tmp)
        cfg = repo / "prod.env"
        write_valid_config(cfg)
        result = subprocess.run(
            [str(repo / "deploy.sh"), "--yes", "--config", str(cfg)],
            env=deploy_env(bindir), text=True, capture_output=True, timeout=30,
        )
        assert result.returncode != 0, "mock projects failure should stop deployment"
        profile = expected_profile(repo, cfg)
        assert profile.is_dir() and profile != repo / "local" / "prod", profile
        assert (repo / "config.env").exists() is False
        assert not (repo / "local" / "prod").exists()

        default_cfg = repo / "config.env"
        write_valid_config(default_cfg)
        result = subprocess.run(
            [str(repo / "deploy.sh"), "--yes", "--config", str(default_cfg)],
            env=deploy_env(bindir), text=True, capture_output=True, timeout=30,
        )
        assert result.returncode != 0
        assert (repo / "local").is_dir()
        assert not (repo / "local" / "config").exists()


def test_deploy_input_validation() -> None:
    cases = [
        ("GCP_ZONE", "us-west1-b;touch /tmp/pwn", "invalid GCP_ZONE"),
        ("CREDIT_NOTE", 'bad"quote', "CREDIT_NOTE must not"),
        ("SSH_USER", "root", "SSH_USER must not be root"),
        ("REALITY_SNI", "203.0.113.5", "not an IPv4 literal"),
        ("GCP_PROJECT_ID", "a" + "b" * 29 + "c", "invalid GCP_PROJECT_ID"),
        ("PANEL_PORT", "2096", "invalid PANEL_PORT"),
    ]
    for key, value, expected in cases:
        with tempfile.TemporaryDirectory(prefix="kit-deploy-bad-") as td:
            tmp = pathlib.Path(td)
            repo, bindir = fake_deploy_repo(tmp)
            cfg = repo / "prod.env"
            write_valid_config(cfg)
            text = cfg.read_text()
            text = re.sub(rf"(?m)^{key}=.*$", f'{key}="{value}"', text)
            cfg.write_text(text)
            result = subprocess.run(
                [str(repo / "deploy.sh"), "--yes", "--config", str(cfg)],
                env=deploy_env(bindir), text=True, capture_output=True, timeout=15,
            )
            assert result.returncode != 0 and expected in result.stderr, (key, result.returncode, result.stderr)
    with tempfile.TemporaryDirectory(prefix="kit-deploy-opt-") as td:
        tmp = pathlib.Path(td)
        repo, bindir = fake_deploy_repo(tmp)
        result = subprocess.run(
            [str(repo / "deploy.sh"), "--config", "--yes"],
            env=deploy_env(bindir), text=True, capture_output=True, timeout=15,
        )
        assert result.returncode != 0 and "missing path" in result.stderr


def test_duplicate_email_preflight() -> None:
    blocks = py_blocks(INSTALL.read_text())
    preflight_block = next(b for b in blocks if "cannot inspect existing 3X-UI database safely" in b)
    with tempfile.TemporaryDirectory(prefix="xui-preflight-") as td:
        db = pathlib.Path(td) / "x-ui.db"
        conn = sqlite3.connect(db)
        conn.execute("CREATE TABLE client_traffics (email TEXT UNIQUE, inbound_id INTEGER)")
        conn.execute("INSERT INTO client_traffics VALUES ('shadowrocket-client', 7)")
        conn.commit()
        conn.close()
        result = subprocess.run(["/usr/bin/python3", "-", str(db)], input=preflight_block, text=True, capture_output=True, timeout=20)
        assert result.returncode != 0 and "shadowrocket-client" in result.stderr, result.stderr

        conn = sqlite3.connect(db)
        conn.execute("DELETE FROM client_traffics")
        conn.execute("INSERT INTO client_traffics VALUES ('other', 7)")
        conn.execute("CREATE TABLE inbounds (id INTEGER PRIMARY KEY, port INTEGER, settings TEXT)")
        conn.execute("INSERT INTO inbounds VALUES (1, 8443, '{}')")
        conn.commit()
        conn.close()
        result = subprocess.run(["/usr/bin/python3", "-", str(db)], input=preflight_block, text=True, capture_output=True, timeout=20)
        assert result.returncode == 0, result.stderr

        conn = sqlite3.connect(db)
        conn.execute("INSERT INTO client_traffics VALUES ('shadowrocket-client', 1)")
        conn.commit()
        conn.close()
        result = subprocess.run(["/usr/bin/python3", "-", str(db)], input=preflight_block, text=True, capture_output=True, timeout=20)
        assert result.returncode != 0 and "shadowrocket-client" in result.stderr, result.stderr

        no_email_db = pathlib.Path(td) / "no-email.db"
        conn = sqlite3.connect(no_email_db)
        conn.execute("CREATE TABLE inbounds (id INTEGER PRIMARY KEY, port INTEGER, settings TEXT)")
        conn.execute("CREATE TABLE client_traffics (inbound_id INTEGER)")
        conn.execute("INSERT INTO inbounds VALUES (1, 8443, '{}')")
        conn.execute("INSERT INTO client_traffics VALUES (1)")
        conn.commit()
        conn.close()
        result = subprocess.run(["/usr/bin/python3", "-", str(no_email_db)], input=preflight_block, text=True, capture_output=True, timeout=20)
        assert result.returncode == 0, result.stderr


def test_guard_state_preflight_fail_closed() -> None:
    script_text = INSTALL.read_text()
    start = script_text.index("NOW_MONTH=")
    end = script_text.index("\n\n# The script creates", start)
    guard_block = script_text[start:end]
    with tempfile.TemporaryDirectory(prefix="guard-preflight-") as td:
        tmp = pathlib.Path(td)
        state = tmp / "state"
        guard_block = guard_block.replace("/var/lib/gcp-egress-guard/state", str(state))
        guard_block = guard_block.replace("/var/lib/gcp-egress-guard/initialized", str(tmp / "initialized"))
        guard_block = guard_block.replace("/etc/gcp-egress-guard.unlock", str(tmp / "unlock"))
        valid = (
            "MONTH_UTC=2026-12\n"
            "USED_BYTES=0\n"
            "LAST_RAW=42\n"
            "BOOT_ID=boot-123\n"
            "WARNED=1\n"
            "TRIPPED=0\n"
        )

        def run_state(contents: str) -> subprocess.CompletedProcess[str]:
            state.write_text(contents)
            return subprocess.run(["/bin/bash", "-c", guard_block], text=True, capture_output=True, timeout=20)

        result = run_state(valid)
        assert result.returncode == 0, result.stderr
        invalid_values = {
            "USED_BYTES": "-1",
            "LAST_RAW": "+1",
            "BOOT_ID": "",
            "MONTH_UTC": "2026-13",
            "WARNED": "2",
            "TRIPPED": "true",
        }
        for key, value in invalid_values.items():
            corrupted = re.sub(rf"(?m)^{key}=.*$", f"{key}={value}", valid)
            result = run_state(corrupted)
            assert result.returncode != 0 and "state is corrupt" in result.stderr, (key, result.returncode, result.stderr)
        missing_used = re.sub(r"(?m)^USED_BYTES=.*\n", "", valid)
        result = run_state(missing_used)
        assert result.returncode != 0 and "state is corrupt" in result.stderr, result.stderr


def test_force_reset_sql() -> None:
    script_text = INSTALL.read_text()
    assert "umask 077" in script_text and ': > "$DB_BACKUP"' in script_text and 'chmod 600 "$DB_BACKUP"' in script_text
    blocks = py_blocks(script_text)
    force_block = next(b for b in blocks if "force-reset database operation" in b or "src.execute(\"SELECT id, port, settings FROM inbounds\")" in b and "backup_path" in b)
    with tempfile.TemporaryDirectory(prefix="xui-db-") as td:
        tmp = pathlib.Path(td)
        db = tmp / "x-ui.db"
        backup = tmp / "backup.db"
        backup.touch(mode=0o600)
        old_umask = os.umask(0o077)
        try:
            backup.chmod(0o600)
        finally:
            os.umask(old_umask)
        conn = sqlite3.connect(db)
        conn.execute("PRAGMA foreign_keys = ON")
        conn.execute("CREATE TABLE inbounds (id INTEGER PRIMARY KEY, port INTEGER, settings TEXT)")
        conn.execute("CREATE TABLE clients (id INTEGER PRIMARY KEY, email TEXT)")
        conn.execute("CREATE TABLE client_traffics (id INTEGER PRIMARY KEY, email TEXT UNIQUE, inbound_id INTEGER REFERENCES inbounds(id))")
        conn.execute("CREATE TABLE client_inbounds (client_id INTEGER REFERENCES clients(id), inbound_id INTEGER REFERENCES inbounds(id), PRIMARY KEY (client_id, inbound_id))")
        conn.executemany("INSERT INTO inbounds VALUES (?, ?, ?)", [
            (1, 443, "{}"),
            (2, 20530, json.dumps({"clients": [{"email": "shadowrocket-client"}]})),
            (3, 8443, json.dumps({"clients": [{"email": "other"}]})),
        ])
        conn.executemany("INSERT INTO clients VALUES (?, ?)", [
            (101, "shadowrocket-client"),
            (102, "only-removed-link"),
            (103, "shared-client"),
            (104, "unrelated-client"),
        ])
        conn.executemany("INSERT INTO client_traffics VALUES (?, ?, ?)", [
            (201, "shadowrocket-client", 3),
            (202, "port-443-client", 1),
            (203, "other", 3),
        ])
        conn.executemany("INSERT INTO client_inbounds VALUES (?, ?)", [
            (101, 1),
            (102, 1),
            (103, 1),
            (103, 3),
            (104, 3),
        ])
        conn.commit()
        conn.close()
        result = subprocess.run(["/usr/bin/python3", "-", str(db), str(backup)], input=force_block, text=True, capture_output=True, timeout=20)
        assert result.returncode == 0, result.stderr
        assert backup.exists() and oct(backup.stat().st_mode & 0o777) == "0o600"
        conn = sqlite3.connect(backup)
        assert conn.execute("SELECT COUNT(*) FROM inbounds").fetchone() == (3,)
        conn.close()

        conn = sqlite3.connect(db)
        conn.execute("PRAGMA foreign_keys = ON")
        assert conn.execute("SELECT id FROM inbounds ORDER BY id").fetchall() == [(3,)]
        assert conn.execute("SELECT email, inbound_id FROM client_traffics ORDER BY id").fetchall() == [("other", 3)]
        assert conn.execute("SELECT id FROM clients ORDER BY id").fetchall() == [(103,), (104,)]
        assert conn.execute("SELECT client_id, inbound_id FROM client_inbounds ORDER BY client_id, inbound_id").fetchall() == [(103, 3), (104, 3)]
        assert conn.execute("PRAGMA foreign_key_check").fetchall() == []
        conn.close()


def test_deploy_preserves_billing_and_calibration_keys() -> None:
    with tempfile.TemporaryDirectory(prefix="kit-deploy-bq-") as td:
        tmp = pathlib.Path(td)
        repo, bindir = fake_deploy_repo(tmp)
        cfg = repo / "prod.env"
        write_valid_config(cfg)
        cfg.write_text(
            cfg.read_text()
            + 'NET_BUDGET_AMOUNT="150"\n'
            + 'BILLING_BQ_DATASET="billing_export"\n'
            + 'BILLING_BQ_TABLE="synthetic-proj-123.billing_export.gcp_billing_export_resource_v1_XXXXXX"\n'
            + 'BILLING_SYNC_INTERVAL_MINUTES="30"\n'
            + 'GUARD_CALIBRATION_MODE="daily_writeback"\n'
            + 'GUARD_CALIBRATION_MAX_EXEMPT_RATIO="0.15"\n'
            + 'CREDIT_BALANCE_BASELINE="500.25"\n'
            + 'CREDIT_BALANCE_CURRENCY="JPY"\n'
            + 'CREDIT_BALANCE_AS_OF="2026-12-20T00:00:00Z"\n'
        )
        r = subprocess.run(
            [str(repo / "deploy.sh"), "--yes", "--config", str(cfg)],
            env=deploy_env(bindir), text=True, capture_output=True, timeout=30,
        )
        assert r.returncode != 0  # mock projects create exits 1 after rewriting config.env
        rewritten = cfg.read_text()
        for expected in (
            'NET_BUDGET_AMOUNT="150"',
            'BILLING_BQ_DATASET="billing_export"',
            'BILLING_BQ_TABLE="synthetic-proj-123.billing_export.gcp_billing_export_resource_v1_XXXXXX"',
            'BILLING_SYNC_INTERVAL_MINUTES="30"',
            'GUARD_CALIBRATION_MODE="daily_writeback"',
            'GUARD_CALIBRATION_MAX_EXEMPT_RATIO="0.15"',
            'CREDIT_BALANCE_BASELINE="500.25"',
            'CREDIT_BALANCE_CURRENCY="JPY"',
            'CREDIT_BALANCE_AS_OF="2026-12-20T00:00:00Z"',
        ):
            assert expected in rewritten, f"missing preserved key {expected} in:\n{rewritten}"

        bad_mode = cfg.read_text().replace('GUARD_CALIBRATION_MODE="daily_writeback"', 'GUARD_CALIBRATION_MODE="unsafe"')
        cfg.write_text(bad_mode)
        r_bad_mode = subprocess.run(
            [str(repo / "deploy.sh"), "--yes", "--config", str(cfg)],
            env=deploy_env(bindir), text=True, capture_output=True, timeout=15,
        )
        assert r_bad_mode.returncode != 0 and "GUARD_CALIBRATION_MODE" in r_bad_mode.stderr, r_bad_mode.stderr

        bad_ratio = bad_mode.replace('GUARD_CALIBRATION_MODE="unsafe"', 'GUARD_CALIBRATION_MODE="display"').replace(
            'GUARD_CALIBRATION_MAX_EXEMPT_RATIO="0.15"', 'GUARD_CALIBRATION_MAX_EXEMPT_RATIO="0.40"'
        )
        cfg.write_text(bad_ratio)
        r_bad_ratio = subprocess.run(
            [str(repo / "deploy.sh"), "--yes", "--config", str(cfg)],
            env=deploy_env(bindir), text=True, capture_output=True, timeout=15,
        )
        assert r_bad_ratio.returncode != 0 and "GUARD_CALIBRATION_MAX_EXEMPT_RATIO" in r_bad_ratio.stderr, r_bad_ratio.stderr

        bad_bal = bad_ratio.replace('GUARD_CALIBRATION_MAX_EXEMPT_RATIO="0.40"', 'GUARD_CALIBRATION_MAX_EXEMPT_RATIO="0.15"').replace(
            'CREDIT_BALANCE_BASELINE="500.25"', 'CREDIT_BALANCE_BASELINE="-10"'
        )
        cfg.write_text(bad_bal)
        r_bad_bal = subprocess.run(
            [str(repo / "deploy.sh"), "--yes", "--config", str(cfg)],
            env=deploy_env(bindir), text=True, capture_output=True, timeout=15,
        )
        assert r_bad_bal.returncode != 0 and "CREDIT_BALANCE_BASELINE" in r_bad_bal.stderr, r_bad_bal.stderr

        bad_cur = bad_bal.replace('CREDIT_BALANCE_BASELINE="-10"', 'CREDIT_BALANCE_BASELINE="500.25"').replace(
            'CREDIT_BALANCE_CURRENCY="JPY"', 'CREDIT_BALANCE_CURRENCY="jp"'
        )
        cfg.write_text(bad_cur)
        r_bad_cur = subprocess.run(
            [str(repo / "deploy.sh"), "--yes", "--config", str(cfg)],
            env=deploy_env(bindir), text=True, capture_output=True, timeout=15,
        )
        assert r_bad_cur.returncode != 0 and "CREDIT_BALANCE_CURRENCY" in r_bad_cur.stderr, r_bad_cur.stderr

        bad_asof = bad_cur.replace('CREDIT_BALANCE_CURRENCY="jp"', 'CREDIT_BALANCE_CURRENCY="JPY"').replace(
            'CREDIT_BALANCE_AS_OF="2026-12-20T00:00:00Z"', 'CREDIT_BALANCE_AS_OF="not-a-date"'
        )
        cfg.write_text(bad_asof)
        r_bad_asof = subprocess.run(
            [str(repo / "deploy.sh"), "--yes", "--config", str(cfg)],
            env=deploy_env(bindir), text=True, capture_output=True, timeout=15,
        )
        assert r_bad_asof.returncode != 0 and "CREDIT_BALANCE_AS_OF" in r_bad_asof.stderr, r_bad_asof.stderr


def test_vps_network_tuning_defaults() -> None:
    setup_text = (ROOT / "vps" / "setup_vps.sh").read_text()
    for line in (
        "net.ipv4.tcp_keepalive_time=60",
        "net.ipv4.tcp_keepalive_intvl=15",
        "net.ipv4.tcp_keepalive_probes=5",
        "net.ipv4.tcp_mtu_probing=1",
        "net.ipv4.tcp_slow_start_after_idle=0",
        "net.core.rmem_max=8388608",
        "net.core.wmem_max=8388608",
        "net.ipv4.tcp_rmem=4096 131072 8388608",
        "net.ipv4.tcp_wmem=4096 131072 8388608",
    ):
        assert line in setup_text, f"missing sysctl tuning line: {line}"
    assert "apt-daily.timer|20:00:00" in setup_text
    assert "apt-daily-upgrade.timer|20:30:00" in setup_text
    assert "man-db.timer|20:45:00" in setup_text
    assert "/etc/systemd/system/${TIMER_NAME}.d" in setup_text and "OnCalendar=\n" in setup_text
    assert "RandomizedDelaySec=15m" in setup_text

    install_text = INSTALL.read_text()
    assert re.search(
        r"sockopt:\s*\{\s*tcpKeepAliveIdle:\s*60,\s*tcpKeepAliveInterval:\s*15\s*\}",
        install_text,
        flags=re.S,
    ), "missing Xray sockopt keepalive settings in install_3xui.sh"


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

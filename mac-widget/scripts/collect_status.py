#!/usr/bin/env python3
"""Collect real-time GCP Always Free VPS status, egress usage, and cost estimates."""

from __future__ import annotations

import argparse
import concurrent.futures
import fcntl
import hashlib
import json
import math
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Optional

try:
    from zoneinfo import ZoneInfo

    # Google Cloud billing periods follow US Pacific Time, not UTC.
    BILLING_TZ = ZoneInfo("America/Los_Angeles")
except Exception:  # pragma: no cover - minimal environments without tzdata
    BILLING_TZ = timezone(timedelta(hours=-8))

FREE_REGIONS = {"us-west1", "us-central1", "us-east1"}

REPO_ROOT = Path(os.environ.get("GCP_VPS_KIT_ROOT") or Path(__file__).resolve().parents[2]).resolve()
WIDGET_DIR = REPO_ROOT / "mac-widget"
CACHE_DIR = WIDGET_DIR / "cache"
CACHE_FILE = CACHE_DIR / "latest_status.json"
CONFIG_FILE = REPO_ROOT / "config.env"
LOCAL_DIR = REPO_ROOT / "local"
CRED_FILE = LOCAL_DIR / "credentials.txt"
SSH_CONFIG = LOCAL_DIR / "ssh_config"
SSH_HOST = "gcp-free-vps"
ACTIVE_CHILDREN: set[int] = set()
ACTIVE_CHILDREN_LOCK = threading.Lock()
CANCEL_EVENT = threading.Event()


def derive_local_dir(config_path: Path) -> Path:
    default = (REPO_ROOT / "config.env").resolve()
    selected = config_path.expanduser().resolve()
    if selected == default:
        return REPO_ROOT / "local"
    name = selected.name
    if name.endswith(".env"):
        name = name[:-4]
    stem = re.sub(r"[^A-Za-z0-9._-]", "_", name).strip(".") or "config"
    digest = hashlib.sha256(str(selected).encode("utf-8")).hexdigest()[:10]
    return REPO_ROOT / "local" / f"{stem}-{digest}"


def configure_paths(config_arg: Optional[str], local_arg: Optional[str]) -> None:
    global CONFIG_FILE, LOCAL_DIR, CRED_FILE, SSH_CONFIG, CACHE_DIR, CACHE_FILE
    raw_config = config_arg or os.environ.get("GCP_VPS_CONFIG") or str(REPO_ROOT / "config.env")
    CONFIG_FILE = Path(raw_config).expanduser().resolve()
    if local_arg:
        LOCAL_DIR = Path(local_arg).expanduser().resolve()
    else:
        LOCAL_DIR = derive_local_dir(CONFIG_FILE)
    CRED_FILE = LOCAL_DIR / "credentials.txt"
    SSH_CONFIG = LOCAL_DIR / "ssh_config"
    if LOCAL_DIR == (REPO_ROOT / "local").resolve():
        CACHE_DIR = WIDGET_DIR / "cache"
    else:
        CACHE_DIR = LOCAL_DIR / "cache"
    CACHE_FILE = CACHE_DIR / "latest_status.json"


def find_gcloud() -> str:
    extra_bins = [
        "/opt/homebrew/share/google-cloud-sdk/bin",
        "/usr/local/share/google-cloud-sdk/bin",
        str(Path.home() / "google-cloud-sdk/bin"),
        "/snap/bin",
    ]
    search_path = os.pathsep.join(extra_bins + [os.environ.get("PATH", ""), "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/sbin:/usr/sbin"])
    found = shutil.which("gcloud", path=search_path)
    if found:
        return found
    for d in extra_bins:
        cand = Path(d) / "gcloud"
        if cand.exists() and os.access(cand, os.X_OK):
            return str(cand)
    return "gcloud"


GCLOUD_BIN = find_gcloud()
ENV = os.environ.copy()
path_entries = []
if "/" in GCLOUD_BIN:
    path_entries.append(str(Path(GCLOUD_BIN).parent))
path_entries.extend([
    "/opt/homebrew/share/google-cloud-sdk/bin",
    "/usr/local/share/google-cloud-sdk/bin",
    str(Path.home() / "google-cloud-sdk/bin"),
    "/opt/homebrew/bin",
    "/usr/local/bin",
    "/usr/bin",
    "/bin",
    "/sbin",
    "/usr/sbin",
])
ENV["PATH"] = os.pathsep.join(path_entries)


def clean_config_value(value: str) -> str:
    """Match scripts/common.sh: quoted values end at the closing quote and any
    trailing inline comment is dropped; unquoted values drop "  # comment"
    while keeping '#' that is not preceded by whitespace."""
    value = value.strip()
    if value[:1] in ("'", '"'):
        quote = value[0]
        end = value.find(quote, 1)
        return value[1:end] if end > 0 else value[1:]
    value = re.split(r"\s+#", value, maxsplit=1)[0]
    return value.strip()


def parse_kv_file(path: Path) -> dict[str, str]:
    """Read strict KEY=VALUE files without executing shell content."""
    data: dict[str, str] = {}
    if not path.exists():
        return data
    for raw in path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = raw.strip().strip("\r")
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        key = key.strip()
        value = clean_config_value(value)
        if key:
            data[key] = value
    return data


def configure_proxy(config_path: Path) -> Optional[str]:
    """Export PROXY_URL (config file > exported env > GCP_VPS_PROXY_URL) into the
    child-process environment. Without this, the macOS widget / LaunchAgent ran
    gcloud with no proxy at all while check_status.sh and win-widget had one."""
    cfg = parse_kv_file(config_path)
    proxy = (
        cfg.get("PROXY_URL")
        or os.environ.get("PROXY_URL", "").strip()
        or os.environ.get("GCP_VPS_PROXY_URL", "").strip()
    ).strip()
    if not proxy:
        return None
    if not re.match(r"^(https?|socks5h?)://[^\s\"'\\]+$", proxy):
        return f"配置错误：PROXY_URL 格式无效（应为 http(s):// 或 socks5(h)://，不含空格或引号）"
    for key in ("HTTPS_PROXY", "HTTP_PROXY", "https_proxy", "http_proxy"):
        ENV[key] = proxy
    return None


def load_settings(config_path: Optional[Path] = None) -> dict[str, str]:
    selected = config_path or CONFIG_FILE
    cfg = parse_kv_file(selected)
    cred = parse_kv_file(CRED_FILE)

    def setting(key: str, default: str = "") -> str:
        if key in os.environ and os.environ[key].strip():
            return os.environ[key].strip()
        if key in cfg and cfg[key] != "":
            return cfg[key]
        return cred.get(key, default)

    return {
        "project_id": setting("GCP_PROJECT_ID"),
        "billing_account": setting("GCP_BILLING_ACCOUNT_ID"),
        "zone": setting("GCP_ZONE", "us-west1-b"),
        "instance_name": setting("VM_NAME"),
        "credit_note": setting("CREDIT_NOTE", "若账户有月度赠金可抵扣"),
        "credit_balance_baseline": setting("CREDIT_BALANCE_BASELINE"),
        "credit_balance_currency": setting("CREDIT_BALANCE_CURRENCY"),
        "credit_balance_as_of": setting("CREDIT_BALANCE_AS_OF"),
        "warn_gib_cfg": setting("WARN_GIB", "190"),
        "limit_gib_cfg": setting("LIMIT_GIB", "200"),
        "billing_bq_dataset": setting("BILLING_BQ_DATASET"),
        "billing_bq_table": setting("BILLING_BQ_TABLE"),
        "billing_sync_interval_minutes": setting("BILLING_SYNC_INTERVAL_MINUTES", "60"),
        "guard_calibration_mode": setting("GUARD_CALIBRATION_MODE", "display"),
        "guard_calibration_max_exempt_ratio": setting("GUARD_CALIBRATION_MAX_EXEMPT_RATIO", "0.15"),
    }


def load_billing_module():
    scripts_dir = str(REPO_ROOT / "scripts")
    if scripts_dir not in sys.path:
        sys.path.insert(0, scripts_dir)
    import billing_bq  # type: ignore
    return billing_bq


def parse_checkpoints_text(lines: list[str]) -> tuple[str, dict[str, tuple[int, Optional[int]]]]:
    cp_month = ""
    checkpoints: dict[str, tuple[int, Optional[int]]] = {}
    for raw in lines:
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        k = k.strip()
        v = v.strip()
        if k == "MONTH_PT":
            cp_month = v
        elif re.fullmatch(r"\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])", k):
            parts = v.split(":", 1)
            if parts[0].isdigit():
                used_val = int(parts[0])
                ep_val = int(parts[1]) if len(parts) > 1 and parts[1].isdigit() else None
                checkpoints[k] = (used_val, ep_val)
    return cp_month, checkpoints


def parse_calibration_text(lines: list[str]) -> Optional[dict]:
    data: dict[str, str] = {}
    for raw in lines:
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        data[k.strip()] = v.strip()
    if not data:
        return None
    if not all(k in data for k in ("MONTH_PT", "CUTOFF_DATE_PT", "CHECKPOINT_USED_BYTES", "EXEMPT_BYTES", "SHARED_EXTRA_BYTES")):
        return None
    if any(not data[k].isdigit() for k in ("CHECKPOINT_USED_BYTES", "EXEMPT_BYTES", "SHARED_EXTRA_BYTES")):
        return None
    return {
        "month_pt": data["MONTH_PT"],
        "cutoff_date_pt": data["CUTOFF_DATE_PT"],
        "checkpoint_used_bytes": int(data["CHECKPOINT_USED_BYTES"]),
        "exempt_bytes": int(data["EXEMPT_BYTES"]),
        "shared_extra_bytes": int(data["SHARED_EXTRA_BYTES"]),
        "updated_at": data.get("UPDATED_AT", ""),
    }


def write_vps_calibration(
    month_pt: str,
    cutoff_date_pt: str,
    checkpoint_used_bytes: int,
    exempt_bytes: int,
    shared_extra_bytes: int,
    updated_at: str,
) -> tuple[bool, str]:
    if not SSH_CONFIG.exists():
        return False, "ssh_config missing"
    if not re.fullmatch(r"\d{4}-(0[1-9]|1[0-2])", month_pt):
        return False, "invalid month_pt"
    if not re.fullmatch(r"\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])", cutoff_date_pt):
        return False, "invalid cutoff_date_pt"
    payload = (
        f"MONTH_PT={month_pt}\n"
        f"CUTOFF_DATE_PT={cutoff_date_pt}\n"
        f"CHECKPOINT_USED_BYTES={int(checkpoint_used_bytes)}\n"
        f"EXEMPT_BYTES={int(exempt_bytes)}\n"
        f"SHARED_EXTRA_BYTES={int(shared_extra_bytes)}\n"
        f"UPDATED_AT={re.sub(r'[^0-9A-Za-z:+T._-]', '', updated_at)}\n"
    )
    remote_cmd = (
        "set -euo pipefail; "
        "TARGET=/var/lib/gcp-egress-guard/calibration; "
        "TMP=$(sudo mktemp /var/lib/gcp-egress-guard/.calibration.tmp.XXXXXX); "
        "trap 'sudo rm -f \"$TMP\"' EXIT; "
        "sudo tee \"$TMP\" >/dev/null; "
        "sudo chown root:root \"$TMP\"; "
        "sudo chmod 644 \"$TMP\"; "
        "sudo sync \"$TMP\" 2>/dev/null || true; "
        "sudo mv -f \"$TMP\" \"$TARGET\"; "
        "trap - EXIT"
    )
    rc, _, err = run_cmd([
        "/usr/bin/ssh", "-F", str(SSH_CONFIG),
        "-o", "ConnectTimeout=18",
        "-o", "BatchMode=yes",
        SSH_HOST, remote_cmd,
    ], timeout=25, stdin_text=payload)
    if rc != 0:
        return False, err or f"ssh exited {rc}"
    return True, ""


def parse_usage_history_text(lines: list[str]) -> tuple[dict[str, int], dict[str, int]]:
    hourly: dict[str, int] = {}
    daily: dict[str, int] = {}
    for raw in lines:
        line = raw.strip()
        if not line or "=" not in line:
            continue
        k, v = line.split("=", 1)
        k = k.strip()
        v = v.strip()
        if not v.isdigit():
            continue
        val = int(v)
        if k.startswith("H:") and re.fullmatch(r"\d{4}-\d{2}-\d{2}T\d{2}", k[2:]):
            hourly[k[2:]] = val
        elif k.startswith("D:") and re.fullmatch(r"\d{4}-\d{2}-\d{2}", k[2:]):
            daily[k[2:]] = val
    return hourly, daily


BILLING_CACHE_SCHEMA_VERSION = 4


def read_billing_cache(cache_path: Path) -> Optional[dict]:
    if not cache_path.exists():
        return None
    try:
        data = json.loads(cache_path.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else None
    except (OSError, json.JSONDecodeError, ValueError):
        return None


def billing_cache_is_fresh(cached: Optional[dict], table_fqn: str, month_pt: str, ttl_minutes: int, now_utc: datetime) -> bool:
    if not cached:
        return False
    if cached.get("schema_version") != BILLING_CACHE_SCHEMA_VERSION:
        return False
    if cached.get("table") != table_fqn or cached.get("month_pt") != month_pt:
        return False
    status = cached.get("status")
    synced_raw = cached.get("synced_at") or ""
    synced_dt = parse_rfc3339(synced_raw, [])
    if not synced_dt:
        return False
    max_age_sec = ttl_minutes * 60 if status == "ok" else min(ttl_minutes, 15) * 60
    age_sec = (now_utc - synced_dt.astimezone(timezone.utc)).total_seconds()
    return 0 <= age_sec < max_age_sec


def parse_rfc3339(value: str, errors: Optional[list] = None) -> Optional[datetime]:
    """Parse RFC 3339 timestamps on Python 3.9, including short fractions."""
    try:
        text = value.strip()
        if text.endswith(("Z", "z")):
            text = text[:-1] + "+00:00"
        match = re.search(r"\.(\d+)([+-]\d{2}:\d{2})?$", text)
        if match:
            fraction = (match.group(1) + "000000")[:6]
            text = text[:match.start(1)] + fraction + text[match.end(1):]
        parsed = datetime.fromisoformat(text)
        if parsed.tzinfo is None:
            raise ValueError("timezone offset is required")
        return parsed
    except (AttributeError, ValueError) as exc:
        message = f"无法解析 RFC 3339 时间 {value!r}: {exc}"
        if errors is not None:
            errors.append(message)
        else:
            print(message, file=sys.stderr)
        return None


def terminate_process_group(pid: int) -> None:
    if pid <= 0:
        return
    try:
        os.killpg(pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass


def terminate_active_children() -> None:
    with ACTIVE_CHILDREN_LOCK:
        pids = list(ACTIVE_CHILDREN)
    for pid in pids:
        terminate_process_group(pid)


def handle_sigterm(_signum, _frame) -> None:
    CANCEL_EVENT.set()
    terminate_active_children()
    os._exit(143)


def run_cmd(cmd: list[str], timeout: float = 25, stdin_text: Optional[str] = None) -> tuple[int, str, str]:
    if CANCEL_EVENT.is_set():
        raise RuntimeError("collection cancelled")
    with ACTIVE_CHILDREN_LOCK:
        if CANCEL_EVENT.is_set():
            raise RuntimeError("collection cancelled")
        proc = subprocess.Popen(
            cmd,
            stdin=subprocess.PIPE if stdin_text is not None else None,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env=ENV,
            start_new_session=True,
        )
        ACTIVE_CHILDREN.add(proc.pid)
    try:
        stdout, stderr = proc.communicate(input=stdin_text, timeout=timeout)
    except subprocess.TimeoutExpired:
        terminate_process_group(proc.pid)
        try:
            proc.communicate(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
        raise
    finally:
        with ACTIVE_CHILDREN_LOCK:
            ACTIVE_CHILDREN.discard(proc.pid)
    return proc.returncode, stdout.strip(), stderr.strip()


def fetch_instance(project_id: str, zone: str, instance_name: str) -> dict:
    rc, out, err = run_cmd([
        GCLOUD_BIN, "compute", "instances", "describe", instance_name,
        f"--zone={zone}", f"--project={project_id}", "--format=json",
    ])
    if rc != 0:
        raise RuntimeError(f"instance describe failed: {err}")
    return json.loads(out)


def fetch_disks(project_id: str, zone: str, inst_data: dict) -> list:
    disks = []
    for attached in inst_data.get("disks", []):
        if CANCEL_EVENT.is_set():
            raise RuntimeError("collection cancelled")
        source = attached.get("source", "") if isinstance(attached, dict) else ""
        if not source:
            raise RuntimeError("attached disk has no source")
        disk_name = source.rsplit("/", 1)[-1]
        rc, out, err = run_cmd([
            GCLOUD_BIN, "compute", "disks", "describe", disk_name,
            f"--zone={zone}", f"--project={project_id}", "--format=json",
        ])
        if rc != 0:
            raise RuntimeError(f"disk describe failed for {disk_name}: {err}")
        disks.append(json.loads(out))
    return disks


def summarize_disks(disks: list) -> tuple[str, int]:
    disk_types = []
    total_size = 0
    for disk in disks:
        raw_type = disk.get("type", disk.get("diskType", ""))
        disk_type = raw_type.split("/")[-1] or "unknown"
        disk_types.append(disk_type)
        raw_size = disk.get("sizeGb", disk.get("diskSizeGb", 0))
        if not str(raw_size).isdigit():
            raise ValueError(f"invalid disk size: {raw_size!r}")
        total_size += int(raw_size)
    return ",".join(disk_types) if disk_types else "unknown", total_size


def parse_service_active(value: str) -> Optional[bool]:
    lowered = value.strip().lower()
    if lowered == "active":
        return True
    if lowered in ("inactive", "failed"):
        return False
    return None


def normalize_usage_month(
    raw_month: str,
    used_bytes: int,
    warned: int,
    tripped: int,
    current_month_utc: str,
) -> tuple[str, int, int, int, Optional[str]]:
    if raw_month < current_month_utc:
        return current_month_utc, 0, 0, 0, None
    if raw_month > current_month_utc:
        warning = (
            f"VPS 状态月份 {raw_month} 晚于本机计费月（太平洋时间 {current_month_utc}），"
            "保留 VPS 原始用量，请检查本机时钟偏差"
        )
        return raw_month, used_bytes, warned, tripped, warning
    return raw_month, used_bytes, warned, tripped, None


def fetch_addresses(project_id: str) -> list:
    rc, out, err = run_cmd([
        GCLOUD_BIN, "compute", "addresses", "list",
        f"--project={project_id}", "--format=json",
    ], timeout=15)
    if rc != 0:
        raise RuntimeError(f"addresses list failed: {err}")
    data = json.loads(out)
    if not isinstance(data, list):
        raise RuntimeError("addresses list returned unexpected JSON shape")
    return data


def fetch_snapshots(project_id: str) -> list:
    rc, out, err = run_cmd([
        GCLOUD_BIN, "compute", "snapshots", "list",
        f"--project={project_id}", "--format=json",
    ], timeout=15)
    if rc != 0:
        raise RuntimeError(f"snapshots list failed: {err}")
    data = json.loads(out)
    if not isinstance(data, list):
        raise RuntimeError("snapshots list returned unexpected JSON shape")
    return data


def fetch_vps_ssh(default_warn_bytes: int, default_limit_bytes: int) -> dict:
    if not SSH_CONFIG.exists():
        raise RuntimeError(f"ssh_config missing: {SSH_CONFIG}")
    remote_cmd = (
        "echo '---STATE---'; "
        "STATE=/var/lib/gcp-egress-guard/state; "
        "STATE_OUT=$(sudo cat \"$STATE\" 2>&1); STATE_RC=$?; "
        "printf '%s\\n' \"$STATE_OUT\"; "
        "echo \"__STATE_RC__=$STATE_RC\"; "
        "echo '---CONF---'; "
        "sudo grep -E '^(WARN_BYTES|LIMIT_BYTES|CALIBRATION_MODE|CALIBRATION_MAX_EXEMPT_RATIO)=' /etc/gcp-egress-guard.conf || true; "
        "echo '---CHECKPOINTS---'; "
        "sudo cat /var/lib/gcp-egress-guard/daily_checkpoints 2>/dev/null || true; "
        "echo '---CALIBRATION---'; "
        "sudo cat /var/lib/gcp-egress-guard/calibration 2>/dev/null || true; "
        "echo '---HISTORY---'; "
        "sudo cat /var/lib/gcp-egress-guard/usage_history 2>/dev/null || true; "
        "echo '---MEM---'; "
        "free -m; "
        "echo '---SVC---'; "
        "echo XUI=$(systemctl is-active x-ui 2>/dev/null || true); "
        "echo GUARD=$(systemctl is-active gcp-egress-guard.timer 2>/dev/null || true)"
    )
    last_err = "ssh failed"
    rc = 1
    out = ""
    for attempt in range(2):
        if CANCEL_EVENT.is_set():
            raise RuntimeError("collection cancelled")
        try:
            rc, out, err = run_cmd([
                "/usr/bin/ssh", "-F", str(SSH_CONFIG),
                "-o", "ConnectTimeout=18",
                "-o", "ServerAliveInterval=10",
                "-o", "ServerAliveCountMax=2",
                "-o", "BatchMode=yes",
                SSH_HOST, remote_cmd,
            ], timeout=25)
            if rc == 0:
                break
            last_err = err or f"ssh exited {rc}"
        except subprocess.TimeoutExpired:
            rc = 124
            last_err = "ssh command timed out after 25s"
        if CANCEL_EVENT.is_set():
            raise RuntimeError("collection cancelled")
        if attempt == 0 and CANCEL_EVENT.wait(1.0):
            break
    if CANCEL_EVENT.is_set():
        raise RuntimeError("collection cancelled")
    if rc != 0:
        raise RuntimeError(last_err)

    info: dict = {
        "month_utc": "",
        "used_bytes": None,
        "warn_bytes": default_warn_bytes,
        "limit_bytes": default_limit_bytes,
        "warned": None,
        "tripped": None,
        "restore_pending": None,
        "mem_used_mb": None,
        "mem_total_mb": None,
        "swap_used_mb": None,
        "swap_total_mb": None,
        "xui_active": None,
        "guard_active": None,
        "state_ok": False,
        "state_error": "state corrupt: missing state section",
        "checkpoints_month": "",
        "daily_checkpoints": {},
        "vps_hourly_utc": {},
        "vps_daily_utc": {},
        "vps_calibration": None,
        "vps_calibration_mode": "",
        "vps_calibration_max_exempt_ratio": "",
    }
    state_values = {}
    state_output = []
    checkpoint_lines: list[str] = []
    calibration_lines: list[str] = []
    history_lines: list[str] = []
    state_rc = None
    section = ""
    for raw_line in out.splitlines():
        line = raw_line.strip()
        if line == "---STATE---":
            section = "STATE"
            continue
        if line == "---CONF---":
            section = "CONF"
            continue
        if line == "---CHECKPOINTS---":
            section = "CHECKPOINTS"
            continue
        if line == "---CALIBRATION---":
            section = "CALIBRATION"
            continue
        if line == "---HISTORY---":
            section = "HISTORY"
            continue
        if line == "---MEM---":
            section = "MEM"
            continue
        if line == "---SVC---":
            section = "SVC"
            continue
        if section == "STATE":
            if line.startswith("__STATE_RC__="):
                raw_rc = line.split("=", 1)[1]
                if raw_rc.isdigit():
                    state_rc = int(raw_rc)
                continue
            state_output.append(line)
            if "=" in line:
                key, value = line.split("=", 1)
                # Guard now writes MONTH_PT (GCP billing month = US Pacific);
                # legacy MONTH_UTC states are still accepted.
                if key == "MONTH_PT":
                    key = "MONTH_UTC"
                if key in ("MONTH_UTC", "USED_BYTES", "WARNED", "TRIPPED", "RESTORE_PENDING"):
                    state_values[key] = value.strip()
        elif section == "CONF":
            if line.startswith(("WARN_BYTES=", "LIMIT_BYTES=")):
                key, value = line.split("=", 1)
                if value.strip().isdigit() and int(value.strip()) > 0:
                    info["warn_bytes" if key == "WARN_BYTES" else "limit_bytes"] = int(value.strip())
            elif line.startswith("CALIBRATION_MODE="):
                info["vps_calibration_mode"] = clean_config_value(line.split("=", 1)[1])
            elif line.startswith("CALIBRATION_MAX_EXEMPT_RATIO="):
                info["vps_calibration_max_exempt_ratio"] = clean_config_value(line.split("=", 1)[1])
        elif section == "CHECKPOINTS":
            checkpoint_lines.append(line)
        elif section == "CALIBRATION":
            calibration_lines.append(line)
        elif section == "HISTORY":
            history_lines.append(line)
        elif section == "MEM":
            if line.startswith(("Mem:", "Swap:")):
                parts = re.split(r"\s+", line)
                if len(parts) >= 3 and parts[1].isdigit() and parts[2].isdigit():
                    prefix = "mem" if parts[0] == "Mem:" else "swap"
                    info[f"{prefix}_total_mb"] = int(parts[1])
                    info[f"{prefix}_used_mb"] = int(parts[2])
        elif section == "SVC":
            if line.startswith("XUI="):
                info["xui_active"] = parse_service_active(line.split("=", 1)[1])
            elif line.startswith("GUARD="):
                info["guard_active"] = parse_service_active(line.split("=", 1)[1])

    required = {"MONTH_UTC", "USED_BYTES", "WARNED", "TRIPPED"}
    restore_raw = state_values.get("RESTORE_PENDING", "0")
    if state_rc is None:
        info["state_error"] = "state corrupt: missing __STATE_RC__ marker"
    elif state_rc != 0:
        detail = " ".join(state_output).strip()
        lowered = detail.lower()
        if "no such file" in lowered or "not found" in lowered:
            category = "missing"
        elif "permission denied" in lowered:
            category = "permission-denied"
        else:
            category = "unreadable"
        info["state_error"] = f"state {category}: sudo cat exited {state_rc}: {detail or 'no diagnostic output'}"
    elif not required.issubset(state_values):
        missing = ", ".join(sorted(required - set(state_values)))
        info["state_error"] = f"state corrupt: missing required fields: {missing}"
    elif not re.fullmatch(r"\d{4}-(0[1-9]|1[0-2])", state_values["MONTH_UTC"]):
        info["state_error"] = "state corrupt: invalid MONTH_UTC"
    elif any(not state_values.get(key, "").isdigit() for key in ("USED_BYTES", "WARNED", "TRIPPED")):
        info["state_error"] = "state corrupt: numeric fields must be non-negative integers"
    elif state_values["WARNED"] not in ("0", "1") or state_values["TRIPPED"] not in ("0", "1"):
        info["state_error"] = "state corrupt: WARNED/TRIPPED must be 0 or 1"
    elif restore_raw not in ("0", "1"):
        info["state_error"] = "state corrupt: RESTORE_PENDING must be 0 or 1"
    elif info["warn_bytes"] > info["limit_bytes"]:
        info["state_error"] = "remote WARN_BYTES exceeds LIMIT_BYTES"
    else:
        info.update({
            "month_utc": state_values["MONTH_UTC"],
            "used_bytes": int(state_values["USED_BYTES"]),
            "warned": int(state_values["WARNED"]),
            "tripped": int(state_values["TRIPPED"]),
            "restore_pending": int(restore_raw),
            "state_ok": True,
            "state_error": "",
        })
    cp_month, cp_map = parse_checkpoints_text(checkpoint_lines)
    vps_hourly_utc, vps_daily_utc = parse_usage_history_text(history_lines)
    info["checkpoints_month"] = cp_month
    info["daily_checkpoints"] = cp_map
    info["vps_hourly_utc"] = vps_hourly_utc
    info["vps_daily_utc"] = vps_daily_utc
    info["vps_calibration"] = parse_calibration_text(calibration_lines)
    return info


def collect_futures(pool, future_names: dict, timeout: float) -> tuple[dict, dict]:
    """Harvest completed work without waiting for timed-out worker threads."""
    results = {}
    failures = {}
    done, not_done = concurrent.futures.wait(future_names, timeout=timeout)
    for future in done:
        name = future_names[future]
        try:
            results[name] = future.result()
        except Exception as exc:
            failures[name] = exc
    if not_done:
        CANCEL_EVENT.set()
        terminate_active_children()
    for future in not_done:
        future.cancel()
        failures[future_names[future]] = TimeoutError(f"collection timed out after {timeout:g}s")
    pool.shutdown(wait=False, cancel_futures=True)
    return results, failures


def atomic_write_json(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    os.chmod(path.parent, 0o700)
    lock_path = path.with_name(path.name + ".lock")
    lock_fd = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o600)
    os.fchmod(lock_fd, 0o600)
    tmp_name = ""
    with os.fdopen(lock_fd, "w") as lock_file:
        deadline = time.monotonic() + 2.0
        while True:
            try:
                fcntl.flock(lock_file.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    raise RuntimeError(f"timed out waiting for cache lock: {lock_path}")
                time.sleep(0.05)
        try:
            if path.exists():
                try:
                    current = json.loads(path.read_text(encoding="utf-8"))
                    current_time = (
                        parse_rfc3339(current.get("updated_iso", ""), [])
                        if isinstance(current, dict) else None
                    )
                    incoming_time = parse_rfc3339(data.get("updated_iso", ""), [])
                    if (
                        isinstance(current, dict)
                        and current.get("cache_scope") == data.get("cache_scope")
                        and current_time and incoming_time and current_time > incoming_time
                    ):
                        return
                except (OSError, ValueError, TypeError, AttributeError, json.JSONDecodeError):
                    pass
            fd, tmp_name = tempfile.mkstemp(prefix=".status.", dir=str(path.parent))
            with os.fdopen(fd, "w", encoding="utf-8") as output:
                json.dump(data, output, ensure_ascii=False, indent=2)
                output.flush()
                os.fsync(output.fileno())
            os.replace(tmp_name, path)
        finally:
            if tmp_name and os.path.exists(tmp_name):
                os.unlink(tmp_name)
            fcntl.flock(lock_file.fileno(), fcntl.LOCK_UN)


def main() -> int:
    CANCEL_EVENT.clear()
    signal.signal(signal.SIGTERM, handle_sigterm)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", help="Path to config.env (or set GCP_VPS_CONFIG)")
    parser.add_argument("--local-dir", help="Override per-profile local directory")
    parser.add_argument("--sync-billing", action="store_true", help="Force immediate BigQuery billing sync")
    args = parser.parse_args()
    configure_paths(args.config, args.local_dir)
    proxy_error = configure_proxy(CONFIG_FILE)
    if proxy_error:
        print(proxy_error, file=sys.stderr)
        return 2
    settings = load_settings(CONFIG_FILE)
    now_utc = datetime.now(timezone.utc)
    # Google Cloud billing months roll over at midnight US Pacific Time, so the
    # countdown, the IP-cost window and the guard-month comparison all use PT.
    now_billing = now_utc.astimezone(BILLING_TZ)
    month_start = now_billing.replace(day=1, hour=0, minute=0, second=0, microsecond=0)
    next_month_start = (month_start + timedelta(days=32)).replace(day=1)
    hours_in_month = (
        next_month_start.astimezone(timezone.utc) - month_start.astimezone(timezone.utc)
    ).total_seconds() / 3600.0
    days_until_utc_reset = max(
        0.0, (next_month_start.astimezone(timezone.utc) - now_utc).total_seconds() / 86400.0
    )

    try:
        warn_gib_default = float(settings["warn_gib_cfg"] or 190)
        limit_gib_default = float(settings["limit_gib_cfg"] or 200)
        if not math.isfinite(warn_gib_default) or not math.isfinite(limit_gib_default):
            raise ValueError("WARN_GIB/LIMIT_GIB must be finite numbers")
        if warn_gib_default <= 0 or limit_gib_default <= 0 or warn_gib_default > limit_gib_default:
            raise ValueError("WARN_GIB/LIMIT_GIB must be > 0 and WARN_GIB <= LIMIT_GIB")
    except ValueError as exc:
        print(f"配置错误：{exc}", file=sys.stderr)
        return 2
    default_warn_bytes = int(warn_gib_default * (1024 ** 3))
    default_limit_bytes = int(limit_gib_default * (1024 ** 3))

    project_id = settings["project_id"]
    zone = settings["zone"]
    instance_name = settings["instance_name"]
    billing_account = settings["billing_account"]
    current_billing_month = now_billing.strftime("%Y-%m")
    billing_cache_path = CACHE_DIR / "billing_cache.json"
    cal_mode = settings["guard_calibration_mode"] if settings["guard_calibration_mode"] in ("display", "daily_writeback") else "display"
    try:
        sync_interval_min = max(5, min(1440, int(settings["billing_sync_interval_minutes"] or 60)))
    except ValueError:
        sync_interval_min = 60
    try:
        cal_max_ratio = float(settings["guard_calibration_max_exempt_ratio"] or 0.15)
        if not math.isfinite(cal_max_ratio):
            cal_max_ratio = 0.15
    except ValueError:
        cal_max_ratio = 0.15
    cal_max_ratio = min(max(0.0, cal_max_ratio), 0.25)

    billing_mod = None
    bq_table = ""
    bq_config_error = ""
    if settings["billing_bq_dataset"] or settings["billing_bq_table"]:
        try:
            billing_mod = load_billing_module()
            bq_table = billing_mod.resolve_billing_table(
                project_id, billing_account, settings["billing_bq_dataset"], settings["billing_bq_table"]
            )
        except Exception as exc:
            bq_config_error = str(exc)

    if not project_id or not instance_name:
        now_local = datetime.now().astimezone()
        payload = {
            "updated_at": now_local.strftime("%Y-%m-%d %H:%M:%S"),
            "updated_iso": now_local.isoformat(),
            "project_id": project_id or "unconfigured",
            "zone": zone,
            "region": zone.rsplit("-", 1)[0] if "-" in zone else zone,
            "free_region_ok": False,
            "instance_name": instance_name or "unconfigured",
            "billing_account": billing_account,
            "vm_status": "UNKNOWN",
            "machine_type": "-",
            "provisioning_model": "-",
            "network_tier": "-",
            "external_ip": "未部署",
            "static_ip": "",
            "static_ip_count": 0,
            "unused_static_ip_count": 0,
            "disk_type": "-",
            "disk_size_gb": None,
            "snapshot_count": 0,
            "addr_snap_ok": False,
            "addr_ok": False,
            "snap_ok": False,
            "disks_ok": False,
            "ssh_ok": False,
            "state_ok": False,
            "xui_active": None,
            "guard_active": None,
            "month_utc": now_billing.strftime("%Y-%m"),
            "used_bytes": None,
            "used_gib": None,
            "warn_bytes": default_warn_bytes,
            "warn_gib": warn_gib_default,
            "limit_bytes": default_limit_bytes,
            "limit_gib": limit_gib_default,
            "free_pool_gib": None,
            "days_until_utc_reset": round(days_until_utc_reset, 1),
            "mem_used_mb": None,
            "mem_total_mb": None,
            "swap_used_mb": None,
            "swap_total_mb": None,
            "warned": None,
            "tripped": None,
            "restore_pending": None,
            "overage_gib": None,
            "overage_usd": None,
            "est_ip_usd_so_far": None,
            "est_ip_usd_full_month": None,
            "est_unused_ip_usd_so_far": None,
            "est_unused_ip_usd_full_month": None,
            "est_total_gross_usd": None,
            "credit_note": settings["credit_note"],
            "credit_balance_configured": False,
            "credit_balance_mode": "unconfigured",
            "credit_balance_baseline": None,
            "credit_balance_as_of": "",
            "credit_balance_currency": "",
            "credit_balance_consumed_since": None,
            "credit_balance_remaining": None,
            "traffic_history": None,
            "status": "unknown",
            "health_ok": False,
            "alerts": ["尚未运行 deploy.sh 完成初始化配置"],
            "errors": [],
        }
        atomic_write_json(CACHE_FILE, payload)
        print(json.dumps(payload, ensure_ascii=False, indent=2))
        return 0

    errors: list[str] = []
    inst_data = disk_data = None
    addrs_data: Optional[list] = None
    snaps_data: Optional[list] = None
    ssh_data: dict | None = None

    # Pre-warm gcloud auth/token serially before launching concurrent gcloud + IAP SSH.
    try:
        inst_data = fetch_instance(project_id, zone, instance_name)
    except Exception as exc:
        errors.append(f"instance: {exc}")

    cached_billing = read_billing_cache(billing_cache_path) if bq_table else None
    need_billing_sync = bool(
        bq_table and billing_mod is not None and (
            args.sync_billing
            or not billing_cache_is_fresh(cached_billing, bq_table, current_billing_month, sync_interval_min, now_utc)
        )
    )

    pool = concurrent.futures.ThreadPoolExecutor(max_workers=5)
    future_names = {
        pool.submit(fetch_addresses, project_id): "addr",
        pool.submit(fetch_snapshots, project_id): "snap",
    }
    if inst_data is not None:
        future_names[pool.submit(fetch_disks, project_id, zone, inst_data)] = "disk"
        if inst_data.get("status") not in ("TERMINATED", "STOPPED", "STOPPING", "SUSPENDED"):
            future_names[pool.submit(fetch_vps_ssh, default_warn_bytes, default_limit_bytes)] = "ssh"
    if need_billing_sync:
        future_names[pool.submit(
            billing_mod.query_monthly_billing,
            bq_table,
            current_billing_month,
            project_id,
            False,
            project_id,
            GCLOUD_BIN,
            ENV,
            run_cmd,
        )] = "billing"
    results, failures = collect_futures(pool, future_names, timeout=55)
    disk_data = results.get("disk")
    addrs_data = results.get("addr")
    snaps_data = results.get("snap")
    ssh_data = results.get("ssh")
    billing_result = results.get("billing")
    for name, exc in failures.items():
        if name == "billing":
            billing_result = {
                "status": "error",
                "table": bq_table,
                "month_pt": current_billing_month,
                "error": str(exc),
                "synced_at": now_utc.isoformat(),
            }
            continue
        errors.append(f"{name}: {exc}")
    addr_ok = addrs_data is not None
    snap_ok = snaps_data is not None
    if ssh_data is not None and not ssh_data.get("state_ok", False):
        errors.append(f"ssh: {ssh_data.get('state_error', 'invalid state')}")

    vm_status = (inst_data or {}).get("status", "UNKNOWN")
    machine_type = ((inst_data or {}).get("machineType", "").split("/")[-1]) or "unknown"
    scheduling = (inst_data or {}).get("scheduling", {})
    preemptible = bool(scheduling.get("preemptible", False))
    provisioning_model = scheduling.get("provisioningModel", "UNKNOWN") if inst_data else "UNKNOWN"
    region = zone.rsplit("-", 1)[0] if "-" in zone else zone
    free_region_ok = region in FREE_REGIONS

    nat_ip = ""
    network_tier = "UNKNOWN"
    if inst_data is not None:
        network_tier = "NONE"
        nics = inst_data.get("networkInterfaces", [])
        if nics:
            acs = nics[0].get("accessConfigs", [])
            if acs:
                nat_ip = acs[0].get("natIP", "")
                network_tier = acs[0].get("networkTier", "UNKNOWN")

    disks_ok = disk_data is not None
    disk_type = "unknown"
    disk_size_gb: Optional[int] = None
    if disks_ok:
        try:
            disk_type, disk_size_gb = summarize_disks(disk_data)
        except ValueError as exc:
            errors.append(f"disk: {exc}")
            disks_ok = False
            disk_type = "unknown"
            disk_size_gb = None
    disk_types = [item for item in disk_type.split(",") if item]
    disk_free_ok = (
        disks_ok and bool(disk_types) and all(item == "pd-standard" for item in disk_types)
        and disk_size_gb is not None and disk_size_gb <= 30
    )

    external_addresses = (
        [a for a in addrs_data if isinstance(a, dict) and a.get("addressType") == "EXTERNAL"]
        if addr_ok else []
    )
    static_ips = [a for a in external_addresses if a.get("status") == "IN_USE"]
    unused_static_ips = [a for a in external_addresses if a.get("status") != "IN_USE"]
    static_ip_addr = static_ips[0].get("address", "") if static_ips else ""
    static_ip_count = len(static_ips) if addr_ok else 0
    unused_static_ip_count = len(unused_static_ips) if addr_ok else 0
    snapshot_count = len(snaps_data) if snap_ok else 0

    current_billing_month = now_billing.strftime("%Y-%m")
    ssh_ok = ssh_data is not None
    state_ok = bool(ssh_data is not None and ssh_data.get("state_ok"))
    clock_warning = None
    if state_ok:
        month_utc, used_bytes, warned, tripped, clock_warning = normalize_usage_month(
            ssh_data["month_utc"], ssh_data["used_bytes"], ssh_data["warned"],
            ssh_data["tripped"], current_billing_month,
        )
        restore_pending = ssh_data.get("restore_pending")
    else:
        month_utc = current_billing_month
        used_bytes = None
        warned = None
        tripped = None
        restore_pending = None
    if ssh_data is not None:
        warn_bytes = ssh_data["warn_bytes"]
        limit_bytes = ssh_data["limit_bytes"]
        mem_used_mb = ssh_data["mem_used_mb"]
        mem_total_mb = ssh_data["mem_total_mb"]
        swap_used_mb = ssh_data["swap_used_mb"]
        swap_total_mb = ssh_data["swap_total_mb"]
        xui_active = ssh_data["xui_active"]
        guard_active = ssh_data["guard_active"]
    else:
        warn_bytes = default_warn_bytes
        limit_bytes = default_limit_bytes
        mem_used_mb = mem_total_mb = swap_used_mb = swap_total_mb = None
        xui_active = None
        guard_active = None

    gib = float(1024 ** 3)
    used_gib = round(used_bytes / gib, 4) if used_bytes is not None else None
    warn_gib = round(warn_bytes / gib, 2)
    limit_gib = round(limit_bytes / gib, 2)

    # Resolve BigQuery real billing summary (with graceful fallback to estimated mode).
    billing_cache_dirty = False
    cutoff_cache: dict = {}
    credit_since_cache: dict = {}
    traffic_history_cache: dict = {}
    if isinstance(cached_billing, dict) and cached_billing.get("month_pt") == current_billing_month and cached_billing.get("table") == bq_table:
        if isinstance(cached_billing.get("cutoff_cache"), dict):
            cutoff_cache = dict(cached_billing["cutoff_cache"])
        if isinstance(cached_billing.get("credit_since_cache"), dict):
            credit_since_cache = dict(cached_billing["credit_since_cache"])
        if isinstance(cached_billing.get("traffic_history_cache"), dict):
            traffic_history_cache = dict(cached_billing["traffic_history_cache"])
    if not bq_table:
        billing_summary = {
            "status": "error" if bq_config_error else "not_configured",
            "table": "",
            "month_pt": current_billing_month,
            "error": bq_config_error,
        }
    elif billing_result is not None:
        billing_summary = dict(billing_result)
        if billing_summary.get("status") in ("ok", "table_not_ready"):
            billing_summary.setdefault("synced_at", now_utc.isoformat())
            billing_summary["cutoff_cache"] = cutoff_cache
            billing_summary["credit_since_cache"] = credit_since_cache
            billing_summary["traffic_history_cache"] = traffic_history_cache
            billing_cache_dirty = True
    elif cached_billing is not None and cached_billing.get("month_pt") == current_billing_month and cached_billing.get("table") == bq_table:
        billing_summary = dict(cached_billing)
    else:
        billing_summary = {"status": "table_not_ready", "table": bq_table, "month_pt": current_billing_month}

    billing_status = str(billing_summary.get("status") or "not_configured")
    billing_source = "bigquery" if billing_status == "ok" else "estimated"
    billing_error = str(billing_summary.get("error") or "")

    # Scheme B-Daily calibration (uses only >=24h settled PT midnight anchors).
    calibration_active = False
    calibration_status = "disabled" if not bq_table else ("waiting_billing_table" if billing_status != "ok" else "no_midnight_checkpoint")
    calibration_cutoff_date = ""
    calibration_capped = False
    calibrated_pool_used_bytes = used_bytes
    exempt_hit_bytes = 0
    shared_extra_bytes = 0
    bq_standard_egress_bytes: Optional[int] = None
    bq_other_paid_egress_bytes: Optional[int] = None
    writeback_ok: Optional[bool] = None

    if (
        billing_mod is not None
        and billing_status == "ok"
        and state_ok
        and used_bytes is not None
        and month_utc == current_billing_month
    ):
        cp_month = (ssh_data or {}).get("checkpoints_month", "")
        raw_checkpoints = (ssh_data or {}).get("daily_checkpoints", {}) if cp_month == current_billing_month else {}
        max_usage_dt = billing_mod.parse_rfc3339(billing_summary.get("max_usage_end_time"))
        max_export_dt = billing_mod.parse_rfc3339(billing_summary.get("max_export_time"))
        cutoff_info, sel_reason = billing_mod.select_settled_cutoff(
            raw_checkpoints,
            current_billing_month,
            now_utc,
            max_usage_dt,
            max_export_dt,
            used_bytes,
        )
        if cutoff_info is None:
            calibration_status = sel_reason
        else:
            cutoff_date = cutoff_info["cutoff_date_pt"]
            boundary_utc = cutoff_info["boundary_utc"]
            checkpoint_used = int(cutoff_info["checkpoint_used_bytes"])
            cached_entry = cutoff_cache.get(cutoff_date)
            cutoff_res = None
            if (
                not args.sync_billing
                and isinstance(cached_entry, dict)
                and cached_entry.get("status") == "ok"
                and cached_entry.get("cutoff_boundary_utc") == boundary_utc.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
            ):
                cutoff_res = cached_entry
            else:
                try:
                    cutoff_res = billing_mod.query_cutoff_egress(
                        bq_table,
                        current_billing_month,
                        boundary_utc,
                        project_id=project_id,
                        query_project=project_id,
                        gcloud_bin=GCLOUD_BIN,
                        env=ENV,
                        run_cmd_fn=run_cmd,
                    )
                    if cutoff_res.get("status") == "ok":
                        cutoff_cache[cutoff_date] = cutoff_res
                        billing_summary["cutoff_cache"] = cutoff_cache
                        billing_cache_dirty = True
                except Exception as exc:
                    cutoff_res = {"status": "error", "error": str(exc)}
            if cutoff_res and cutoff_res.get("status") == "ok":
                bq_standard_egress_bytes = int(cutoff_res["bq_standard_egress_bytes"])
                bq_other_paid_egress_bytes = int(cutoff_res["bq_other_paid_egress_bytes"])
                cal = billing_mod.compute_daily_calibration(
                    checkpoint_used,
                    bq_standard_egress_bytes,
                    bq_other_paid_egress_bytes,
                    used_bytes,
                    limit_bytes,
                    max_exempt_ratio=cal_max_ratio,
                )
                calibration_active = True
                calibration_status = "calibrated"
                calibration_cutoff_date = cutoff_date
                calibration_capped = bool(cal["capped"])
                exempt_hit_bytes = int(cal["settled_exempt_bytes"])
                shared_extra_bytes = int(cal["shared_extra_bytes"])
                calibrated_pool_used_bytes = int(cal["effective_used_bytes"])

                if cal_mode == "daily_writeback":
                    existing_cal = (ssh_data or {}).get("vps_calibration")
                    same_on_vps = (
                        isinstance(existing_cal, dict)
                        and existing_cal.get("month_pt") == current_billing_month
                        and existing_cal.get("cutoff_date_pt") == cutoff_date
                        and existing_cal.get("checkpoint_used_bytes") == checkpoint_used
                        and existing_cal.get("exempt_bytes") == exempt_hit_bytes
                        and existing_cal.get("shared_extra_bytes") == shared_extra_bytes
                    )
                    if not same_on_vps:
                        ok_wb, err_wb = write_vps_calibration(
                            current_billing_month,
                            cutoff_date,
                            checkpoint_used,
                            exempt_hit_bytes,
                            shared_extra_bytes,
                            now_utc.strftime("%Y-%m-%dT%H:%M:%SZ"),
                        )
                        writeback_ok = ok_wb
                        if not ok_wb:
                            errors.append(f"calibration_writeback: {err_wb}")
                    else:
                        writeback_ok = True

    # Optional credit-balance anchor ledger (GCP has no public remaining-balance API).
    credit_balance_configured = False
    credit_balance_mode = "unconfigured"
    credit_balance_baseline_val: Optional[float] = None
    credit_balance_as_of_raw = settings["credit_balance_as_of"].strip()
    credit_balance_currency = ""
    credit_balance_consumed_since: Optional[float] = None
    credit_balance_remaining: Optional[float] = None
    raw_bal_str = settings["credit_balance_baseline"].strip()
    if raw_bal_str and credit_balance_as_of_raw:
        try:
            parsed_bal = float(raw_bal_str)
            if math.isfinite(parsed_bal) and parsed_bal >= 0:
                if billing_mod is None:
                    billing_mod = load_billing_module()
                as_of_dt = billing_mod.parse_baseline_as_of(credit_balance_as_of_raw)
                if as_of_dt is not None:
                    credit_balance_configured = True
                    credit_balance_baseline_val = round(parsed_bal, 2)
                    credit_balance_currency = (
                        settings["credit_balance_currency"].strip()
                        or (billing_summary.get("currency") if billing_source == "bigquery" else "")
                        or "USD"
                    ).upper()
                    since_iso = as_of_dt.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
                    if billing_source == "bigquery" and bq_table:
                        promo_res = None
                        if (
                            not args.sync_billing
                            and credit_since_cache.get("status") == "ok"
                            and credit_since_cache.get("since_utc") == since_iso
                        ):
                            promo_res = credit_since_cache
                        else:
                            try:
                                promo_res = billing_mod.query_promotion_credits_since(
                                    bq_table,
                                    as_of_dt,
                                    query_project=project_id,
                                    gcloud_bin=GCLOUD_BIN,
                                    env=ENV,
                                    run_cmd_fn=run_cmd,
                                )
                                if promo_res.get("status") == "ok":
                                    credit_since_cache = dict(promo_res)
                                    billing_summary["credit_since_cache"] = credit_since_cache
                                    billing_cache_dirty = True
                            except Exception:
                                promo_res = None
                        if promo_res and promo_res.get("status") == "ok":
                            by_cur = promo_res.get("by_currency") or {}
                            promo_amt = float(by_cur.get(credit_balance_currency, 0.0)) if by_cur else 0.0
                            bal_calc = billing_mod.compute_credit_balance(parsed_bal, promo_amt)
                            credit_balance_mode = "bq_live"
                            credit_balance_consumed_since = bal_calc["consumed_since"]
                            credit_balance_remaining = bal_calc["remaining"]
                        else:
                            credit_balance_mode = "baseline_only"
                            credit_balance_consumed_since = 0.0
                            credit_balance_remaining = round(parsed_bal, 2)
                    else:
                        credit_balance_mode = "baseline_only"
                        credit_balance_consumed_since = 0.0
                        credit_balance_remaining = round(parsed_bal, 2)
        except Exception:
            pass

    # Build 24h / 7d / 30d traffic history (VPS live ledger + optional BigQuery backfill).
    bq_hist_buckets: list[dict] = []
    if billing_source == "bigquery" and bq_table and billing_mod is not None:
        hist_res = None
        if not args.sync_billing and traffic_history_cache.get("status") == "ok" and isinstance(traffic_history_cache.get("buckets"), list):
            hist_res = traffic_history_cache
        else:
            try:
                hist_res = billing_mod.query_traffic_history(
                    bq_table,
                    project_id=project_id,
                    query_project=project_id,
                    days=35,
                    gcloud_bin=GCLOUD_BIN,
                    env=ENV,
                    run_cmd_fn=run_cmd,
                )
                if hist_res.get("status") == "ok":
                    traffic_history_cache = dict(hist_res)
                    billing_summary["traffic_history_cache"] = traffic_history_cache
                    billing_cache_dirty = True
            except Exception:
                hist_res = traffic_history_cache if traffic_history_cache.get("status") == "ok" else None
        if hist_res and isinstance(hist_res.get("buckets"), list):
            bq_hist_buckets = hist_res["buckets"]

    traffic_history = None
    try:
        if billing_mod is None:
            billing_mod = load_billing_module()
        now_local_for_chart = datetime.now().astimezone()
        traffic_history = billing_mod.build_traffic_history(
            now_local_for_chart,
            vps_hourly_utc=(ssh_data or {}).get("vps_hourly_utc", {}),
            vps_daily_utc=(ssh_data or {}).get("vps_daily_utc", {}),
            daily_checkpoints_pt=(ssh_data or {}).get("daily_checkpoints", {}),
            live_used_bytes=used_bytes if state_ok else None,
            checkpoints_month_pt=(ssh_data or {}).get("checkpoints_month", ""),
            current_month_pt=current_billing_month,
            bq_egress_buckets=bq_hist_buckets,
        )
    except Exception:
        traffic_history = None

    if billing_cache_dirty and bq_table:
        try:
            cache_to_write = dict(billing_summary)
            cache_to_write["schema_version"] = BILLING_CACHE_SCHEMA_VERSION
            cache_to_write.setdefault("updated_iso", datetime.now().astimezone().isoformat())
            cache_to_write["cache_scope"] = {"project_id": project_id, "zone": zone, "instance_name": instance_name}
            atomic_write_json(billing_cache_path, cache_to_write)
        except Exception:
            pass

    calibrated_pool_used_gib = round(calibrated_pool_used_bytes / gib, 4) if calibrated_pool_used_bytes is not None else None
    exempt_hit_gib = round(exempt_hit_bytes / gib, 4) if calibration_active else None
    shared_extra_gib = round(shared_extra_bytes / gib, 4) if calibration_active else None
    bq_standard_egress_gib = round(bq_standard_egress_bytes / gib, 4) if bq_standard_egress_bytes is not None else None
    other_paid_egress_gib = round(bq_other_paid_egress_bytes / gib, 4) if bq_other_paid_egress_bytes is not None else None
    free_pool_gib: Optional[float]
    if network_tier == "STANDARD":
        free_pool_gib = 200.0
    elif network_tier == "PREMIUM":
        free_pool_gib = 0.0
    else:
        free_pool_gib = None
    overage_gib = None
    overage_usd = None
    if used_gib is not None and network_tier in ("STANDARD", "PREMIUM"):
        overage_gib = used_gib if network_tier == "PREMIUM" else max(0.0, used_gib - 200.0)
        overage_rate = 0.23 if network_tier == "PREMIUM" else 0.085
        overage_usd = round(overage_gib * overage_rate, 4)

    has_external_ip = bool(nat_ip) or (addr_ok and static_ip_count > 0)
    effective_start = month_start
    ct_raw = (inst_data or {}).get("creationTimestamp")
    if ct_raw:
        ct_dt = parse_rfc3339(ct_raw, errors)
        if ct_dt:
            ct_dt = ct_dt.astimezone(timezone.utc)
            if ct_dt > effective_start:
                effective_start = ct_dt
    hours_ip_elapsed = max(0.0, (now_utc - effective_start).total_seconds() / 3600.0)
    if inst_data is None:
        est_ip_usd_so_far = None
        est_ip_usd_full_month = None
    else:
        est_ip_usd_so_far = round((hours_ip_elapsed * 0.005) if has_external_ip else 0.0, 2)
        est_ip_usd_full_month = round((hours_in_month * 0.005) if has_external_ip else 0.0, 2)
    if addr_ok:
        est_unused_ip_usd_so_far = round(unused_static_ip_count * hours_ip_elapsed * 0.01, 2)
        est_unused_ip_usd_full_month = round(unused_static_ip_count * hours_in_month * 0.01, 2)
    else:
        est_unused_ip_usd_so_far = None
        est_unused_ip_usd_full_month = None
    overage_display = round(overage_usd, 2) if overage_usd is not None else None
    if (
        est_ip_usd_so_far is not None and est_unused_ip_usd_so_far is not None
        and overage_display is not None
    ):
        est_total_gross_usd = round(est_ip_usd_so_far + est_unused_ip_usd_so_far + overage_display, 2)
    else:
        est_total_gross_usd = None

    alerts: list[str] = []
    if inst_data is None:
        alerts.append("无法查询虚拟机实例状态，红线体检不完整（请检查 errors）")
    if not disks_ok:
        alerts.append("无法查询全部磁盘信息，红线体检不完整")
    if not addr_ok:
        alerts.append("无法查询静态 IP 列表，静态 IP 与闲置计费未知")
    if not snap_ok:
        alerts.append("无法查询快照列表，快照红线未知")
    if vm_status != "RUNNING":
        alerts.append(f"虚拟机未运行（当前：{vm_status}）")
    if inst_data is not None:
        if not free_region_ok:
            alerts.append(f"当前区域 {region} 不在 Always Free 美国免费区，会产生算力费用")
        if machine_type != "e2-micro":
            alerts.append(f"机型不是 e2-micro（当前：{machine_type}），将产生算力费用")
        if provisioning_model != "STANDARD" or preemptible:
            alerts.append(f"调度模式不是非抢占标准型（当前：{provisioning_model}）")
    if network_tier == "PREMIUM":
        alerts.append("PREMIUM 层从第 1 字节计费：按公开高价 $0.23/GiB 估算，无 200 GiB 免费池")
    elif inst_data is not None and vm_status == "RUNNING" and network_tier != "STANDARD":
        alerts.append(f"网络层级不是 STANDARD（当前：{network_tier}），小心高价流量费")
    elif inst_data is not None and vm_status != "RUNNING" and network_tier not in ("STANDARD", "NONE"):
        alerts.append(f"网络层级不是 STANDARD（当前：{network_tier}），小心高价流量费")
    if disks_ok and not disk_free_ok:
        alerts.append(f"硬盘类型或总容量超标（当前：{disk_size_gb or 0}GB {disk_type}），可能收费")
    if addr_ok and unused_static_ip_count > 0:
        alerts.append(f"存在 {unused_static_ip_count} 个闲置静态 IP（$0.01/小时双倍计费）")
    if snap_ok and snapshot_count > 0:
        alerts.append(f"存在 {snapshot_count} 个硬盘快照（额外存储收费）")
    if tripped == 1 and xui_active is True:
        alerts.append("已达熔断线但 X-UI 仍在运行，请确认是否已人工解锁或立即排查")
    elif tripped == 1 and xui_active is False:
        alerts.append(f"已达 {limit_gib:.0f} GiB 断网线，已确认代理停用（下个计费月·太平洋时间 1 号自动恢复）")
    elif tripped == 1:
        alerts.append(f"已达 {limit_gib:.0f} GiB 断网线，但无法确认 X-UI 是否已停止")
    elif warned == 1 or (used_gib is not None and warn_gib > 0 and used_gib >= warn_gib):
        rem = max(0.0, limit_gib - (used_gib or 0.0))
        alerts.append(f"已达 {warn_gib:.0f} GiB 预警线，剩余可用约 {rem:.2f} GiB（达 {limit_gib:.0f} GiB 将自动断代理）")
    if restore_pending == 1:
        alerts.append("跨月自动恢复待重试，请检查 gcp-egress-guard 恢复状态")
    if clock_warning:
        alerts.append(clock_warning)
    if calibration_active and shared_extra_bytes > 0:
        alerts.append(
            f"检测到同结算账号跨机共享 200 GiB Standard 池：他机多占 {shared_extra_gib:.2f} GiB，已反向收紧可用额度"
        )
    if (
        calibration_active
        and calibrated_pool_used_gib is not None
        and tripped != 1
        and warned != 1
        and not (used_gib is not None and warn_gib > 0 and used_gib >= warn_gib)
        and warn_gib > 0
        and calibrated_pool_used_gib >= warn_gib
    ):
        rem = max(0.0, limit_gib - calibrated_pool_used_gib)
        alerts.append(f"校准后占池已达 {warn_gib:.0f} GiB 预警线（含跨机共享池），剩余约 {rem:.2f} GiB")
    if vm_status == "RUNNING" and ssh_data is None:
        alerts.append("IAP SSH 或流量状态采集失败；真实用量未知，不以缓存或 0 GiB 代替")
    elif vm_status == "RUNNING" and not state_ok:
        alerts.append("IAP SSH 已连通，但状态文件缺失、权限不足或损坏；真实用量未知")
    if vm_status == "RUNNING" and state_ok:
        if tripped == 0 and xui_active is False:
            alerts.append("服务器内 3X-UI 服务未处于 active")
        elif tripped == 0 and xui_active is None:
            alerts.append("无法确认 3X-UI 服务状态")
        if guard_active is False:
            alerts.append("服务器内熔断守护服务未处于 active")
        elif guard_active is None:
            alerts.append("无法确认熔断守护服务状态")

    health_ok = len(alerts) == 0 and len(errors) == 0
    if tripped == 1 or vm_status in ("TERMINATED", "STOPPED") or (
        vm_status != "RUNNING" and inst_data is not None
    ):
        status = "critical"
    elif used_gib is None or inst_data is None:
        status = "unknown"
    else:
        status = "warning" if alerts else "ok"
    now_local = datetime.now().astimezone()

    payload = {
        "updated_at": now_local.strftime("%Y-%m-%d %H:%M:%S"),
        "updated_iso": now_local.isoformat(),
        "project_id": project_id,
        "zone": zone,
        "region": region,
        "free_region_ok": free_region_ok,
        "instance_name": instance_name,
        "billing_account": billing_account,
        "vm_status": vm_status,
        "machine_type": machine_type,
        "provisioning_model": provisioning_model,
        "network_tier": network_tier,
        "external_ip": nat_ip or static_ip_addr,
        "static_ip": static_ip_addr,
        "static_ip_count": static_ip_count,
        "unused_static_ip_count": unused_static_ip_count,
        "disk_type": disk_type,
        "disk_size_gb": disk_size_gb,
        "snapshot_count": snapshot_count,
        "addr_snap_ok": addr_ok and snap_ok,
        "addr_ok": addr_ok,
        "snap_ok": snap_ok,
        "disks_ok": disks_ok,
        "ssh_ok": ssh_ok,
        "state_ok": state_ok,
        "xui_active": xui_active,
        "guard_active": guard_active,
        "month_utc": month_utc,
        "used_bytes": used_bytes,
        "used_gib": used_gib,
        "warn_bytes": warn_bytes,
        "warn_gib": warn_gib,
        "limit_bytes": limit_bytes,
        "limit_gib": limit_gib,
        "free_pool_gib": free_pool_gib,
        "days_until_utc_reset": round(days_until_utc_reset, 1),
        "mem_used_mb": mem_used_mb,
        "mem_total_mb": mem_total_mb,
        "swap_used_mb": swap_used_mb,
        "swap_total_mb": swap_total_mb,
        "warned": warned,
        "tripped": tripped,
        "restore_pending": restore_pending,
        "overage_gib": round(overage_gib, 3) if overage_gib is not None else None,
        "overage_usd": overage_display,
        "est_ip_usd_so_far": est_ip_usd_so_far,
        "est_ip_usd_full_month": est_ip_usd_full_month,
        "est_unused_ip_usd_so_far": est_unused_ip_usd_so_far,
        "est_unused_ip_usd_full_month": est_unused_ip_usd_full_month,
        "est_total_gross_usd": est_total_gross_usd,
        "billing_source": billing_source,
        "billing_status": billing_status,
        "billing_error": billing_error,
        "billing_table": bq_table,
        "billing_synced_at": billing_summary.get("synced_at", ""),
        "billing_currency": billing_summary.get("currency", "") if billing_source == "bigquery" else "",
        "billing_gross_cost": billing_summary.get("gross_cost") if billing_source == "bigquery" else None,
        "billing_free_tier_credit": billing_summary.get("free_tier_credit") if billing_source == "bigquery" else None,
        "billing_promotion_credit": billing_summary.get("promotion_credit") if billing_source == "bigquery" else None,
        "billing_other_credit": billing_summary.get("other_credit") if billing_source == "bigquery" else None,
        "billing_net_cost": billing_summary.get("net_cost") if billing_source == "bigquery" else None,
        "billing_ipv4_billed": billing_summary.get("ipv4_billed") if billing_source == "bigquery" else None,
        "billing_max_usage_end_time": billing_summary.get("max_usage_end_time", "") if billing_source == "bigquery" else "",
        "billing_max_export_time": billing_summary.get("max_export_time", "") if billing_source == "bigquery" else "",
        "billing_sku_items": (billing_summary.get("sku_items") or [])[:30] if billing_source == "bigquery" else [],
        "calibration_mode": cal_mode,
        "calibration_max_exempt_ratio": cal_max_ratio,
        "calibration_active": calibration_active,
        "calibration_status": calibration_status,
        "calibration_cutoff_date": calibration_cutoff_date,
        "calibration_capped": calibration_capped,
        "calibration_writeback_ok": writeback_ok,
        "raw_nic_used_gib": used_gib,
        "calibrated_pool_used_bytes": calibrated_pool_used_bytes if calibration_active else used_bytes,
        "calibrated_pool_used_gib": calibrated_pool_used_gib if calibration_active else used_gib,
        "exempt_hit_bytes": exempt_hit_bytes if calibration_active else None,
        "exempt_hit_gib": exempt_hit_gib,
        "shared_extra_bytes": shared_extra_bytes if calibration_active else None,
        "shared_extra_gib": shared_extra_gib,
        "bq_standard_egress_gib": bq_standard_egress_gib,
        "other_paid_egress_gib": other_paid_egress_gib,
        "credit_note": settings["credit_note"],
        "credit_balance_configured": credit_balance_configured,
        "credit_balance_mode": credit_balance_mode,
        "credit_balance_baseline": credit_balance_baseline_val,
        "credit_balance_as_of": credit_balance_as_of_raw if credit_balance_configured else "",
        "credit_balance_currency": credit_balance_currency,
        "credit_balance_consumed_since": credit_balance_consumed_since,
        "credit_balance_remaining": credit_balance_remaining,
        "traffic_history": traffic_history,
        "cache_scope": {"project_id": project_id, "zone": zone, "instance_name": instance_name},
        "status": status,
        "health_ok": health_ok,
        "alerts": alerts,
        "errors": errors,
    }

    atomic_write_json(CACHE_FILE, payload)
    print(json.dumps(payload, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

#!/usr/bin/env python3
"""Collect real-time GCP Always Free VPS status, egress usage, and cost estimates."""

from __future__ import annotations

import concurrent.futures
import json
import os
import re
import shutil
import subprocess
import tempfile
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path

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
ENV["PATH"] = os.pathsep.join([
    str(Path(GCLOUD_BIN).parent) if "/" in GCLOUD_BIN else "",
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


def parse_kv_file(path: Path) -> dict[str, str]:
    data: dict[str, str] = {}
    if not path.exists():
        return data
    for raw in path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        k = k.strip()
        v = v.strip()
        if len(v) >= 2 and ((v[0] == '"' and v[-1] == '"') or (v[0] == "'" and v[-1] == "'")):
            v = v[1:-1]
        data[k] = v
    return data


def load_settings() -> dict[str, str]:
    cfg = parse_kv_file(CONFIG_FILE)
    cred = parse_kv_file(CRED_FILE)
    merged = {**cfg, **cred}
    return {
        "project_id": merged.get("GCP_PROJECT_ID", ""),
        "billing_account": merged.get("GCP_BILLING_ACCOUNT_ID", ""),
        "zone": merged.get("GCP_ZONE", "us-west1-b"),
        "instance_name": merged.get("VM_NAME", ""),
        "credit_note": cfg.get("CREDIT_NOTE", "Always Free + 可选月度赠金"),
        "warn_gib_cfg": cfg.get("WARN_GIB", "190"),
        "limit_gib_cfg": cfg.get("LIMIT_GIB", "200"),
    }


def run_cmd(cmd: list[str], timeout: int = 25) -> tuple[int, str, str]:
    proc = subprocess.run(cmd, capture_output=True, text=True, env=ENV, timeout=timeout)
    return proc.returncode, proc.stdout.strip(), proc.stderr.strip()


def fetch_instance(project_id: str, zone: str, instance_name: str) -> dict:
    rc, out, err = run_cmd([
        GCLOUD_BIN, "compute", "instances", "describe", instance_name,
        f"--zone={zone}", f"--project={project_id}", "--format=json",
    ])
    if rc != 0:
        raise RuntimeError(f"instance describe failed: {err}")
    return json.loads(out)


def fetch_disk(project_id: str, zone: str, instance_name: str) -> dict:
    rc, out, err = run_cmd([
        GCLOUD_BIN, "compute", "disks", "describe", instance_name,
        f"--zone={zone}", f"--project={project_id}", "--format=json",
    ])
    if rc != 0:
        raise RuntimeError(f"disk describe failed: {err}")
    return json.loads(out)


def fetch_addresses_and_snapshots(project_id: str) -> tuple[list, list]:
    rc1, out1, err1 = run_cmd([
        GCLOUD_BIN, "compute", "addresses", "list",
        f"--project={project_id}", "--format=json",
    ], timeout=15)
    if rc1 != 0:
        raise RuntimeError(f"addresses list failed: {err1}")
    rc2, out2, err2 = run_cmd([
        GCLOUD_BIN, "compute", "snapshots", "list",
        f"--project={project_id}", "--format=json",
    ], timeout=15)
    if rc2 != 0:
        raise RuntimeError(f"snapshots list failed: {err2}")
    return json.loads(out1), json.loads(out2)


def fetch_vps_ssh(default_warn_bytes: int, default_limit_bytes: int) -> dict:
    if not SSH_CONFIG.exists():
        raise RuntimeError(f"ssh_config missing: {SSH_CONFIG}")
    remote_cmd = (
        "sudo cat /var/lib/gcp-egress-guard/state; "
        "echo '---CONF---'; "
        "sudo grep -E '^(WARN_BYTES|LIMIT_BYTES)=' /etc/gcp-egress-guard.conf || true; "
        "echo '---MEM---'; "
        "free -m; "
        "echo '---SVC---'; "
        "echo XUI=$(systemctl is-active x-ui 2>/dev/null || echo unknown); "
        "echo GUARD=$(systemctl is-active gcp-egress-guard.timer 2>/dev/null || echo unknown)"
    )
    last_err = "ssh failed"
    rc = 1
    out = ""
    for attempt in range(2):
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
        if attempt == 0:
            time.sleep(1.0)
    if rc != 0:
        raise RuntimeError(last_err)

    info: dict = {
        "month_utc": "",
        "used_bytes": 0,
        "warn_bytes": default_warn_bytes,
        "limit_bytes": default_limit_bytes,
        "warned": 0,
        "tripped": 0,
        "mem_used_mb": 0,
        "mem_total_mb": 0,
        "swap_used_mb": 0,
        "swap_total_mb": 0,
        "xui_active": False,
        "guard_active": False,
    }
    section = "STATE"
    for line in out.splitlines():
        line = line.strip()
        if line == "---CONF---":
            section = "CONF"
            continue
        if line == "---MEM---":
            section = "MEM"
            continue
        if line == "---SVC---":
            section = "SVC"
            continue
        if section == "STATE" and "=" in line:
            k, v = line.split("=", 1)
            if k == "MONTH_UTC":
                info["month_utc"] = v
            elif k == "USED_BYTES" and v.isdigit():
                info["used_bytes"] = int(v)
            elif k == "WARNED" and v.isdigit():
                info["warned"] = int(v)
            elif k == "TRIPPED" and v.isdigit():
                info["tripped"] = int(v)
        elif section == "CONF" and line.startswith("WARN_BYTES="):
            val = line.split("=", 1)[1].strip()
            if val.isdigit():
                info["warn_bytes"] = int(val)
        elif section == "CONF" and line.startswith("LIMIT_BYTES="):
            val = line.split("=", 1)[1].strip()
            if val.isdigit():
                info["limit_bytes"] = int(val)
        elif section == "MEM":
            if line.startswith("Mem:"):
                parts = re.split(r"\s+", line)
                if len(parts) >= 3:
                    info["mem_total_mb"] = int(parts[1])
                    info["mem_used_mb"] = int(parts[2])
            elif line.startswith("Swap:"):
                parts = re.split(r"\s+", line)
                if len(parts) >= 3:
                    info["swap_total_mb"] = int(parts[1])
                    info["swap_used_mb"] = int(parts[2])
        elif section == "SVC":
            if line.startswith("XUI="):
                info["xui_active"] = (line.split("=", 1)[1] == "active")
            elif line.startswith("GUARD="):
                info["guard_active"] = (line.split("=", 1)[1] == "active")
    return info


def atomic_write_json(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=".status.", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, indent=2)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp_name, path)
    finally:
        if os.path.exists(tmp_name):
            os.unlink(tmp_name)


def main() -> int:
    settings = load_settings()
    now_utc = datetime.now(timezone.utc)
    month_start = now_utc.replace(day=1, hour=0, minute=0, second=0, microsecond=0)
    next_month_start = (month_start + timedelta(days=32)).replace(day=1)
    hours_in_month = (next_month_start - month_start).total_seconds() / 3600.0
    days_until_utc_reset = max(0.0, (next_month_start - now_utc).total_seconds() / 86400.0)

    warn_gib_default = float(settings["warn_gib_cfg"] or 190)
    limit_gib_default = float(settings["limit_gib_cfg"] or 200)
    default_warn_bytes = int(warn_gib_default * (1024 ** 3))
    default_limit_bytes = int(limit_gib_default * (1024 ** 3))

    project_id = settings["project_id"]
    zone = settings["zone"]
    instance_name = settings["instance_name"]
    billing_account = settings["billing_account"]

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
            "vm_status": "UNCONFIGURED",
            "machine_type": "-",
            "provisioning_model": "-",
            "network_tier": "-",
            "external_ip": "未部署",
            "static_ip": "",
            "static_ip_count": 0,
            "unused_static_ip_count": 0,
            "disk_type": "-",
            "disk_size_gb": 0,
            "snapshot_count": 0,
            "ssh_ok": False,
            "xui_active": False,
            "guard_active": False,
            "month_utc": now_utc.strftime("%Y-%m"),
            "used_bytes": 0,
            "used_gib": 0.0,
            "warn_bytes": default_warn_bytes,
            "warn_gib": warn_gib_default,
            "limit_bytes": default_limit_bytes,
            "limit_gib": limit_gib_default,
            "free_pool_gib": 200.0,
            "days_until_utc_reset": round(days_until_utc_reset, 1),
            "mem_used_mb": 0,
            "mem_total_mb": 0,
            "swap_used_mb": 0,
            "swap_total_mb": 0,
            "warned": 0,
            "tripped": 0,
            "overage_gib": 0.0,
            "overage_usd": 0.0,
            "est_ip_usd_so_far": 0.0,
            "est_ip_usd_full_month": 0.0,
            "est_total_gross_usd": 0.0,
            "credit_note": settings["credit_note"],
            "health_ok": False,
            "alerts": ["尚未运行 deploy.sh 完成初始化配置"],
            "errors": [],
        }
        atomic_write_json(CACHE_FILE, payload)
        print(json.dumps(payload, ensure_ascii=False, indent=2))
        return 0

    errors: list[str] = []
    inst_data = disk_data = None
    addrs_data: list = []
    snaps_data: list = []
    ssh_data: dict | None = None
    addr_snap_failed = False

    # Pre-warm gcloud auth/token serially before launching concurrent gcloud + IAP SSH
    try:
        inst_data = fetch_instance(project_id, zone, instance_name)
    except Exception as exc:
        errors.append(f"instance: {exc}")

    disk_name = instance_name
    if inst_data:
        disks = inst_data.get("disks", [])
        if disks and isinstance(disks[0], dict):
            src = disks[0].get("source", "")
            if src:
                disk_name = src.rsplit("/", 1)[-1]

    with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
        f_disk = pool.submit(fetch_disk, project_id, zone, disk_name)
        f_addr_snap = pool.submit(fetch_addresses_and_snapshots, project_id)
        f_ssh = pool.submit(fetch_vps_ssh, default_warn_bytes, default_limit_bytes)

        for name, fut, wait_sec in [
            ("disk", f_disk, 25),
            ("addr_snap", f_addr_snap, 32),
            ("ssh", f_ssh, 55),
        ]:
            try:
                res = fut.result(timeout=wait_sec)
                if name == "disk":
                    disk_data = res
                elif name == "addr_snap":
                    addrs_data, snaps_data = res
                elif name == "ssh":
                    ssh_data = res
            except Exception as exc:
                errors.append(f"{name}: {exc}")
                if name == "addr_snap":
                    addr_snap_failed = True

    prev_cache: dict = {}
    if CACHE_FILE.exists():
        try:
            prev_cache = json.loads(CACHE_FILE.read_text(encoding="utf-8"))
        except Exception:
            prev_cache = {}

    vm_status = (inst_data or {}).get("status", prev_cache.get("vm_status", "UNKNOWN"))
    machine_type = (inst_data or {}).get("machineType", "").split("/")[-1] or prev_cache.get("machine_type", "unknown")
    scheduling = (inst_data or {}).get("scheduling", {})
    preemptible = bool(scheduling.get("preemptible", False))
    provisioning_model = scheduling.get("provisioningModel", "UNKNOWN") if inst_data else prev_cache.get("provisioning_model", "UNKNOWN")
    region = zone.rsplit("-", 1)[0] if "-" in zone else zone
    free_region_ok = region in FREE_REGIONS

    nat_ip = prev_cache.get("external_ip", "")
    network_tier = prev_cache.get("network_tier", "UNKNOWN")
    if inst_data is not None:
        nat_ip = ""
        network_tier = "NONE"
        nics = inst_data.get("networkInterfaces", [])
        if nics:
            acs = nics[0].get("accessConfigs", [])
            if acs:
                nat_ip = acs[0].get("natIP", "")
                network_tier = acs[0].get("networkTier", "UNKNOWN")

    disk_type = (disk_data or {}).get("type", "").split("/")[-1] or prev_cache.get("disk_type", "unknown")
    disk_size_gb = int((disk_data or {}).get("sizeGb", prev_cache.get("disk_size_gb", 0)) or 0)

    static_ips = [a for a in addrs_data if a.get("status") == "IN_USE"]
    unused_static_ips = [a for a in addrs_data if a.get("status") != "IN_USE"]
    static_ip_addr = static_ips[0].get("address", "") if static_ips else ""
    static_ip_count = len(static_ips)
    unused_static_ip_count = len(unused_static_ips)
    snapshot_count = len(snaps_data)

    current_month_utc = now_utc.strftime("%Y-%m")
    ssh_ok = ssh_data is not None
    if ssh_data is not None:
        raw_month = ssh_data["month_utc"] or current_month_utc
        if raw_month != current_month_utc:
            month_utc = current_month_utc
            used_bytes = 0
            warned = 0
            tripped = 0
        else:
            month_utc = raw_month
            used_bytes = ssh_data["used_bytes"]
            warned = ssh_data["warned"]
            tripped = ssh_data["tripped"]
        warn_bytes = ssh_data["warn_bytes"]
        limit_bytes = ssh_data["limit_bytes"]
        mem_used_mb = ssh_data["mem_used_mb"]
        mem_total_mb = ssh_data["mem_total_mb"]
        swap_used_mb = ssh_data["swap_used_mb"]
        swap_total_mb = ssh_data["swap_total_mb"]
        xui_active = ssh_data["xui_active"]
        guard_active = ssh_data["guard_active"]
    else:
        same_month = prev_cache.get("month_utc") == current_month_utc
        month_utc = current_month_utc
        used_bytes = int(prev_cache.get("used_bytes", 0)) if same_month else 0
        warn_bytes = int(prev_cache.get("warn_bytes", default_warn_bytes))
        limit_bytes = int(prev_cache.get("limit_bytes", default_limit_bytes))
        warned = int(prev_cache.get("warned", 0)) if same_month else 0
        tripped = int(prev_cache.get("tripped", 0)) if same_month else 0
        mem_used_mb = 0
        mem_total_mb = int(prev_cache.get("mem_total_mb", 0))
        swap_used_mb = 0
        swap_total_mb = int(prev_cache.get("swap_total_mb", 0))
        xui_active = False
        guard_active = False

    gib = float(1024 ** 3)
    used_gib = round(used_bytes / gib, 4)
    warn_gib = round(warn_bytes / gib, 2)
    limit_gib = round(limit_bytes / gib, 2)
    free_pool_gib = 200.0
    overage_gib = max(0.0, used_gib - free_pool_gib)
    overage_rate = 0.085
    overage_usd = round(overage_gib * overage_rate, 4)

    has_external_ip = bool(nat_ip) or static_ip_count > 0
    effective_start = month_start
    ct_raw = (inst_data or {}).get("creationTimestamp")
    if ct_raw:
        try:
            ct_dt = datetime.fromisoformat(ct_raw).astimezone(timezone.utc)
            if ct_dt > effective_start:
                effective_start = ct_dt
        except Exception:
            pass
    hours_ip_elapsed = max(0.0, (now_utc - effective_start).total_seconds() / 3600.0)
    est_ip_usd_so_far = round((hours_ip_elapsed * 0.005) if has_external_ip else 0.0, 2)
    est_ip_usd_full_month = round((hours_in_month * 0.005) if (vm_status == "RUNNING" or static_ip_count > 0) else 0.0, 2)
    est_unused_ip_usd_full_month = round(unused_static_ip_count * hours_in_month * 0.01, 2)
    est_total_gross_usd = round(est_ip_usd_full_month + est_unused_ip_usd_full_month + overage_usd, 2)

    alerts: list[str] = []
    if inst_data is None:
        alerts.append("无法查询虚拟机实例状态，红线体检不完整（请检查 errors）")
    if disk_data is None:
        alerts.append("无法查询磁盘信息，红线体检不完整")
    if addr_snap_failed:
        alerts.append("无法查询静态 IP 或快照列表，红线体检不完整")
    if vm_status != "RUNNING":
        alerts.append(f"虚拟机未运行（当前：{vm_status}）")
    if not free_region_ok:
        alerts.append(f"当前区域 {region} 不在 Always Free 美国免费区，会产生算力费用")
    if machine_type != "e2-micro":
        alerts.append(f"机型不是 e2-micro（当前：{machine_type}），将产生算力费用")
    if provisioning_model != "STANDARD" or preemptible:
        alerts.append(f"调度模式不是非抢占标准型（当前：{provisioning_model}）")
    if vm_status == "RUNNING" and network_tier != "STANDARD":
        alerts.append(f"网络层级不是 STANDARD（当前：{network_tier}），小心高价流量费")
    elif vm_status != "RUNNING" and network_tier not in ("STANDARD", "NONE"):
        alerts.append(f"网络层级不是 STANDARD（当前：{network_tier}），小心高价流量费")
    if disk_type != "pd-standard" or disk_size_gb > 30:
        alerts.append(f"硬盘超标（当前：{disk_size_gb}GB {disk_type}），可能收费")
    if unused_static_ip_count > 0:
        alerts.append(f"存在 {unused_static_ip_count} 个闲置静态 IP（$0.01/小时双倍计费）")
    if snapshot_count > 0:
        alerts.append(f"存在 {snapshot_count} 个硬盘快照（额外存储收费）")
    if tripped == 1:
        alerts.append(f"已达 {limit_gib:.0f} GiB 断网线，已自动停用代理（下月 UTC 1 号自动恢复）")
    elif warned == 1 or (warn_gib > 0 and used_gib >= warn_gib):
        rem = max(0.0, limit_gib - used_gib)
        alerts.append(f"已达 {warn_gib:.0f} GiB 预警线，剩余可用约 {rem:.2f} GiB（达 {limit_gib:.0f} GiB 将自动断代理）")
    if vm_status == "RUNNING" and not ssh_ok:
        alerts.append("IAP SSH 暂时未连上，当前展示为最近缓存流量")
    if vm_status == "RUNNING" and ssh_ok and ((tripped == 0 and not xui_active) or not guard_active):
        alerts.append("服务器内 3X-UI 或熔断守护服务未处于 active")

    health_ok = len(alerts) == 0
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
        "ssh_ok": ssh_ok,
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
        "overage_gib": round(overage_gib, 3),
        "overage_usd": overage_usd,
        "est_ip_usd_so_far": est_ip_usd_so_far,
        "est_ip_usd_full_month": est_ip_usd_full_month,
        "est_total_gross_usd": est_total_gross_usd,
        "credit_note": settings["credit_note"],
        "health_ok": health_ok,
        "alerts": alerts,
        "errors": errors,
    }

    atomic_write_json(CACHE_FILE, payload)
    print(json.dumps(payload, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

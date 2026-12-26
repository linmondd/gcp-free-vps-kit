#!/usr/bin/env python3
"""BigQuery Cloud Billing Export helper and Scheme B-Daily calibration math.

Uses only Python 3.9+ stdlib, gcloud (for short-lived OAuth access tokens), and
curl (supporting http/https/socks5/socks5h via HTTPS_PROXY/HTTP_PROXY).
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Callable, Optional

try:
    from zoneinfo import ZoneInfo

    BILLING_TZ = ZoneInfo("America/Los_Angeles")
except Exception:  # pragma: no cover - minimal environments without tzdata
    BILLING_TZ = timezone(timedelta(hours=-8))

REPO_ROOT = Path(os.environ.get("GCP_VPS_KIT_ROOT") or Path(__file__).resolve().parents[1]).resolve()
GIB = 1024 ** 3
IPV4_SKU_ID = "C054-7F72-A02E"
HARD_MAX_EXEMPT_RATIO = 0.25

_DATASET_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]{0,1023}$")
_TABLE_FQN_RE = re.compile(r"^[a-z][-a-z0-9]{4,29}\.[A-Za-z_][A-Za-z0-9_]{0,1023}\.[A-Za-z_][A-Za-z0-9_]{0,1023}$")
_PROJECT_RE = re.compile(r"^[a-z][-a-z0-9]{4,28}[a-z0-9]$")
_BILLING_ID_RE = re.compile(r"^[A-Z0-9]{6}-[A-Z0-9]{6}-[A-Z0-9]{6}$")
_MONTH_RE = re.compile(r"^\d{4}-(0[1-9]|1[0-2])$")
_DATE_RE = re.compile(r"^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$")

_BYTE_UNIT_FACTORS = {
    "byte": 1.0,
    "bytes": 1.0,
    "b": 1.0,
    "kib": float(1024),
    "kibibyte": float(1024),
    "kibibytes": float(1024),
    "kb": 1000.0,
    "kilobyte": 1000.0,
    "kilobytes": 1000.0,
    "mib": float(1024 ** 2),
    "mebibyte": float(1024 ** 2),
    "mebibytes": float(1024 ** 2),
    "mb": 1000.0 ** 2,
    "megabyte": 1000.0 ** 2,
    "megabytes": 1000.0 ** 2,
    "gib": float(1024 ** 3),
    "gibibyte": float(1024 ** 3),
    "gibibytes": float(1024 ** 3),
    "gb": 1000.0 ** 3,
    "gigabyte": 1000.0 ** 3,
    "gigabytes": 1000.0 ** 3,
    "tib": float(1024 ** 4),
    "tebibyte": float(1024 ** 4),
    "tebibytes": float(1024 ** 4),
    "tb": 1000.0 ** 4,
    "terabyte": 1000.0 ** 4,
    "terabytes": 1000.0 ** 4,
}


def validate_dataset_id(dataset: str) -> str:
    value = (dataset or "").strip()
    if not _DATASET_RE.match(value):
        raise ValueError(f"invalid BigQuery dataset ID: {dataset!r}")
    return value


def validate_table_fqn(table: str) -> str:
    value = (table or "").strip().strip("`")
    if not _TABLE_FQN_RE.match(value):
        raise ValueError(f"invalid BigQuery table FQN: {table!r} (expected project.dataset.table)")
    return value


def validate_project_id(project_id: str) -> str:
    value = (project_id or "").strip()
    if not _PROJECT_RE.match(value):
        raise ValueError(f"invalid GCP project ID: {project_id!r}")
    return value


def validate_month_pt(month_pt: str) -> str:
    value = (month_pt or "").strip()
    if not _MONTH_RE.match(value):
        raise ValueError(f"invalid billing month: {month_pt!r} (expected YYYY-MM)")
    return value


def resolve_billing_table(project_id: str, billing_account: str, dataset: str, table: str) -> str:
    explicit = (table or "").strip().strip("`")
    if explicit:
        return validate_table_fqn(explicit)
    ds = (dataset or "").strip()
    proj = (project_id or "").strip()
    ba = (billing_account or "").strip()
    if not ds or not proj or not ba:
        return ""
    validate_project_id(proj)
    validate_dataset_id(ds)
    if not _BILLING_ID_RE.match(ba):
        raise ValueError("invalid GCP_BILLING_ACCOUNT_ID format (expected XXXXXX-XXXXXX-XXXXXX)")
    return f"{proj}.{ds}.gcp_billing_export_v1_{ba.replace('-', '_')}"


def find_gcloud() -> str:
    extra_bins = [
        "/opt/homebrew/share/google-cloud-sdk/bin",
        "/usr/local/share/google-cloud-sdk/bin",
        str(Path.home() / "google-cloud-sdk/bin"),
        "/snap/bin",
    ]
    search_path = os.pathsep.join(extra_bins + [os.environ.get("PATH", ""), "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"])
    found = shutil.which("gcloud", path=search_path)
    if found:
        return found
    for d in extra_bins:
        cand = Path(d) / "gcloud"
        if cand.exists() and os.access(cand, os.X_OK):
            return str(cand)
    return "gcloud"


def clean_config_value(value: str) -> str:
    value = value.strip()
    if value[:1] in ("'", '"'):
        quote = value[0]
        end = value.find(quote, 1)
        return value[1:end] if end > 0 else value[1:]
    value = re.split(r"\s+#", value, maxsplit=1)[0]
    return value.strip()


def parse_kv_file(path: Path) -> dict[str, str]:
    data: dict[str, str] = {}
    if not path.exists():
        return data
    for raw in path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = raw.strip().strip("\r")
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        key = key.strip()
        if key:
            data[key] = clean_config_value(value)
    return data


def build_proxy_env(config_path: Optional[Path] = None, base_env: Optional[dict[str, str]] = None) -> dict[str, str]:
    env = dict(base_env if base_env is not None else os.environ)
    cfg = parse_kv_file(config_path) if config_path else {}
    proxy = (
        cfg.get("PROXY_URL")
        or env.get("PROXY_URL", "").strip()
        or env.get("GCP_VPS_PROXY_URL", "").strip()
    ).strip()
    if proxy:
        if not re.match(r"^(https?|socks5h?)://[^\s\"'\\]+$", proxy):
            raise ValueError("invalid PROXY_URL")
        for key in ("HTTPS_PROXY", "HTTP_PROXY", "https_proxy", "http_proxy"):
            env[key] = proxy
    return env


def parse_rfc3339(value: Optional[str]) -> Optional[datetime]:
    if not value:
        return None
    text = str(value).strip()
    if not text:
        return None
    # BigQuery TIMESTAMP values sometimes arrive as epoch float strings in JSON rows.
    if re.match(r"^-?\d+(\.\d+)?$", text):
        try:
            return datetime.fromtimestamp(float(text), tz=timezone.utc)
        except (OSError, OverflowError, ValueError):
            return None
    if text.endswith(("Z", "z")):
        text = text[:-1] + "+00:00"
    elif re.search(r"\s+UTC$", text, flags=re.IGNORECASE):
        text = re.sub(r"\s+UTC$", "+00:00", text, flags=re.IGNORECASE)
    elif re.search(r"[+-]\d{2}$", text):
        text = text + ":00"
    match = re.search(r"\.(\d+)([+-]\d{2}:\d{2})?$", text)
    if match:
        fraction = (match.group(1) + "000000")[:6]
        text = text[:match.start(1)] + fraction + text[match.end(1):]
    try:
        parsed = datetime.fromisoformat(text)
    except ValueError:
        return None
    if parsed.tzinfo is None:
        return None
    return parsed.astimezone(timezone.utc)


def _default_run_cmd(cmd: list[str], env: dict[str, str], timeout: float = 30.0, stdin_text: Optional[str] = None) -> tuple[int, str, str]:
    proc = subprocess.run(
        cmd,
        input=stdin_text,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        env=env,
        timeout=timeout,
    )
    return proc.returncode, proc.stdout, proc.stderr


def _run_with_optional_stdin(
    run_cmd_fn: Optional[Callable[..., tuple[int, str, str]]],
    cmd: list[str],
    env: dict[str, str],
    timeout: float = 30.0,
    stdin_text: Optional[str] = None,
) -> tuple[int, str, str]:
    if run_cmd_fn is None:
        return _default_run_cmd(cmd, env, timeout=timeout, stdin_text=stdin_text)
    if stdin_text is not None:
        return run_cmd_fn(cmd, timeout=timeout, stdin_text=stdin_text)
    return run_cmd_fn(cmd, timeout=timeout)


def _get_access_token(gcloud_bin: str, env: dict[str, str], run_cmd_fn: Optional[Callable[..., tuple[int, str, str]]] = None) -> str:
    rc, out, err = _run_with_optional_stdin(
        run_cmd_fn,
        [gcloud_bin, "auth", "print-access-token"],
        env,
        timeout=20.0,
    )
    if rc != 0:
        raise RuntimeError(f"gcloud auth print-access-token failed: {(err or out).strip()[:200]}")
    token = out.strip()
    if not token or re.search(r"[\s\"'\\]", token):
        raise RuntimeError("received invalid access token from gcloud")
    return token


def _curl_json(
    method: str,
    url: str,
    token: str,
    env: dict[str, str],
    body: Optional[dict[str, Any]] = None,
    timeout: float = 30.0,
    run_cmd_fn: Optional[Callable[..., tuple[int, str, str]]] = None,
) -> tuple[int, Any]:
    curl_bin = shutil.which("curl", path=env.get("PATH")) or "/usr/bin/curl"
    body_path: Optional[str] = None
    try:
        cmd = [
            curl_bin, "-sS",
            "--max-time", str(int(max(5, timeout))),
            "-X", method,
            "-K", "-",
            "-w", "\n__HTTP_CODE__:%{http_code}",
            url,
        ]
        # Pass Authorization header via stdin (-K -) so the bearer token never appears in argv.
        config_lines = [
            f'header = "Authorization: Bearer {token}"',
            'header = "Accept: application/json"',
        ]
        if body is not None:
            fd, body_path = tempfile.mkstemp(prefix="gcp-bq-body.")
            os.fchmod(fd, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                json.dump(body, fh)
            config_lines.append('header = "Content-Type: application/json"')
            cmd.extend(["--data-binary", f"@{body_path}"])
        stdin_cfg = "\n".join(config_lines) + "\n"
        rc, out, err = _run_with_optional_stdin(
            run_cmd_fn,
            cmd,
            env,
            timeout=timeout + 5.0,
            stdin_text=stdin_cfg,
        )
        if rc != 0:
            raise RuntimeError(f"curl failed (exit {rc}): {(err or out).strip()[:240]}")
        marker = "\n__HTTP_CODE__:"
        idx = out.rfind(marker)
        if idx < 0:
            raise RuntimeError("curl output missing HTTP status marker")
        raw_body = out[:idx].strip()
        code_str = out[idx + len(marker):].strip()
        http_code = int(code_str) if code_str.isdigit() else 0
        if not raw_body:
            return http_code, {}
        try:
            return http_code, json.loads(raw_body)
        except json.JSONDecodeError:
            return http_code, {"raw": raw_body[:500]}
    finally:
        if body_path and os.path.exists(body_path):
            try:
                os.unlink(body_path)
            except OSError:
                pass


def _extract_bq_error(payload: Any) -> str:
    if isinstance(payload, dict):
        err = payload.get("error")
        if isinstance(err, dict):
            msg = str(err.get("message") or "").strip()
            status = str(err.get("status") or "").strip()
            if msg:
                return f"{status}: {msg}" if status else msg
        if "raw" in payload:
            return str(payload["raw"])
    return "unknown BigQuery API error"


def _decode_bq_rows(payload: dict[str, Any]) -> list[dict[str, Any]]:
    schema = payload.get("schema", {})
    fields = schema.get("fields", []) if isinstance(schema, dict) else []
    names = [str(f.get("name", "")) for f in fields]
    raw_rows = payload.get("rows", []) or []
    result: list[dict[str, Any]] = []
    for raw_row in raw_rows:
        cells = raw_row.get("f", []) if isinstance(raw_row, dict) else []
        row: dict[str, Any] = {}
        for idx, name in enumerate(names):
            val = cells[idx].get("v") if idx < len(cells) and isinstance(cells[idx], dict) else None
            row[name] = val
        result.append(row)
    return result


def ensure_dataset(
    project_id: str,
    dataset_id: str,
    location: str = "US",
    gcloud_bin: Optional[str] = None,
    env: Optional[dict[str, str]] = None,
    run_cmd_fn: Optional[Callable[..., tuple[int, str, str]]] = None,
) -> dict[str, Any]:
    proj = validate_project_id(project_id)
    ds = validate_dataset_id(dataset_id)
    eff_env = dict(env if env is not None else os.environ)
    eff_gcloud = gcloud_bin or find_gcloud()
    token = _get_access_token(eff_gcloud, eff_env, run_cmd_fn=run_cmd_fn)
    get_url = f"https://bigquery.googleapis.com/bigquery/v2/projects/{proj}/datasets/{ds}"
    code, payload = _curl_json("GET", get_url, token, eff_env, timeout=25.0, run_cmd_fn=run_cmd_fn)
    if code == 200:
        return {
            "status": "exists",
            "project_id": proj,
            "dataset_id": ds,
            "location": payload.get("location", ""),
        }
    if code != 404:
        return {
            "status": "permission_denied" if code == 403 else "error",
            "http_code": code,
            "error": _extract_bq_error(payload),
        }
    post_url = f"https://bigquery.googleapis.com/bigquery/v2/projects/{proj}/datasets"
    body = {
        "datasetReference": {"projectId": proj, "datasetId": ds},
        "location": location,
        "description": "GCP Cloud Billing Export dataset (gcp-free-vps-kit)",
    }
    code, payload = _curl_json("POST", post_url, token, eff_env, body=body, timeout=25.0, run_cmd_fn=run_cmd_fn)
    if code in (200, 201):
        return {
            "status": "created",
            "project_id": proj,
            "dataset_id": ds,
            "location": payload.get("location", location),
        }
    if code == 409:
        return {
            "status": "exists",
            "project_id": proj,
            "dataset_id": ds,
            "location": location,
        }
    return {
        "status": "permission_denied" if code == 403 else "error",
        "http_code": code,
        "error": _extract_bq_error(payload),
    }


def _partition_window_for_month(month_pt: str) -> tuple[str, str, str]:
    validate_month_pt(month_pt)
    year, month = (int(part) for part in month_pt.split("-"))
    month_start = datetime(year, month, 1, 0, 0, 0, tzinfo=timezone.utc)
    next_month = (month_start + timedelta(days=32)).replace(day=1)
    # Pad ingestion-time window to capture cross-timezone boundaries and late exports.
    part_start = (month_start - timedelta(days=2)).strftime("%Y-%m-%dT%H:%M:%SZ")
    part_end = (next_month + timedelta(days=10)).strftime("%Y-%m-%dT%H:%M:%SZ")
    invoice_month = f"{year:04d}{month:02d}"
    return invoice_month, part_start, part_end


def _bq_query(
    query_project: str,
    sql: str,
    parameters: list[dict[str, Any]],
    gcloud_bin: str,
    env: dict[str, str],
    timeout: float = 30.0,
    run_cmd_fn: Optional[Callable[..., tuple[int, str, str]]] = None,
    _retried_export_time: bool = False,
) -> tuple[str, list[dict[str, Any]], str]:
    token = _get_access_token(gcloud_bin, env, run_cmd_fn=run_cmd_fn)
    url = f"https://bigquery.googleapis.com/bigquery/v2/projects/{query_project}/queries"
    body = {
        "query": sql,
        "useLegacySql": False,
        "parameterMode": "NAMED",
        "queryParameters": parameters,
        "timeoutMs": 20000,
    }
    code, payload = _curl_json("POST", url, token, env, body=body, timeout=timeout, run_cmd_fn=run_cmd_fn)
    if code == 400 and not _retried_export_time and "_PARTITIONTIME" in sql:
        msg = _extract_bq_error(payload)
        if "_PARTITIONTIME" in msg or "partition" in msg.lower():
            fallback_sql = sql.replace("_PARTITIONTIME", "export_time")
            return _bq_query(
                query_project,
                fallback_sql,
                parameters,
                gcloud_bin,
                env,
                timeout=timeout,
                run_cmd_fn=run_cmd_fn,
                _retried_export_time=True,
            )
    if code == 404:
        return "table_not_ready", [], _extract_bq_error(payload)
    if code == 403:
        return "permission_denied", [], _extract_bq_error(payload)
    if code != 200:
        return "error", [], f"HTTP {code}: {_extract_bq_error(payload)}"

    if not payload.get("jobComplete", False):
        job_ref = payload.get("jobReference") or {}
        job_id = str(job_ref.get("jobId") or "")
        location = str(job_ref.get("location") or "")
        if not job_id:
            return "error", [], "BigQuery query incomplete and missing jobId"
        for _ in range(5):
            time.sleep(1.0)
            poll_url = f"https://bigquery.googleapis.com/bigquery/v2/projects/{query_project}/queries/{job_id}"
            if location:
                poll_url += f"?location={location}"
            code, payload = _curl_json("GET", poll_url, token, env, timeout=timeout, run_cmd_fn=run_cmd_fn)
            if code != 200:
                return "error", [], f"HTTP {code}: {_extract_bq_error(payload)}"
            if payload.get("jobComplete", False):
                break
        if not payload.get("jobComplete", False):
            return "error", [], "BigQuery query did not complete in time"

    return "ok", _decode_bq_rows(payload), ""


def _build_param(name: str, param_type: str, value: str) -> dict[str, Any]:
    return {
        "name": name,
        "parameterType": {"type": param_type},
        "parameterValue": {"value": value},
    }


def _to_float(value: Any) -> float:
    if value is None or value == "":
        return 0.0
    try:
        return float(value)
    except (TypeError, ValueError):
        return 0.0


def _is_standard_internet_egress(desc_lower: str) -> bool:
    if any(
        excl in desc_lower
        for excl in (
            "ingress",
            "data transfer in",
            "carrier peering",
            "direct peering",
            "cdn interconnect",
            "premium tier",
            "inter zone",
            "inter region",
        )
    ):
        return False
    has_standard = any(
        tok in desc_lower
        for tok in (
            "standard tier",
            "network standard ",
            "standard data transfer out",
            "standard internet",
        )
    )
    has_egress = any(
        tok in desc_lower
        for tok in ("egress", "data transfer out", "internet data transfer")
    )
    return has_standard and has_egress


def classify_sku_tag(service_description: str, sku_id: str, sku_description: str) -> str:
    svc = (service_description or "").lower()
    sid = (sku_id or "").strip().upper()
    desc = (sku_description or "").lower()
    if sid == IPV4_SKU_ID or ("compute" in svc and ("external ip" in desc or "ip address" in desc or "static ip" in desc)):
        return "ipv4"
    if "carrier peering" in desc:
        return "carrier_peering"
    if "ingress" in desc or "data transfer in" in desc:
        return "ingress"
    if "inter zone" in desc or "inter region" in desc:
        return "internal_transfer"
    if _is_standard_internet_egress(desc):
        return "standard_egress"
    if "premium tier" in desc and ("egress" in desc or "data transfer out" in desc or "internet data transfer" in desc):
        return "premium_egress"
    if "e2 instance" in desc or "e2 micro" in desc or ("micro instance" in desc and "compute" in svc):
        return "compute"
    if "pd capacity" in desc or "standard pd" in desc or "storage pd" in desc:
        return "disk"
    return "other"


def summarize_billing_rows(rows: list[dict[str, Any]], project_id: str = "", all_projects: bool = False) -> dict[str, Any]:
    """Aggregate monthly billing rows into gross / free_tier / promotion / other / net."""
    gross_total = 0.0
    free_tier_total = 0.0
    promotion_total = 0.0
    other_credit_total = 0.0
    currency = ""
    max_usage_end: Optional[datetime] = None
    max_export: Optional[datetime] = None
    ipv4_billed = False
    sku_items: list[dict[str, Any]] = []

    for row in rows:
        row_usage_end = parse_rfc3339(row.get("max_usage_end_time"))
        row_export = parse_rfc3339(row.get("max_export_time"))
        if row_usage_end and (max_usage_end is None or row_usage_end > max_usage_end):
            max_usage_end = row_usage_end
        if row_export and (max_export is None or row_export > max_export):
            max_export = row_export

        row_proj = str(row.get("project_id") or "")
        if not all_projects and project_id and row_proj != project_id:
            continue

        row_currency = str(row.get("currency") or "").strip()
        if row_currency and not currency:
            currency = row_currency

        svc = str(row.get("service_description") or "")
        sku_id = str(row.get("sku_id") or "")
        sku_desc = str(row.get("sku_description") or "")

        gross = _to_float(row.get("gross_cost"))
        free_tier = _to_float(row.get("free_tier_credit"))
        promotion = _to_float(row.get("promotion_credit"))
        other_credit = _to_float(row.get("other_credit"))
        # GCP emits some Always Free offsets as separate negative-cost SKUs
        # (e.g. "E2 Instance Core running free tier discount") instead of credits[].
        if gross < 0 and "free tier" in sku_desc.lower():
            eff_gross = 0.0
            eff_free_tier = free_tier + gross
        else:
            eff_gross = gross
            eff_free_tier = free_tier
        net = round(eff_gross + eff_free_tier + promotion + other_credit, 6)

        gross_total += eff_gross
        free_tier_total += eff_free_tier
        promotion_total += promotion
        other_credit_total += other_credit

        tag = classify_sku_tag(svc, sku_id, sku_desc)
        if tag == "ipv4" and (eff_gross + eff_free_tier) > 1e-6:
            ipv4_billed = True

        sku_items.append({
            "project_id": row_proj,
            "service": svc,
            "sku_id": sku_id,
            "description": sku_desc,
            "tag": tag,
            "usage_amount": round(_to_float(row.get("usage_amount")), 4),
            "usage_unit": str(row.get("usage_unit") or ""),
            "usage_pricing_amount": round(_to_float(row.get("usage_pricing_amount")), 4),
            "pricing_unit": str(row.get("pricing_unit") or ""),
            "gross_cost": round(eff_gross, 6),
            "free_tier_credit": round(eff_free_tier, 6),
            "promotion_credit": round(promotion, 6),
            "other_credit": round(other_credit, 6),
            "net_cost": net,
            "currency": row_currency or currency,
        })

    gross_total = round(gross_total, 6)
    free_tier_total = round(free_tier_total, 6)
    promotion_total = round(promotion_total, 6)
    other_credit_total = round(other_credit_total, 6)
    net_total = round(gross_total + free_tier_total + promotion_total + other_credit_total, 6)

    sku_items.sort(key=lambda item: (abs(item["gross_cost"]), abs(item["net_cost"]), item["description"]), reverse=True)
    return {
        "gross_cost": gross_total,
        "free_tier_credit": free_tier_total,
        "promotion_credit": promotion_total,
        "other_credit": other_credit_total,
        "net_cost": net_total,
        "currency": currency or "USD",
        "ipv4_billed": ipv4_billed,
        "sku_items": sku_items,
        "max_usage_end_time": max_usage_end.isoformat() if max_usage_end else "",
        "max_export_time": max_export.isoformat() if max_export else "",
    }


def query_monthly_billing(
    table_fqn: str,
    month_pt: str,
    project_id: str = "",
    all_projects: bool = False,
    query_project: str = "",
    gcloud_bin: Optional[str] = None,
    env: Optional[dict[str, str]] = None,
    run_cmd_fn: Optional[Callable[..., tuple[int, str, str]]] = None,
) -> dict[str, Any]:
    table = validate_table_fqn(table_fqn)
    invoice_month, part_start, part_end = _partition_window_for_month(month_pt)
    q_proj = query_project or project_id or table.split(".", 1)[0]
    eff_env = dict(env if env is not None else os.environ)
    eff_gcloud = gcloud_bin or find_gcloud()
    sql = f"""
SELECT
  IFNULL(project.id, '') AS project_id,
  IFNULL(service.description, '') AS service_description,
  IFNULL(sku.id, '') AS sku_id,
  IFNULL(sku.description, '') AS sku_description,
  IFNULL(usage.unit, '') AS usage_unit,
  IFNULL(usage.pricing_unit, '') AS pricing_unit,
  IFNULL(currency, '') AS currency,
  SUM(IFNULL(usage.amount, 0)) AS usage_amount,
  SUM(IFNULL(usage.amount_in_pricing_units, 0)) AS usage_pricing_amount,
  SUM(IFNULL(cost, 0)) AS gross_cost,
  SUM(IFNULL((SELECT SUM(c.amount) FROM UNNEST(credits) AS c WHERE UPPER(IFNULL(c.type, '')) = 'FREE_TIER'), 0)) AS free_tier_credit,
  SUM(IFNULL((SELECT SUM(c.amount) FROM UNNEST(credits) AS c WHERE UPPER(IFNULL(c.type, '')) = 'PROMOTION'), 0)) AS promotion_credit,
  SUM(IFNULL((SELECT SUM(c.amount) FROM UNNEST(credits) AS c WHERE UPPER(IFNULL(c.type, '')) NOT IN ('FREE_TIER', 'PROMOTION')), 0)) AS other_credit,
  FORMAT_TIMESTAMP('%Y-%m-%dT%H:%M:%E6SZ', MAX(usage_end_time)) AS max_usage_end_time,
  FORMAT_TIMESTAMP('%Y-%m-%dT%H:%M:%E6SZ', MAX(export_time)) AS max_export_time
FROM `{table}`
WHERE _PARTITIONTIME >= TIMESTAMP(@part_start)
  AND _PARTITIONTIME < TIMESTAMP(@part_end)
  AND invoice.month = @invoice_month
GROUP BY 1, 2, 3, 4, 5, 6, 7
""".strip()
    params = [
        _build_param("part_start", "STRING", part_start),
        _build_param("part_end", "STRING", part_end),
        _build_param("invoice_month", "STRING", invoice_month),
    ]
    status, rows, err = _bq_query(q_proj, sql, params, eff_gcloud, eff_env, run_cmd_fn=run_cmd_fn)
    if status != "ok":
        return {
            "status": status,
            "table": table,
            "month_pt": month_pt,
            "invoice_month": invoice_month,
            "error": err,
        }
    summary = summarize_billing_rows(rows, project_id=project_id, all_projects=all_projects)
    summary.update({
        "status": "ok",
        "table": table,
        "month_pt": month_pt,
        "invoice_month": invoice_month,
        "synced_at": datetime.now(timezone.utc).isoformat(),
    })
    return summary


def parse_baseline_as_of(value: str) -> Optional[datetime]:
    """Parse a credit-balance baseline anchor (YYYY-MM-DD in PT or RFC3339) into UTC."""
    text = (value or "").strip()
    if not text:
        return None
    if _DATE_RE.match(text):
        try:
            y, m, d = (int(x) for x in text.split("-"))
            return datetime(y, m, d, 0, 0, 0, tzinfo=BILLING_TZ).astimezone(timezone.utc)
        except ValueError:
            return None
    return parse_rfc3339(text)


def compute_credit_balance(baseline: float, promo_amount_since: float) -> dict[str, float]:
    """Deduct BigQuery negative PROMOTION credit consumption from a user-calibrated baseline."""
    base = max(0.0, float(baseline))
    consumed = max(0.0, -float(promo_amount_since))
    remaining = max(0.0, base - consumed)
    return {
        "baseline": round(base, 2),
        "consumed_since": round(consumed, 2),
        "remaining": round(remaining, 2),
    }


def query_promotion_credits_since(
    table_fqn: str,
    since_utc: datetime,
    query_project: str = "",
    gcloud_bin: Optional[str] = None,
    env: Optional[dict[str, str]] = None,
    run_cmd_fn: Optional[Callable[..., tuple[int, str, str]]] = None,
) -> dict[str, Any]:
    """Query billing-account-wide PROMOTION credits ending after since_utc."""
    table = validate_table_fqn(table_fqn)
    q_proj = query_project or table.split(".", 1)[0]
    eff_env = dict(env if env is not None else os.environ)
    eff_gcloud = gcloud_bin or find_gcloud()
    since_u = since_utc.astimezone(timezone.utc)
    since_iso = since_u.strftime("%Y-%m-%dT%H:%M:%SZ")
    part_start = (since_u - timedelta(days=2)).strftime("%Y-%m-%dT%H:%M:%SZ")
    sql = f"""
SELECT
  IFNULL(currency, '') AS currency,
  SUM(IFNULL((SELECT SUM(c.amount) FROM UNNEST(credits) AS c WHERE UPPER(IFNULL(c.type, '')) = 'PROMOTION'), 0)) AS promo_amount
FROM `{table}`
WHERE _PARTITIONTIME >= TIMESTAMP(@part_start)
  AND usage_end_time > TIMESTAMP(@since_ts)
GROUP BY 1
""".strip()
    params = [
        _build_param("part_start", "STRING", part_start),
        _build_param("since_ts", "STRING", since_iso),
    ]
    status, rows, err = _bq_query(q_proj, sql, params, eff_gcloud, eff_env, run_cmd_fn=run_cmd_fn)
    if status != "ok":
        return {"status": status, "since_utc": since_iso, "error": err}
    by_currency: dict[str, float] = {}
    for row in rows:
        cur = str(row.get("currency") or "").strip().upper() or "USD"
        by_currency[cur] = round(by_currency.get(cur, 0.0) + _to_float(row.get("promo_amount")), 6)
    total_promo = round(sum(by_currency.values()), 6)
    return {
        "status": "ok",
        "since_utc": since_iso,
        "by_currency": by_currency,
        "total_promo_amount": total_promo,
    }


_CN_WEEKDAYS = ("周一", "周二", "周三", "周四", "周五", "周六", "周日")


def query_traffic_history(
    table_fqn: str,
    project_id: str = "",
    query_project: str = "",
    days: int = 35,
    gcloud_bin: Optional[str] = None,
    env: Optional[dict[str, str]] = None,
    run_cmd_fn: Optional[Callable[..., tuple[int, str, str]]] = None,
) -> dict[str, Any]:
    """Query Standard Tier egress buckets over the last `days` for chart backfill."""
    table = validate_table_fqn(table_fqn)
    q_proj = query_project or project_id or table.split(".", 1)[0]
    eff_env = dict(env if env is not None else os.environ)
    eff_gcloud = gcloud_bin or find_gcloud()
    now_u = datetime.now(timezone.utc)
    span = max(7, min(60, int(days)))
    window_start = (now_u - timedelta(days=span + 1)).strftime("%Y-%m-%dT%H:%M:%SZ")
    part_start = (now_u - timedelta(days=span + 3)).strftime("%Y-%m-%dT%H:%M:%SZ")
    sql = f"""
SELECT
  FORMAT_TIMESTAMP('%Y-%m-%dT%H:%M:%SZ', usage_start_time) AS usage_start_time,
  FORMAT_TIMESTAMP('%Y-%m-%dT%H:%M:%SZ', usage_end_time) AS usage_end_time,
  IFNULL(sku.description, '') AS sku_description,
  IFNULL(usage.unit, '') AS usage_unit,
  IFNULL(usage.pricing_unit, '') AS pricing_unit,
  SUM(IFNULL(usage.amount, 0)) AS usage_amount,
  SUM(IFNULL(usage.amount_in_pricing_units, 0)) AS usage_pricing_amount
FROM `{table}`
WHERE _PARTITIONTIME >= TIMESTAMP(@part_start)
  AND usage_end_time >= TIMESTAMP(@window_start)
  AND (@proj = '' OR IFNULL(project.id, '') = @proj)
  AND LOWER(IFNULL(usage.unit, '')) IN ('byte', 'bytes')
GROUP BY 1, 2, 3, 4, 5
""".strip()
    params = [
        _build_param("part_start", "STRING", part_start),
        _build_param("window_start", "STRING", window_start),
        _build_param("proj", "STRING", project_id or ""),
    ]
    status, rows, err = _bq_query(q_proj, sql, params, eff_gcloud, eff_env, run_cmd_fn=run_cmd_fn)
    if status != "ok":
        return {"status": status, "error": err, "buckets": []}
    merged: dict[tuple[str, str], int] = {}
    for row in rows:
        desc = str(row.get("sku_description") or "").lower()
        if not _is_standard_internet_egress(desc):
            continue
        b = usage_to_bytes(
            row.get("usage_amount"),
            str(row.get("usage_unit") or ""),
            row.get("usage_pricing_amount"),
            str(row.get("pricing_unit") or ""),
        )
        if b is None or b <= 0:
            continue
        s_ts = str(row.get("usage_start_time") or "").strip()
        e_ts = str(row.get("usage_end_time") or "").strip()
        if not s_ts or not e_ts:
            continue
        key = (s_ts, e_ts)
        merged[key] = merged.get(key, 0) + b
    buckets = [
        {"start": s_ts, "end": e_ts, "bytes": val}
        for (s_ts, e_ts), val in sorted(merged.items())
    ]
    return {"status": "ok", "buckets": buckets}


def build_traffic_history(
    now_local: datetime,
    vps_hourly_utc: Optional[dict[str, int]] = None,
    vps_daily_utc: Optional[dict[str, int]] = None,
    daily_checkpoints_pt: Optional[dict[str, tuple[int, Optional[int]]]] = None,
    live_used_bytes: Optional[int] = None,
    checkpoints_month_pt: str = "",
    current_month_pt: str = "",
    bq_egress_buckets: Optional[list[dict[str, Any]]] = None,
) -> dict[str, Any]:
    """Build local-timezone 24h / 7d / 30d traffic bar series from VPS and optional BigQuery data."""
    local_tz = now_local.tzinfo or timezone.utc
    vps_h_in = vps_hourly_utc or {}
    vps_d_in = vps_daily_utc or {}
    cps_in = daily_checkpoints_pt or {}
    bq_in = bq_egress_buckets or []

    # 1. Convert VPS UTC hourly/daily maps to local timezone keys.
    vps_local_hourly: dict[str, float] = {}
    for key, val in vps_h_in.items():
        if not isinstance(val, int) or val < 0:
            continue
        try:
            dt_u = datetime.strptime(key, "%Y-%m-%dT%H").replace(tzinfo=timezone.utc)
        except ValueError:
            continue
        lkey = dt_u.astimezone(local_tz).strftime("%Y-%m-%dT%H")
        vps_local_hourly[lkey] = vps_local_hourly.get(lkey, 0.0) + float(val)

    vps_daily_from_hourly: dict[str, float] = {}
    for lkey, val in vps_local_hourly.items():
        dkey = lkey[:10]
        vps_daily_from_hourly[dkey] = vps_daily_from_hourly.get(dkey, 0.0) + val

    vps_daily_from_daily: dict[str, float] = {}
    for key, val in vps_d_in.items():
        if not isinstance(val, int) or val < 0:
            continue
        try:
            dt_u = datetime.strptime(key, "%Y-%m-%d").replace(tzinfo=timezone.utc)
        except ValueError:
            continue
        dkey = dt_u.astimezone(local_tz).strftime("%Y-%m-%d")
        vps_daily_from_daily[dkey] = vps_daily_from_daily.get(dkey, 0.0) + float(val)

    vps_daily_local: dict[str, float] = dict(vps_daily_from_daily)
    for dkey, val in vps_daily_from_hourly.items():
        # Prefer summed hourly bytes when hourly data exists for a day, keeping max if daily started earlier.
        vps_daily_local[dkey] = max(vps_daily_local.get(dkey, 0.0), val)

    # 2. Optional fallback diffs from PT daily_checkpoints for days without VPS history.
    cp_daily: dict[str, float] = {}
    if cps_in and (not current_month_pt or not checkpoints_month_pt or checkpoints_month_pt == current_month_pt):
        parsed_cps: list[tuple[datetime, str, int]] = []
        for date_str, entry in sorted(cps_in.items()):
            if not _DATE_RE.match(date_str):
                continue
            used_val = entry[0] if isinstance(entry, (tuple, list)) else entry
            if not isinstance(used_val, int) or used_val < 0:
                continue
            try:
                y, m, d = (int(x) for x in date_str.split("-"))
                dt_pt = datetime(y, m, d, 0, 0, 0, tzinfo=BILLING_TZ)
                parsed_cps.append((dt_pt, date_str, used_val))
            except ValueError:
                continue
        for idx in range(len(parsed_cps) - 1):
            dt1, _, u1 = parsed_cps[idx]
            dt2, _, u2 = parsed_cps[idx + 1]
            if (dt2.date() - dt1.date()).days == 1 and u2 >= u1:
                cp_daily[dt1.strftime("%Y-%m-%d")] = float(u2 - u1)
        if parsed_cps and isinstance(live_used_bytes, int) and live_used_bytes >= parsed_cps[-1][2]:
            today_str = now_local.strftime("%Y-%m-%d")
            cp_daily.setdefault(today_str, float(live_used_bytes - parsed_cps[-1][2]))

    used_cp_fallback = False
    for dkey, val in cp_daily.items():
        if dkey not in vps_daily_local:
            vps_daily_local[dkey] = val
            used_cp_fallback = True

    # 3. Distribute BigQuery egress buckets proportionally across local hours & dates.
    bq_local_hourly: dict[str, float] = {}
    bq_local_daily: dict[str, float] = {}
    for bucket in bq_in:
        if not isinstance(bucket, dict):
            continue
        raw_b = bucket.get("bytes")
        try:
            b_bytes = float(raw_b)
        except (TypeError, ValueError):
            continue
        if b_bytes <= 0:
            continue
        s_dt = parse_rfc3339(bucket.get("start"))
        e_dt = parse_rfc3339(bucket.get("end"))
        if s_dt is None:
            continue
        if e_dt is None or e_dt <= s_dt:
            l_dt = s_dt.astimezone(local_tz)
            hkey = l_dt.strftime("%Y-%m-%dT%H")
            dkey = l_dt.strftime("%Y-%m-%d")
            bq_local_hourly[hkey] = bq_local_hourly.get(hkey, 0.0) + b_bytes
            bq_local_daily[dkey] = bq_local_daily.get(dkey, 0.0) + b_bytes
            continue
        total_sec = (e_dt - s_dt).total_seconds()
        s_local = s_dt.astimezone(local_tz)
        e_local = e_dt.astimezone(local_tz)
        cur = s_local.replace(minute=0, second=0, microsecond=0)
        while cur < e_local:
            nxt = cur + timedelta(hours=1)
            ov_start = max(s_dt, cur.astimezone(timezone.utc))
            ov_end = min(e_dt, nxt.astimezone(timezone.utc))
            ov_sec = (ov_end - ov_start).total_seconds()
            if ov_sec > 0:
                share = b_bytes * (ov_sec / total_sec)
                hkey = cur.strftime("%Y-%m-%dT%H")
                dkey = cur.strftime("%Y-%m-%d")
                bq_local_hourly[hkey] = bq_local_hourly.get(hkey, 0.0) + share
                bq_local_daily[dkey] = bq_local_daily.get(dkey, 0.0) + share
            cur = nxt

    # 4. Build 24-hour series (VPS live preferred per hour, BigQuery backfill for earlier hours).
    cur_hour = now_local.replace(minute=0, second=0, microsecond=0)
    hourly_24h: list[dict[str, Any]] = []
    vps_hits = 0
    bq_hits = 0
    for offset in range(23, -1, -1):
        slot = cur_hour - timedelta(hours=offset)
        hkey = slot.strftime("%Y-%m-%dT%H")
        if hkey in vps_local_hourly:
            val_b = vps_local_hourly[hkey]
            vps_hits += 1
        elif hkey in bq_local_hourly:
            val_b = bq_local_hourly[hkey]
            bq_hits += 1
        else:
            val_b = 0.0
        hourly_24h.append({
            "key": hkey,
            "label": slot.strftime("%H:00"),
            "full_label": f"{slot.month}/{slot.day} {slot.hour:02d}:00",
            "gib": round(val_b / float(GIB), 4),
            "is_current": offset == 0,
        })
    if vps_hits >= 24 or (vps_hits > 0 and bq_hits == 0):
        source_24h = "vps_live"
    elif vps_hits > 0 and bq_hits > 0:
        source_24h = "vps_and_bq"
    elif bq_hits > 0:
        source_24h = "bq_only"
    else:
        source_24h = "empty"

    # 5. Build 30-day and 7-day series.
    today_date = now_local.date()
    today_str = today_date.strftime("%Y-%m-%d")
    has_bq_daily = bool(bq_local_daily)
    daily_30d: list[dict[str, Any]] = []
    for offset in range(29, -1, -1):
        day_d = today_date - timedelta(days=offset)
        dkey = day_d.strftime("%Y-%m-%d")
        if has_bq_daily:
            if dkey == today_str:
                val_b = max(bq_local_daily.get(dkey, 0.0), vps_daily_local.get(dkey, 0.0))
            else:
                val_b = bq_local_daily.get(dkey, 0.0)
        else:
            val_b = vps_daily_local.get(dkey, 0.0)
        daily_30d.append({
            "key": dkey,
            "label": f"{day_d.month}/{day_d.day}",
            "full_label": f"{day_d.month}/{day_d.day} {_CN_WEEKDAYS[day_d.weekday()]}",
            "gib": round(val_b / float(GIB), 4),
            "is_current": dkey == today_str,
        })
    if has_bq_daily:
        source_daily = "bq_and_live"
    elif vps_h_in or vps_d_in:
        source_daily = "vps_live"
    elif used_cp_fallback:
        source_daily = "checkpoints"
    else:
        source_daily = "empty"

    return {
        "source_24h": source_24h,
        "source_daily": source_daily,
        "hourly_24h": hourly_24h,
        "daily_7d": daily_30d[-7:],
        "daily_30d": daily_30d,
    }


def usage_to_bytes(usage_amount: Any, usage_unit: str, usage_pricing_amount: Any = 0.0, pricing_unit: str = "") -> Optional[int]:
    """Convert BigQuery byte-volume usage units to integer bytes. Rejects non-volume units."""
    for amount, unit in ((usage_amount, usage_unit), (usage_pricing_amount, pricing_unit)):
        norm = (unit or "").strip().lower()
        if norm in _BYTE_UNIT_FACTORS:
            raw = _to_float(amount)
            if raw < 0:
                return None
            return int(round(raw * _BYTE_UNIT_FACTORS[norm]))
    return None


def classify_cutoff_egress_rows(rows: list[dict[str, Any]], project_id: str = "") -> tuple[int, int]:
    """Split cutoff egress rows into (account_standard_egress_bytes, project_other_paid_egress_bytes).

    Standard Tier egress is account-wide because the 200 GiB free pool is shared across
    all projects in the billing account. Other paid egress (Carrier Peering, Premium Tier,
    etc.) is strictly excluded from EXEMPT_BYTES when gross_cost + free_tier_credit > 0,
    even if PROMOTION credits cover the cash charge.
    """
    standard_bytes = 0
    other_paid_bytes = 0
    for row in rows:
        desc = str(row.get("sku_description") or "").lower()
        if "ingress" in desc or "data transfer in" in desc:
            continue
        is_egress = (
            "egress" in desc
            or "data transfer out" in desc
            or "internet data transfer" in desc
            or ("network" in desc and ("peering" in desc or "interconnect" in desc))
        )
        if not is_egress:
            continue
        row_bytes = usage_to_bytes(
            row.get("usage_amount"),
            str(row.get("usage_unit") or ""),
            row.get("usage_pricing_amount"),
            str(row.get("pricing_unit") or ""),
        )
        if row_bytes is None or row_bytes <= 0:
            continue

        if _is_standard_internet_egress(desc):
            standard_bytes += row_bytes
            continue

        row_proj = str(row.get("project_id") or "")
        if project_id and row_proj and row_proj != project_id:
            continue
        gross = _to_float(row.get("gross_cost"))
        free_tier = _to_float(row.get("free_tier_credit"))
        # Paid egress includes promo-covered charges (only FREE_TIER makes it free).
        if (gross + free_tier) > 1e-6:
            other_paid_bytes += row_bytes
    return standard_bytes, other_paid_bytes


def query_cutoff_egress(
    table_fqn: str,
    month_pt: str,
    cutoff_boundary_utc: datetime,
    project_id: str = "",
    query_project: str = "",
    gcloud_bin: Optional[str] = None,
    env: Optional[dict[str, str]] = None,
    run_cmd_fn: Optional[Callable[..., tuple[int, str, str]]] = None,
) -> dict[str, Any]:
    table = validate_table_fqn(table_fqn)
    invoice_month, part_start, part_end = _partition_window_for_month(month_pt)
    q_proj = query_project or project_id or table.split(".", 1)[0]
    eff_env = dict(env if env is not None else os.environ)
    eff_gcloud = gcloud_bin or find_gcloud()
    cutoff_iso = cutoff_boundary_utc.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    sql = f"""
SELECT
  IFNULL(project.id, '') AS project_id,
  IFNULL(service.description, '') AS service_description,
  IFNULL(sku.id, '') AS sku_id,
  IFNULL(sku.description, '') AS sku_description,
  IFNULL(usage.unit, '') AS usage_unit,
  IFNULL(usage.pricing_unit, '') AS pricing_unit,
  SUM(IFNULL(usage.amount, 0)) AS usage_amount,
  SUM(IFNULL(usage.amount_in_pricing_units, 0)) AS usage_pricing_amount,
  SUM(IFNULL(cost, 0)) AS gross_cost,
  SUM(IFNULL((SELECT SUM(c.amount) FROM UNNEST(credits) AS c WHERE UPPER(IFNULL(c.type, '')) = 'FREE_TIER'), 0)) AS free_tier_credit
FROM `{table}`
WHERE _PARTITIONTIME >= TIMESTAMP(@part_start)
  AND _PARTITIONTIME < TIMESTAMP(@part_end)
  AND invoice.month = @invoice_month
  AND usage_end_time <= TIMESTAMP(@cutoff_ts)
GROUP BY 1, 2, 3, 4, 5, 6
""".strip()
    params = [
        _build_param("part_start", "STRING", part_start),
        _build_param("part_end", "STRING", part_end),
        _build_param("invoice_month", "STRING", invoice_month),
        _build_param("cutoff_ts", "STRING", cutoff_iso),
    ]
    status, rows, err = _bq_query(q_proj, sql, params, eff_gcloud, eff_env, run_cmd_fn=run_cmd_fn)
    if status != "ok":
        return {"status": status, "error": err, "cutoff_boundary_utc": cutoff_iso}
    std_bytes, other_paid_bytes = classify_cutoff_egress_rows(rows, project_id=project_id)
    return {
        "status": "ok",
        "cutoff_boundary_utc": cutoff_iso,
        "bq_standard_egress_bytes": std_bytes,
        "bq_other_paid_egress_bytes": other_paid_bytes,
    }


def select_settled_cutoff(
    daily_checkpoints: dict[str, tuple[int, Optional[int]]],
    month_pt: str,
    now_utc: datetime,
    max_usage_end_time: Optional[datetime],
    max_export_time: Optional[datetime],
    live_used_bytes: int,
    max_anchor_drift_sec: int = 600,
) -> tuple[Optional[dict[str, Any]], str]:
    """Select the newest PT midnight boundary settled for >= 24h in BigQuery.

    An anchor keyed by YYYY-MM-DD represents USED_BYTES captured at midnight PT
    starting that date, which closes the previous PT day (cutoff_date_pt = anchor - 1d).
    """
    if not daily_checkpoints:
        return None, "no_midnight_checkpoint"
    if not _MONTH_RE.match(month_pt):
        return None, "invalid_month"

    now_u = now_utc.astimezone(timezone.utc)
    usage_u = max_usage_end_time.astimezone(timezone.utc) if max_usage_end_time else None
    export_u = max_export_time.astimezone(timezone.utc) if max_export_time else None
    eligible: list[dict[str, Any]] = []
    saw_midnight = False

    for anchor_date_str, entry in sorted(daily_checkpoints.items()):
        if not _DATE_RE.match(anchor_date_str) or not anchor_date_str.startswith(month_pt + "-"):
            continue
        if isinstance(entry, (tuple, list)):
            used_val = entry[0]
            captured_epoch = entry[1] if len(entry) > 1 else None
        else:
            used_val = entry
            captured_epoch = None
        if not isinstance(used_val, int) or used_val < 0 or used_val > live_used_bytes:
            continue
        y, m, d = (int(x) for x in anchor_date_str.split("-"))
        if d < 2:
            continue
        try:
            anchor_dt_pt = datetime(y, m, d, 0, 0, 0, tzinfo=BILLING_TZ)
        except ValueError:
            continue
        boundary_utc = anchor_dt_pt.astimezone(timezone.utc)
        if captured_epoch is not None:
            drift = int(captured_epoch) - int(boundary_utc.timestamp())
            if drift < 0 or drift > max_anchor_drift_sec:
                continue
        saw_midnight = True
        if now_u < boundary_utc + timedelta(hours=24):
            continue
        if export_u is None or export_u < boundary_utc + timedelta(hours=24):
            continue
        if usage_u is None or usage_u < boundary_utc:
            continue
        cutoff_date_pt = (anchor_dt_pt - timedelta(days=1)).strftime("%Y-%m-%d")
        eligible.append({
            "anchor_date_pt": anchor_date_str,
            "cutoff_date_pt": cutoff_date_pt,
            "boundary_utc": boundary_utc,
            "checkpoint_used_bytes": used_val,
        })

    if not eligible:
        return None, ("waiting_24h_settlement" if saw_midnight else "no_midnight_checkpoint")
    return eligible[-1], "settled"


def compute_daily_calibration(
    checkpoint_used_bytes: int,
    bq_standard_egress_bytes: int,
    bq_other_paid_egress_bytes: int,
    live_used_bytes: int,
    limit_bytes: int,
    max_exempt_ratio: float = 0.15,
) -> dict[str, Any]:
    """Compute Scheme B-Daily calibration values with hard cap & shared-pool tightening."""
    ratio = min(max(0.0, float(max_exempt_ratio)), HARD_MAX_EXEMPT_RATIO)
    max_exempt_bytes = int(limit_bytes * ratio)
    if bq_standard_egress_bytes > checkpoint_used_bytes:
        settled_exempt_bytes = 0
        shared_extra_bytes = bq_standard_egress_bytes - checkpoint_used_bytes
        raw_exempt_bytes = 0
        capped = False
    else:
        shared_extra_bytes = 0
        raw_exempt_bytes = max(0, checkpoint_used_bytes - bq_standard_egress_bytes - bq_other_paid_egress_bytes)
        settled_exempt_bytes = min(raw_exempt_bytes, max_exempt_bytes)
        capped = raw_exempt_bytes > max_exempt_bytes
    effective_used_bytes = max(0, live_used_bytes - settled_exempt_bytes + shared_extra_bytes)
    return {
        "max_exempt_ratio": ratio,
        "max_exempt_bytes": max_exempt_bytes,
        "raw_exempt_bytes": raw_exempt_bytes,
        "settled_exempt_bytes": settled_exempt_bytes,
        "shared_extra_bytes": shared_extra_bytes,
        "capped": capped,
        "effective_used_bytes": effective_used_bytes,
    }


def _format_money(val: float, currency: str) -> str:
    if currency.upper() == "JPY":
        return f"{val:.2f} {currency}"
    return f"{val:.4f} {currency}"


def _print_human_report(report: dict[str, Any]) -> None:
    status = report.get("status", "unknown")
    print("=== GCP Real Billing Report (BigQuery Export) ===")
    print(f"Status       : {status}")
    if report.get("month_pt"):
        print(f"Billing Month: {report['month_pt']} (PT / invoice.month={report.get('invoice_month', '')})")
    if report.get("table"):
        print(f"BQ Table     : {report['table']}")
    if status == "not_configured":
        print("Note         : BILLING_BQ_DATASET / BILLING_BQ_TABLE is empty.")
        print("               Run ./scripts/setup_billing_export.sh to initialize export.")
        return
    if status == "table_not_ready":
        print("Note         : Billing export table does not exist yet.")
        print("               Enable Standard/Detailed export in GCP Console -> Billing -> Billing export")
        print("               and wait for the first export batch (typically a few hours).")
        return
    if status != "ok":
        print(f"Error        : {report.get('error', 'unknown error')}")
        return

    cur = report.get("currency", "USD")
    print(f"Gross Cost   : {_format_money(report['gross_cost'], cur)}")
    print(f"FREE_TIER    : {_format_money(report['free_tier_credit'], cur)}")
    print(f"PROMOTION    : {_format_money(report['promotion_credit'], cur)}")
    print(f"Other Credit : {_format_money(report['other_credit'], cur)}")
    print(f"Net Payable  : {_format_money(report['net_cost'], cur)}")
    print(f"IPv4 Billed  : {'YES' if report.get('ipv4_billed') else 'NO'}")
    print(f"Usage End    : {report.get('max_usage_end_time') or '--'}")
    print(f"Export Time  : {report.get('max_export_time') or '--'}")
    skus = report.get("sku_items") or []
    if skus:
        print("SKU Breakdown:")
        for item in skus[:20]:
            amt = item["usage_pricing_amount"]
            unit = item["pricing_unit"] or item["usage_unit"]
            print(
                f"  - [{item['tag']}] {item['sku_id']} {item['description']} | "
                f"{amt} {unit} | gross={item['gross_cost']:.4f} "
                f"free={item['free_tier_credit']:.4f} promo={item['promotion_credit']:.4f} "
                f"net={item['net_cost']:.4f} {item['currency']}"
            )


def main() -> int:
    parser = argparse.ArgumentParser(description="Query GCP BigQuery billing export or ensure dataset.")
    parser.add_argument("--config", help="Path to config.env")
    parser.add_argument("--local-dir", help="Local state directory (unused, kept for CLI symmetry)")
    parser.add_argument("--month", help="Pacific billing month YYYY-MM")
    parser.add_argument("--all-projects", action="store_true", help="Include all projects in the billing account")
    parser.add_argument("--json", action="store_true", help="Output JSON")
    parser.add_argument("--ensure-dataset", help="Create US BigQuery dataset idempotently")
    parser.add_argument("--project", help="Project ID override")
    args = parser.parse_args()

    config_path = Path(args.config or os.environ.get("GCP_VPS_CONFIG") or (REPO_ROOT / "config.env")).expanduser()
    try:
        env = build_proxy_env(config_path)
    except ValueError as exc:
        err = {"status": "error", "error": str(exc)}
        print(json.dumps(err, ensure_ascii=False, indent=2) if args.json else f"ERROR: {exc}")
        return 1

    cfg = parse_kv_file(config_path)
    project_id = (args.project or os.environ.get("GCP_PROJECT_ID") or cfg.get("GCP_PROJECT_ID") or "").strip()
    billing_account = (os.environ.get("GCP_BILLING_ACCOUNT_ID") or cfg.get("GCP_BILLING_ACCOUNT_ID") or "").strip()
    dataset = (os.environ.get("BILLING_BQ_DATASET") or cfg.get("BILLING_BQ_DATASET") or "").strip()
    table_override = (os.environ.get("BILLING_BQ_TABLE") or cfg.get("BILLING_BQ_TABLE") or "").strip()

    if args.ensure_dataset:
        try:
            res = ensure_dataset(project_id, args.ensure_dataset, location="US", env=env)
        except Exception as exc:
            res = {"status": "error", "error": str(exc)}
        print(json.dumps(res, ensure_ascii=False, indent=2))
        return 0 if res.get("status") in ("exists", "created") else 1

    month_pt = args.month or datetime.now(timezone.utc).astimezone(BILLING_TZ).strftime("%Y-%m")
    try:
        validate_month_pt(month_pt)
        table_fqn = resolve_billing_table(project_id, billing_account, dataset, table_override)
    except ValueError as exc:
        res = {"status": "error", "month_pt": month_pt, "error": str(exc)}
        print(json.dumps(res, ensure_ascii=False, indent=2) if args.json else f"ERROR: {exc}")
        return 1

    if not table_fqn:
        res = {"status": "not_configured", "month_pt": month_pt, "table": ""}
        if args.json:
            print(json.dumps(res, ensure_ascii=False, indent=2))
        else:
            _print_human_report(res)
        return 0

    try:
        res = query_monthly_billing(
            table_fqn,
            month_pt,
            project_id=project_id,
            all_projects=args.all_projects,
            env=env,
        )
    except Exception as exc:
        res = {"status": "error", "table": table_fqn, "month_pt": month_pt, "error": str(exc)}

    if args.json:
        print(json.dumps(res, ensure_ascii=False, indent=2))
    else:
        _print_human_report(res)
    return 0 if res.get("status") in ("ok", "not_configured", "table_not_ready") else 1


if __name__ == "__main__":
    raise SystemExit(main())

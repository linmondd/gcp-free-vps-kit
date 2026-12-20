#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
. "${SCRIPT_DIR}/common.sh"

COLLECTOR="${REPO_DIR}/mac-widget/scripts/collect_status.py"
CONFIG_FILE="${GCP_VPS_CONFIG:-${REPO_DIR}/config.env}"
CONFIG_EXPLICIT=0
[ -n "${GCP_VPS_CONFIG:-}" ] && CONFIG_EXPLICIT=1
LOCAL_DIR="${LOCAL_DIR:-}"
LOCAL_DIR_EXPLICIT=0
[ -n "${LOCAL_DIR:-}" ] && LOCAL_DIR_EXPLICIT=1
STOP_OPTIONS=0
SYNC_BILLING=0

while [ "$#" -gt 0 ]; do
  if [ "$STOP_OPTIONS" -eq 1 ]; then
    echo "ERROR: unexpected positional argument '$1'" >&2
    exit 1
  fi
  case "$1" in
    --config)
      require_option_value "$@"
      CONFIG_FILE="$2"
      CONFIG_EXPLICIT=1
      shift 2
      ;;
    --local-dir)
      require_option_value "$@"
      LOCAL_DIR="$2"
      LOCAL_DIR_EXPLICIT=1
      shift 2
      ;;
    --sync-billing)
      SYNC_BILLING=1
      shift
      ;;
    --) STOP_OPTIONS=1; shift ;;
    -h|--help)
      echo "Usage: ./scripts/check_status.sh [--config <path>] [--local-dir <dir>] [--sync-billing]"
      echo "Exit codes: 0 healthy, 1 invalid input/collection output, 2 alerts or errors present."
      exit 0
      ;;
    *) echo "ERROR: unknown argument '$1'" >&2; exit 1 ;;
  esac
done

LOCAL_DIR="$(resolve_local_dir "$REPO_DIR" "$CONFIG_FILE" "$CONFIG_EXPLICIT" "$LOCAL_DIR" "$LOCAL_DIR_EXPLICIT")"
[ -f "$CONFIG_FILE" ] || { echo "ERROR: config file not found: $CONFIG_FILE (run ./deploy.sh first)" >&2; exit 1; }
apply_gcloud_proxy "$CONFIG_FILE"

COLLECT_ARGS=(--config "$CONFIG_FILE" --local-dir "$LOCAL_DIR")
[ "$SYNC_BILLING" -eq 1 ] && COLLECT_ARGS+=(--sync-billing)

RAW_JSON=""
if ! RAW_JSON="$(GCP_VPS_KIT_ROOT="$REPO_DIR" GCP_VPS_CONFIG="$CONFIG_FILE" python3 "$COLLECTOR" "${COLLECT_ARGS[@]}")"; then
  echo "ERROR: status collection failed; no trustworthy live status was produced." >&2
  exit 1
fi

STATUS_JSON_FILE="$(mktemp)"
trap 'rm -f "$STATUS_JSON_FILE"' EXIT
chmod 600 "$STATUS_JSON_FILE"
printf '%s' "$RAW_JSON" > "$STATUS_JSON_FILE"
python3 - "$STATUS_JSON_FILE" <<'PY'
import json
import math
import sys

try:
    with open(sys.argv[1], "r", encoding="utf-8") as f:
        s = json.load(f)
except Exception as exc:
    print(f"ERROR: collector returned invalid JSON: {exc}", file=sys.stderr)
    raise SystemExit(1)
if not isinstance(s, dict) or not s:
    print("ERROR: collector returned empty status JSON.", file=sys.stderr)
    raise SystemExit(1)

required = ["updated_at", "project_id", "zone", "instance_name", "vm_status", "health_ok", "alerts", "errors"]
missing = [key for key in required if key not in s]
if missing:
    print(f"ERROR: collector JSON is missing required fields: {', '.join(missing)}", file=sys.stderr)
    raise SystemExit(1)

def shown(value, fmt=None, default="--"):
    if value is None:
        return default
    try:
        return format(value, fmt) if fmt else str(value)
    except (TypeError, ValueError):
        return str(value)

def money(value):
    if value is None:
        return "--"
    try:
        number = float(value)
    except (TypeError, ValueError):
        return "--"
    if not math.isfinite(number):
        return "--"
    return f"{number:.2f}"

def yes_no(value):
    if value is None:
        return "UNKNOWN"
    return "OK" if value else "DOWN"

alerts = s.get("alerts") or []
errors = s.get("errors") or []
print("=== GCP Free VPS Status ===")
print(f"Updated     : {shown(s.get('updated_at'))}")
print(f"Project     : {shown(s.get('project_id'))}  ({shown(s.get('zone'))} / {shown(s.get('instance_name'))})")
external_ip = s.get("external_ip")
external_display = shown(external_ip) if external_ip not in (None, "") else "无公网 IP"
print(f"VM / IP     : {shown(s.get('vm_status'))}  |  {external_display}  |  Static IPs: {shown(s.get('static_ip_count'))} in-use, {shown(s.get('unused_static_ip_count'))} unused")
disk_type = s.get("disk_type")
if isinstance(disk_type, list):
    disk_type = ",".join(str(x) for x in disk_type) or "--"
print(f"Free Rules  : machine={shown(s.get('machine_type'))} ({shown(s.get('provisioning_model'))}), disk={shown(s.get('disk_size_gb'))}GB {shown(disk_type)} ({shown(s.get('snapshot_count'))} snaps), net={shown(s.get('network_tier'))}")
print(f"Egress      : {shown(s.get('used_gib'), '.3f')} GiB used | Warn {shown(s.get('warn_gib'), '.0f')} GiB | Cutoff {shown(s.get('limit_gib'), '.0f')} GiB | Reset in {shown(s.get('days_until_utc_reset'))} days")
if s.get("calibration_active"):
    cap_tag = " (capped)" if s.get("calibration_capped") else ""
    extra_tag = f" | Shared extra {shown(s.get('shared_extra_gib'), '.3f')} GiB" if (s.get("shared_extra_gib") or 0) > 0 else ""
    print(f"Calibration : Pool {shown(s.get('calibrated_pool_used_gib'), '.3f')} GiB | Exempt {shown(s.get('exempt_hit_gib'), '.3f')} GiB{cap_tag} | Cutoff {shown(s.get('calibration_cutoff_date'))}{extra_tag}")
print(f"Services    : IAP SSH={yes_no(s.get('ssh_ok'))} | State={'OK' if s.get('state_ok') else 'UNKNOWN'} | 3X-UI={'active' if s.get('xui_active') else ('inactive' if s.get('xui_active') is False else 'unknown')} | EgressGuard={'active' if s.get('guard_active') else ('inactive' if s.get('guard_active') is False else 'unknown')}")
if s.get("billing_source") == "bigquery" and s.get("billing_gross_cost") is not None:
    cur = s.get("billing_currency") or "USD"
    print(
        f"Real Billing: Gross {money(s.get('billing_gross_cost'))} {cur} | "
        f"FREE_TIER {money(s.get('billing_free_tier_credit'))} | "
        f"PROMOTION {money(s.get('billing_promotion_credit'))} | "
        f"Net {money(s.get('billing_net_cost'))} {cur}"
    )
else:
    print(f"Est. Gross  : External IP in-use ~${money(s.get('est_ip_usd_full_month'))}/mo; unused IP ~${money(s.get('est_unused_ip_usd_full_month'))}/mo; Egress overage ${money(s.get('overage_usd'))}; MTD so far ~${money(s.get('est_total_gross_usd'))}")
if s.get("restore_pending"):
    print("Note        : RESTORE_PENDING=1 (cross-month x-ui restore has not yet been confirmed)")
if alerts:
    print("ALERTS:")
    for alert in alerts:
        print(f"  - {alert}")
if errors:
    print("ERRORS:")
    for error in errors:
        print(f"  - {error}")
if not alerts and not errors and s.get("health_ok") is True:
    print("Health      : ALL GREEN")
else:
    print("Health      : ATTENTION REQUIRED")

invalid = bool(alerts or errors or s.get("health_ok") is not True)
if invalid:
    print("Result      : exit 2 — alerts, errors, or health_ok is not true", file=sys.stderr)
    raise SystemExit(2)
PY

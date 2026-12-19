#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
COLLECTOR="${REPO_DIR}/mac-widget/scripts/collect_status.py"

if [ ! -f "${REPO_DIR}/config.env" ] && [ ! -f "${REPO_DIR}/local/credentials.txt" ]; then
  echo "ERROR: Not initialized yet. Run ./deploy.sh first." >&2
  exit 1
fi

RAW_JSON="$(GCP_VPS_KIT_ROOT="$REPO_DIR" python3 "$COLLECTOR")"

printf '%s' "$RAW_JSON" | python3 - <<'PY'
import json, sys
s = json.load(sys.stdin)
print("=== GCP Free VPS Status ===")
print(f"Updated     : {s['updated_at']}")
print(f"Project     : {s['project_id']}  ({s['zone']} / {s['instance_name']})")
print(f"VM / IP     : {s['vm_status']}  |  {s['external_ip']}  |  Static IPs: {s['static_ip_count']} in-use, {s['unused_static_ip_count']} unused")
print(f"Free Rules  : machine={s['machine_type']} ({s['provisioning_model']}), disk={s['disk_size_gb']}GB {s['disk_type']} ({s['snapshot_count']} snaps), net={s['network_tier']}")
print(f"Egress      : {s['used_gib']:.3f} GiB used | Warn {s['warn_gib']:.0f} GiB | Cutoff {s['limit_gib']:.0f} GiB | Reset in {s['days_until_utc_reset']} days")
print(f"Services    : IAP SSH={'OK' if s['ssh_ok'] else 'DOWN'} | 3X-UI={'active' if s['xui_active'] else 'inactive'} | EgressGuard={'active' if s['guard_active'] else 'inactive'}")
print(f"Est. Gross  : External IP ~${s['est_ip_usd_full_month']:.2f}/mo, Egress overage ${s['overage_usd']:.2f}")
if s["alerts"]:
    print("ALERTS:")
    for a in s["alerts"]:
        print(f"  - {a}")
else:
    print("Health      : ALL GREEN")
if s.get("errors"):
    print("ERRORS:")
    for e in s["errors"]:
        print(f"  - {e}")
PY

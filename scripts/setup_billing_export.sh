#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
. "${SCRIPT_DIR}/common.sh"

CONFIG_FILE="${GCP_VPS_CONFIG:-${REPO_DIR}/config.env}"
CONFIG_EXPLICIT=0
[ -n "${GCP_VPS_CONFIG:-}" ] && CONFIG_EXPLICIT=1
LOCAL_DIR="${LOCAL_DIR:-}"
LOCAL_DIR_EXPLICIT=0
[ -n "${LOCAL_DIR:-}" ] && LOCAL_DIR_EXPLICIT=1
DATASET_OVERRIDE=""
NET_BUDGET_OVERRIDE=""
DRY_RUN=0
STOP_OPTIONS=0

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
    --dataset)
      require_option_value "$@"
      DATASET_OVERRIDE="$2"
      shift 2
      ;;
    --net-budget)
      require_option_value "$@"
      NET_BUDGET_OVERRIDE="$2"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --) STOP_OPTIONS=1; shift ;;
    -h|--help)
      cat <<'EOF'
Usage: ./scripts/setup_billing_export.sh [options]

Options:
  --config <path>         Config file (default: ./config.env or GCP_VPS_CONFIG)
  --local-dir <dir>       Override per-profile local directory
  --dataset <name>        BigQuery dataset ID (default: billing_export)
  --net-budget <amount>   Net-spend alert threshold integer (after all credits)
  --dry-run               Print planned actions without calling GCP APIs or editing config
  -h, --help              Show this help
EOF
      exit 0
      ;;
    *) echo "ERROR: unknown argument '$1'" >&2; exit 1 ;;
  esac
done

LOCAL_DIR="$(resolve_local_dir "$REPO_DIR" "$CONFIG_FILE" "$CONFIG_EXPLICIT" "$LOCAL_DIR" "$LOCAL_DIR_EXPLICIT")"
[ -f "$CONFIG_FILE" ] || { echo "ERROR: config file not found: $CONFIG_FILE (run ./deploy.sh first)" >&2; exit 1; }

GCP_PROJECT_ID=""
GCP_BILLING_ACCOUNT_ID=""
BUDGET_CURRENCY="USD"
BILLING_BQ_DATASET=""
BILLING_BQ_TABLE=""
NET_BUDGET_AMOUNT=""
load_config_keys "$CONFIG_FILE" GCP_PROJECT_ID GCP_BILLING_ACCOUNT_ID BUDGET_CURRENCY BILLING_BQ_DATASET BILLING_BQ_TABLE NET_BUDGET_AMOUNT

[ -n "$GCP_PROJECT_ID" ] || { echo "ERROR: GCP_PROJECT_ID is missing in $CONFIG_FILE" >&2; exit 1; }
[ -n "$GCP_BILLING_ACCOUNT_ID" ] || { echo "ERROR: GCP_BILLING_ACCOUNT_ID is missing in $CONFIG_FILE" >&2; exit 1; }
[[ "$GCP_PROJECT_ID" =~ ^[a-z][-a-z0-9]{4,28}[a-z0-9]$ ]] || { echo "ERROR: invalid GCP_PROJECT_ID '$GCP_PROJECT_ID'" >&2; exit 1; }
[[ "$GCP_BILLING_ACCOUNT_ID" =~ ^[A-Z0-9]{6}-[A-Z0-9]{6}-[A-Z0-9]{6}$ ]] || { echo "ERROR: invalid GCP_BILLING_ACCOUNT_ID format" >&2; exit 1; }

DATASET="${DATASET_OVERRIDE:-${BILLING_BQ_DATASET:-billing_export}}"
[[ "$DATASET" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] && [ "${#DATASET}" -le 1024 ] || { echo "ERROR: invalid BigQuery dataset '$DATASET'" >&2; exit 1; }

CURRENCY="$(printf '%s' "${BUDGET_CURRENCY:-USD}" | tr '[:lower:]' '[:upper:]')"
[[ "$CURRENCY" =~ ^[A-Z]{3}$ ]] || { echo "ERROR: invalid BUDGET_CURRENCY '$CURRENCY'" >&2; exit 1; }

apply_gcloud_proxy "$CONFIG_FILE"

find_gcloud() {
  if command -v gcloud >/dev/null 2>&1; then command -v gcloud; return 0; fi
  for cand in \
    "/opt/homebrew/share/google-cloud-sdk/bin/gcloud" \
    "/usr/local/share/google-cloud-sdk/bin/gcloud" \
    "${HOME}/google-cloud-sdk/bin/gcloud" \
    "/snap/bin/gcloud"; do
    [ -x "$cand" ] && { printf '%s\n' "$cand"; return 0; }
  done
  return 1
}

if [ "$DRY_RUN" -eq 0 ]; then
  GCLOUD_BIN="$(find_gcloud)" || { echo "ERROR: gcloud not found." >&2; exit 1; }
  ACCT_CURRENCY="$("$GCLOUD_BIN" billing accounts describe "$GCP_BILLING_ACCOUNT_ID" --format="value(currencyCode)" 2>/dev/null || true)"
  ACCT_CURRENCY="$(trim_config_value "$ACCT_CURRENCY")"
  if [ -n "$ACCT_CURRENCY" ] && [ "$ACCT_CURRENCY" != "$CURRENCY" ]; then
    echo "WARNING: BUDGET_CURRENCY ($CURRENCY) differs from billing account currency ($ACCT_CURRENCY); using $ACCT_CURRENCY for net budget." >&2
    CURRENCY="$ACCT_CURRENCY"
  fi
else
  GCLOUD_BIN="gcloud"
fi

if [ -n "$NET_BUDGET_OVERRIDE" ]; then
  NET_AMOUNT="$NET_BUDGET_OVERRIDE"
elif [ -n "$NET_BUDGET_AMOUNT" ]; then
  NET_AMOUNT="$NET_BUDGET_AMOUNT"
elif [ "$CURRENCY" = "JPY" ]; then
  NET_AMOUNT="150"
else
  NET_AMOUNT="1"
fi
[[ "$NET_AMOUNT" =~ ^[1-9][0-9]*$ ]] || { echo "ERROR: net budget amount '$NET_AMOUNT' must be a positive integer" >&2; exit 1; }

BILLING_ID_UNDERSCORE="${GCP_BILLING_ACCOUNT_ID//-/_}"
DEFAULT_TABLE="${GCP_PROJECT_ID}.${DATASET}.gcp_billing_export_v1_${BILLING_ID_UNDERSCORE}"
TARGET_TABLE="${BILLING_BQ_TABLE:-$DEFAULT_TABLE}"
BUDGET_NAME="FreeVPS-Net-Alert-${GCP_PROJECT_ID}"

if [ "$DRY_RUN" -eq 1 ]; then
  echo "[DRY_RUN] Would enable APIs: bigquery.googleapis.com, billingbudgets.googleapis.com on ${GCP_PROJECT_ID}"
  echo "[DRY_RUN] Would ensure US BigQuery dataset: ${GCP_PROJECT_ID}.${DATASET}"
  echo "[DRY_RUN] Would ensure net-spend budget: ${BUDGET_NAME} (${NET_AMOUNT} ${CURRENCY}, credit-types-treatment=include-all-credits, thresholds 50%/100%)"
  echo "[DRY_RUN] Would ensure config keys in ${CONFIG_FILE}: BILLING_BQ_DATASET, BILLING_BQ_TABLE, BILLING_SYNC_INTERVAL_MINUTES=60, GUARD_CALIBRATION_MODE=display, GUARD_CALIBRATION_MAX_EXEMPT_RATIO=0.15"
  echo "[DRY_RUN] Console enable URL: https://console.cloud.google.com/billing/export"
  exit 0
fi

echo "=== [1/4] Enable BigQuery & Billing Budgets APIs ==="
"$GCLOUD_BIN" services enable bigquery.googleapis.com billingbudgets.googleapis.com --project="$GCP_PROJECT_ID"

echo "=== [2/4] Ensure BigQuery Dataset (${DATASET}, location=US) ==="
DS_JSON="$(python3 "${SCRIPT_DIR}/billing_bq.py" --config "$CONFIG_FILE" --project "$GCP_PROJECT_ID" --ensure-dataset "$DATASET")"
echo "$DS_JSON"

echo "=== [3/4] Ensure Net-Spend Budget Alert (${NET_AMOUNT} ${CURRENCY} after credits) ==="
if "$GCLOUD_BIN" billing budgets list --billing-account="$GCP_BILLING_ACCOUNT_ID" --format="value(displayName)" 2>/dev/null | grep -qx "$BUDGET_NAME"; then
  echo "Net budget '${BUDGET_NAME}' already exists; skipping creation."
else
  "$GCLOUD_BIN" billing budgets create \
    --billing-account="$GCP_BILLING_ACCOUNT_ID" \
    --display-name="$BUDGET_NAME" \
    --filter-projects="projects/${GCP_PROJECT_ID}" \
    --budget-amount="${NET_AMOUNT}${CURRENCY}" \
    --credit-types-treatment=include-all-credits \
    --threshold-rule=percent=0.5 \
    --threshold-rule=percent=1.0
fi

echo "=== [4/4] Update Local config.env (preserving existing keys, chmod 600) ==="
python3 - "$CONFIG_FILE" "$DATASET" "$TARGET_TABLE" <<'PY'
import os
import re
import sys
import tempfile
from pathlib import Path

cfg_path = Path(sys.argv[1])
dataset = sys.argv[2]
target_table = sys.argv[3]

lines = cfg_path.read_text(encoding="utf-8").splitlines()
existing_non_empty = {}
for raw in lines:
    stripped = raw.strip()
    if not stripped or stripped.startswith("#") or "=" not in stripped:
        continue
    k, v = stripped.split("=", 1)
    k = k.strip()
    v = v.strip().strip('"').strip("'")
    existing_non_empty[k] = v

updates = {
    "BILLING_BQ_DATASET": dataset if not existing_non_empty.get("BILLING_BQ_DATASET") else existing_non_empty["BILLING_BQ_DATASET"],
    "BILLING_BQ_TABLE": target_table if not existing_non_empty.get("BILLING_BQ_TABLE") else existing_non_empty["BILLING_BQ_TABLE"],
    "BILLING_SYNC_INTERVAL_MINUTES": existing_non_empty.get("BILLING_SYNC_INTERVAL_MINUTES") or "60",
    "GUARD_CALIBRATION_MODE": existing_non_empty.get("GUARD_CALIBRATION_MODE") or "display",
    "GUARD_CALIBRATION_MAX_EXEMPT_RATIO": existing_non_empty.get("GUARD_CALIBRATION_MAX_EXEMPT_RATIO") or "0.15",
}

seen = set()
out = []
for raw in lines:
    m = re.match(r"^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=", raw)
    if m and m.group(1) in updates:
        key = m.group(1)
        out.append(f'{key}="{updates[key]}"')
        seen.add(key)
    else:
        out.append(raw)
for key, value in updates.items():
    if key not in seen:
        out.append(f'{key}="{value}"')

fd, tmp = tempfile.mkstemp(prefix=".config.", dir=str(cfg_path.parent))
try:
    os.fchmod(fd, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        fh.write("\n".join(out) + "\n")
        fh.flush()
        os.fsync(fh.fileno())
    os.replace(tmp, cfg_path)
except Exception:
    try:
        os.unlink(tmp)
    except OSError:
        pass
    raise
PY

echo ""
echo "Setup complete! One manual click remains in GCP Console (if not enabled yet):"
echo "  1. Open: https://console.cloud.google.com/billing/export"
echo "  2. Select tab 'BIGQUERY EXPORT'"
echo "  3. Enable 'Standard usage cost' (recommended) or 'Detailed usage cost'"
echo "     - Project : ${GCP_PROJECT_ID}"
echo "     - Dataset : ${DATASET}"
echo "  4. Save. Note: export does not backfill history; initial table creation may take a few hours."
echo "  5. Verify later with: ./scripts/check_billing.sh"

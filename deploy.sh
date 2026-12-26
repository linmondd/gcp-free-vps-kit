#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${GCP_VPS_CONFIG:-${REPO_DIR}/config.env}"
CONFIG_EXPLICIT=0
[ -n "${GCP_VPS_CONFIG:-}" ] && CONFIG_EXPLICIT=1
LOCAL_DIR_EXPLICIT=0
if [ -n "${LOCAL_DIR:-}" ]; then
  LOCAL_DIR_EXPLICIT=1
fi
ALLOW_PAID_REGION=0
NON_INTERACTIVE=0
FORCE_RESET_XUI=0
CFG_TMP=""
trap 'rm -f ${CFG_TMP:+"$CFG_TMP"}' EXIT

require_option_value() {
  if [ "$#" -lt 2 ] || [ -z "${2:-}" ] || [[ "${2:-}" == --* ]]; then
    echo "ERROR: missing path for $1" >&2
    exit 1
  fi
}

while [ "$#" -gt 0 ]; do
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
    --allow-paid-region)
      ALLOW_PAID_REGION=1
      shift
      ;;
    --force-reset-3xui)
      FORCE_RESET_XUI=1
      shift
      ;;
    --yes|--non-interactive)
      NON_INTERACTIVE=1
      shift
      ;;
    -h|--help)
      cat <<'EOF'
Usage: ./deploy.sh [options]

Options:
  --config <path>         Use a custom config.env file (default: ./config.env)
  --local-dir <path>      Store keys, credentials and QR output in this directory
  --allow-paid-region     Allow GCP regions outside Always Free US regions
  --force-reset-3xui      Explicitly back up DB and replace existing 443/shadowrocket-client inbound
  --yes, --non-interactive
                          Run without prompts using existing config.env/env vars
  -h, --help              Show this help
EOF
      exit 0
      ;;
    *)
      echo "ERROR: unknown argument '$1'" >&2
      exit 1
      ;;
  esac
done

if ! command -v python3 >/dev/null 2>&1; then
  echo "ERROR: required command 'python3' not found in PATH." >&2
  exit 1
fi

if [ "$LOCAL_DIR_EXPLICIT" -eq 0 ]; then
  if [ "$CONFIG_EXPLICIT" -eq 1 ]; then
    CONFIG_PROFILE="$(python3 - "$REPO_DIR" "$CONFIG_FILE" <<'PY'
import hashlib
import os
import re
import sys
repo = os.path.realpath(sys.argv[1])
default = os.path.realpath(os.path.join(repo, "config.env"))
config = os.path.realpath(os.path.expanduser(sys.argv[2]))
if config == default:
    print("")
else:
    name = os.path.basename(config)
    if name.endswith(".env"):
        name = name[:-4]
    stem = re.sub(r"[^A-Za-z0-9._-]", "_", name).strip(".") or "config"
    digest = hashlib.sha256(config.encode("utf-8")).hexdigest()[:10]
    print(f"{stem}-{digest}")
PY
)"
    if [ -n "$CONFIG_PROFILE" ]; then
      LOCAL_DIR="${REPO_DIR}/local/${CONFIG_PROFILE}"
    else
      LOCAL_DIR="${REPO_DIR}/local"
    fi
  else
    LOCAL_DIR="${REPO_DIR}/local"
  fi
fi

assert_safe_path() {
  local label="$1"
  local value="$2"
  if [[ "$value" == *\"* || "$value" == *%* || "$value" =~ [[:cntrl:]] ]]; then
    echo "ERROR: ${label} contains a double quote, percent sign, newline, or control character." >&2
    exit 1
  fi
}
assert_safe_path "REPO_DIR" "$REPO_DIR"
assert_safe_path "CONFIG_FILE" "$CONFIG_FILE"
assert_safe_path "LOCAL_DIR" "$LOCAL_DIR"

find_gcloud() {
  if command -v gcloud >/dev/null 2>&1; then
    command -v gcloud
    return 0
  fi
  for cand in \
    "/opt/homebrew/share/google-cloud-sdk/bin/gcloud" \
    "/usr/local/share/google-cloud-sdk/bin/gcloud" \
    "${HOME}/google-cloud-sdk/bin/gcloud" \
    "/snap/bin/gcloud"; do
    if [ -x "$cand" ]; then
      printf '%s\n' "$cand"
      return 0
    fi
  done
  return 1
}

GCLOUD_BIN="$(find_gcloud)" || {
  echo "ERROR: Google Cloud CLI (gcloud) not found." >&2
  echo "Install on macOS: brew install --cask gcloud-cli" >&2
  echo "Install on Linux: https://cloud.google.com/sdk/docs/install" >&2
  exit 1
}
assert_safe_path "GCLOUD_BIN" "$GCLOUD_BIN"
export PATH="$(dirname "$GCLOUD_BIN"):$PATH"

for cmd in ssh-keygen jq curl ssh scp openssl; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: required command '$cmd' not found in PATH." >&2
    exit 1
  fi
done
echo "Note: qrencode is optional; QR output is skipped when it is unavailable."

ACTIVE_ACCOUNT="$("$GCLOUD_BIN" auth list --filter=status:ACTIVE --format='value(account)' | head -n 1 || true)"
if [ -z "$ACTIVE_ACCOUNT" ]; then
  echo "You are not logged in to gcloud yet."
  echo "Run: gcloud auth login"
  exit 1
fi
echo "Active gcloud account: $ACTIVE_ACCOUNT"

# Safe defaults
GCP_PROJECT_ID="${GCP_PROJECT_ID:-}"
GCP_BILLING_ACCOUNT_ID="${GCP_BILLING_ACCOUNT_ID:-}"
GCP_REGION="${GCP_REGION:-us-west1}"
GCP_ZONE="${GCP_ZONE:-us-west1-b}"
VM_NAME="${VM_NAME:-gcp-free-proxy}"
SSH_USER="${SSH_USER:-vpsadmin}"
STATIC_IP_MODE="${STATIC_IP_MODE:-ephemeral}"
REALITY_SNI="${REALITY_SNI:-aws.amazon.com}"
NODE_REMARK="${NODE_REMARK:-GCP-Free-Reality}"
PANEL_PORT="${PANEL_PORT:-20530}"
WARN_GIB="${WARN_GIB:-190}"
LIMIT_GIB="${LIMIT_GIB:-200}"
BUDGET_AMOUNT="${BUDGET_AMOUNT:-10}"
BUDGET_CURRENCY="${BUDGET_CURRENCY:-USD}"
NET_BUDGET_AMOUNT="${NET_BUDGET_AMOUNT:-}"
CREDIT_NOTE="${CREDIT_NOTE:-Always Free + 可选月度赠金}"
CREDIT_BALANCE_BASELINE="${CREDIT_BALANCE_BASELINE:-}"
CREDIT_BALANCE_CURRENCY="${CREDIT_BALANCE_CURRENCY:-}"
CREDIT_BALANCE_AS_OF="${CREDIT_BALANCE_AS_OF:-}"
BILLING_BQ_DATASET="${BILLING_BQ_DATASET:-}"
BILLING_BQ_TABLE="${BILLING_BQ_TABLE:-}"
BILLING_SYNC_INTERVAL_MINUTES="${BILLING_SYNC_INTERVAL_MINUTES:-60}"
GUARD_CALIBRATION_MODE="${GUARD_CALIBRATION_MODE:-display}"
GUARD_CALIBRATION_MAX_EXEMPT_RATIO="${GUARD_CALIBRATION_MAX_EXEMPT_RATIO:-0.15}"

trim_whitespace() {
  local value="$1"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  printf '%s' "$value"
}

# Same value semantics as scripts/common.sh: quoted values end at the closing
# quote (inline comments after it are ignored); unquoted values drop "  # ...".
parse_env_value() {
  local value="$1"
  local q rest inner tail trimmed_tail
  case "$value" in
    \"*|\'*)
      q="${value:0:1}"
      rest="${value:1}"
      case "$rest" in
        *"$q"*)
          inner="${rest%%"$q"*}"
          tail="${rest#"$inner$q"}"
          trimmed_tail="$(trim_whitespace "$tail")"
          if [ -z "$trimmed_tail" ] || [[ "$trimmed_tail" == \#* ]]; then
            value="$inner"
          elif [ "${#value}" -ge 2 ] && [ "${value: -1}" = "$q" ]; then
            value="${value:1:${#value}-2}"
          fi
          ;;
        *)
          value="$rest"
          ;;
      esac
      ;;
    *)
      value="${value%%[[:space:]]#*}"
      value="$(trim_whitespace "$value")"
      ;;
  esac
  printf '%s' "$value"
}

redact_proxy_url() {
  printf '%s' "$1" | sed -E 's#(://)[^/[:space:]]+@#\1***@#'
}

load_env_file() {
  local file="$1"
  local k v
  [ -f "$file" ] || return 0
  while IFS='=' read -r k v || [ -n "${k:-}" ]; do
    k="$(trim_whitespace "$k")"
    v="$(trim_whitespace "${v:-}")"
    [ -z "$k" ] && continue
    case "$k" in \#*) continue ;; esac
    v="$(parse_env_value "$v")"
    # Empty config values must not erase defaults or explicit environment values.
    [ -z "$v" ] && continue
    case "$k" in
      GCP_PROJECT_ID|GCP_BILLING_ACCOUNT_ID|GCP_REGION|GCP_ZONE|VM_NAME|SSH_USER|STATIC_IP_MODE|REALITY_SNI|NODE_REMARK|PANEL_PORT|WARN_GIB|LIMIT_GIB|BUDGET_AMOUNT|BUDGET_CURRENCY|NET_BUDGET_AMOUNT|CREDIT_NOTE|CREDIT_BALANCE_BASELINE|CREDIT_BALANCE_CURRENCY|CREDIT_BALANCE_AS_OF|BILLING_BQ_DATASET|BILLING_BQ_TABLE|BILLING_SYNC_INTERVAL_MINUTES|GUARD_CALIBRATION_MODE|GUARD_CALIBRATION_MAX_EXEMPT_RATIO|PROXY_URL)
        printf -v "$k" '%s' "$v"
        ;;
    esac
  done < "$file"
}

load_env_file "$CONFIG_FILE"
PROXY_URL="$(trim_whitespace "${PROXY_URL:-}")"
if [ -z "$PROXY_URL" ] && [ -n "${GCP_VPS_PROXY_URL:-}" ]; then
  PROXY_URL="$(trim_whitespace "$GCP_VPS_PROXY_URL")"
fi

# PROXY_URL (optional): export proxy env for gcloud on networks where Google
# endpoints are unreachable. Same semantics as scripts/common.sh helper.
if [ -n "${PROXY_URL:-}" ]; then
  if ! [[ "$PROXY_URL" =~ ^(https?|socks5h?)://[^[:space:]\"\'\\]+$ ]]; then
    echo "ERROR: invalid PROXY_URL (expected http(s):// or socks5(h):// URL without spaces or quotes)." >&2
    exit 1
  fi
  export HTTPS_PROXY="$PROXY_URL" HTTP_PROXY="$PROXY_URL"
  export https_proxy="$PROXY_URL" http_proxy="$PROXY_URL"
  echo "INFO: PROXY_URL enabled; Google API traffic goes via $(redact_proxy_url "$PROXY_URL")"
fi

prompt_default() {
  local var_name="$1"
  local label="$2"
  local default_val="$3"
  local ans=""
  read -r -p "${label} [${default_val}]: " ans
  if [ -z "$ans" ]; then
    printf -v "$var_name" '%s' "$default_val"
  else
    printf -v "$var_name" '%s' "$ans"
  fi
}

if [ "$NON_INTERACTIVE" -eq 0 ] && { [ -z "$GCP_PROJECT_ID" ] || [ -z "$GCP_BILLING_ACCOUNT_ID" ] || [ ! -f "$CONFIG_FILE" ]; }; then
  echo ""
  echo "=== Interactive Setup (Always Free Guardrails Enabled) ==="
  echo "Available open GCP Billing Accounts:"
  "$GCLOUD_BIN" billing accounts list --filter="open=true" --format="table(name.basename():label=BILLING_ID,displayName:label=NAME)" || true
  echo ""

  default_billing="${GCP_BILLING_ACCOUNT_ID}"
  if [ -z "$default_billing" ]; then
    default_billing="$("$GCLOUD_BIN" billing accounts list --filter="open=true" --format="value(name.basename())" | head -n 1 || true)"
  fi
  while [ -z "$GCP_BILLING_ACCOUNT_ID" ]; do
    prompt_default GCP_BILLING_ACCOUNT_ID "Billing Account ID" "$default_billing"
  done

  default_proj="${GCP_PROJECT_ID:-gcp-free-vps-$(openssl rand -hex 2)}"
  prompt_default GCP_PROJECT_ID "New or existing GCP Project ID" "$default_proj"

  echo "Always Free US Regions: 1) us-west1 (Oregon, best for Asia)  2) us-central1 (Iowa)  3) us-east1 (South Carolina)"
  prompt_default GCP_REGION "GCP Region" "$GCP_REGION"
  case "$GCP_REGION" in
    us-west1)    default_zone="us-west1-b" ;;
    us-central1) default_zone="us-central1-a" ;;
    us-east1)    default_zone="us-east1-b" ;;
    *)           default_zone="${GCP_REGION}-b" ;;
  esac
  [ -n "$GCP_ZONE" ] && [[ "$GCP_ZONE" == "${GCP_REGION}-"* ]] && default_zone="$GCP_ZONE"
  prompt_default GCP_ZONE "GCP Zone" "$default_zone"
  prompt_default VM_NAME "VM Instance Name" "$VM_NAME"
  prompt_default SSH_USER "Linux SSH Username" "$SSH_USER"
  echo "IP Mode: 'ephemeral' (free when VM off, IP changes on restart) or 'static' (fixed IP, ~\$3.65/mo if not covered; \$0.01/hr if left detached)"
  prompt_default STATIC_IP_MODE "External IP Mode (ephemeral/static)" "$STATIC_IP_MODE"
  prompt_default REALITY_SNI "REALITY Masquerade SNI" "$REALITY_SNI"
  prompt_default NODE_REMARK "Client Node Name" "$NODE_REMARK"
  prompt_default WARN_GIB "Traffic Warning Threshold (GiB)" "$WARN_GIB"
  prompt_default LIMIT_GIB "Traffic Cutoff Threshold (GiB)" "$LIMIT_GIB"
fi

# Validate inputs strictly
[[ "$GCP_REGION" =~ ^[a-z]+-[a-z]+[0-9]+$ ]] || {
  echo "ERROR: invalid GCP_REGION '$GCP_REGION' (expected format like us-west1)." >&2
  exit 1
}
[[ "$GCP_ZONE" =~ ^[a-z]+-[a-z]+[0-9]+-[a-z]$ ]] || {
  echo "ERROR: invalid GCP_ZONE '$GCP_ZONE' (expected format like us-west1-b)." >&2
  exit 1
}
if [ "$ALLOW_PAID_REGION" -eq 0 ]; then
  case "$GCP_REGION" in
    us-west1|us-central1|us-east1) ;;
    *)
      echo "ERROR: Region '$GCP_REGION' is NOT in GCP Always Free US regions (us-west1, us-central1, us-east1)." >&2
      echo "Use us-west1 for free e2-micro compute, or pass --allow-paid-region explicitly." >&2
      exit 1
      ;;
  esac
fi

if [[ "$GCP_ZONE" != "${GCP_REGION}-"* ]]; then
  echo "ERROR: GCP_ZONE '$GCP_ZONE' does not match GCP_REGION '$GCP_REGION'." >&2
  exit 1
fi
[[ "$GCP_PROJECT_ID" =~ ^[a-z][-a-z0-9]{4,28}[a-z0-9]$ ]] || {
  echo "ERROR: invalid GCP_PROJECT_ID '$GCP_PROJECT_ID' (must be 6-30 lowercase letters, digits, hyphens)." >&2
  exit 1
}
[[ "$VM_NAME" =~ ^[a-z][-a-z0-9]{1,61}[a-z0-9]$ ]] || {
  echo "ERROR: invalid VM_NAME '$VM_NAME'." >&2
  exit 1
}
[[ "$SSH_USER" =~ ^[a-z_][a-z0-9_-]{1,31}$ ]] || {
  echo "ERROR: invalid SSH_USER '$SSH_USER'." >&2
  exit 1
}
if [ "$SSH_USER" = "root" ]; then
  echo "ERROR: SSH_USER must not be root." >&2
  exit 1
fi
[[ "$GCP_BILLING_ACCOUNT_ID" =~ ^[A-Z0-9]{6}-[A-Z0-9]{6}-[A-Z0-9]{6}$ ]] || {
  echo "ERROR: invalid GCP_BILLING_ACCOUNT_ID '$GCP_BILLING_ACCOUNT_ID' (expected format XXXXXX-XXXXXX-XXXXXX)." >&2
  exit 1
}
if [[ "$REALITY_SNI" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "ERROR: REALITY_SNI must be a hostname, not an IPv4 literal." >&2
  exit 1
fi
if [[ "$REALITY_SNI" == *:* ]]; then
  echo "ERROR: REALITY_SNI must be a hostname, not an IPv6 literal." >&2
  exit 1
fi
[[ "$REALITY_SNI" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+$ ]] || {
  echo "ERROR: invalid REALITY_SNI '$REALITY_SNI' (must be a valid hostname)." >&2
  exit 1
}
if [[ "$CREDIT_NOTE" == *\"* || "$CREDIT_NOTE" == *\'* || "$CREDIT_NOTE" =~ [[:cntrl:]] ]]; then
  echo "ERROR: CREDIT_NOTE must not contain newlines, control characters, or single/double quotes." >&2
  exit 1
fi
[[ "$NODE_REMARK" =~ ^[A-Za-z0-9._\ -]{1,64}$ ]] || {
  echo "ERROR: invalid NODE_REMARK '$NODE_REMARK' (use 1-64 chars from A-Za-z0-9._ -)." >&2
  exit 1
}
[[ "$WARN_GIB" =~ ^[1-9][0-9]*$ ]] && [[ "$LIMIT_GIB" =~ ^[1-9][0-9]*$ ]] && [ "$LIMIT_GIB" -le 100000 ] && [ "$WARN_GIB" -le "$LIMIT_GIB" ] || {
  echo "ERROR: WARN_GIB ($WARN_GIB) and LIMIT_GIB ($LIMIT_GIB) must be integers between 1 and 100000 (no leading zeros) with WARN_GIB <= LIMIT_GIB." >&2
  exit 1
}
[[ "$BUDGET_AMOUNT" =~ ^[1-9][0-9]*$ ]] || {
  echo "ERROR: BUDGET_AMOUNT '$BUDGET_AMOUNT' must be a positive integer without leading zeros." >&2
  exit 1
}
[[ "$BUDGET_CURRENCY" =~ ^[A-Z]{3}$ ]] || {
  echo "ERROR: BUDGET_CURRENCY '$BUDGET_CURRENCY' must be a 3-letter ISO currency code (e.g. USD, JPY)." >&2
  exit 1
}
[[ "$PANEL_PORT" =~ ^[1-9][0-9]*$ ]] && [ "$PANEL_PORT" -ge 1024 ] && [ "$PANEL_PORT" -le 65535 ] && [ "$PANEL_PORT" -ne 2096 ] || {
  echo "ERROR: invalid PANEL_PORT '$PANEL_PORT' (must be 1024-65535 and not the disabled subscription port 2096)." >&2
  exit 1
}
case "$STATIC_IP_MODE" in
  ephemeral|static) ;;
  *) echo "ERROR: STATIC_IP_MODE must be 'ephemeral' or 'static'." >&2; exit 1 ;;
esac
if [ -n "$NET_BUDGET_AMOUNT" ] && ! [[ "$NET_BUDGET_AMOUNT" =~ ^[1-9][0-9]*$ ]]; then
  echo "ERROR: NET_BUDGET_AMOUNT '$NET_BUDGET_AMOUNT' must be a positive integer." >&2
  exit 1
fi
if [ -n "$CREDIT_BALANCE_BASELINE" ]; then
  if ! [[ "$CREDIT_BALANCE_BASELINE" =~ ^[0-9]+(\.[0-9]{1,4})?$ ]]; then
    echo "ERROR: invalid CREDIT_BALANCE_BASELINE (expected non-negative number with up to 4 decimals)." >&2
    exit 1
  fi
  if ! python3 - "$CREDIT_BALANCE_BASELINE" <<'PY'
import math, sys
v = float(sys.argv[1])
if not math.isfinite(v) or v < 0.0 or v > 100000000.0:
    raise SystemExit(1)
PY
  then
    echo "ERROR: CREDIT_BALANCE_BASELINE must be between 0 and 100000000." >&2
    exit 1
  fi
fi
if [ -n "$CREDIT_BALANCE_CURRENCY" ] && ! [[ "$CREDIT_BALANCE_CURRENCY" =~ ^[A-Z]{3}$ ]]; then
  echo "ERROR: CREDIT_BALANCE_CURRENCY must be a 3-letter ISO currency code (e.g. USD, JPY)." >&2
  exit 1
fi
if [ -n "$CREDIT_BALANCE_AS_OF" ] && ! [[ "$CREDIT_BALANCE_AS_OF" =~ ^[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])(T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?(Z|[+-][0-9]{2}:[0-9]{2}))?$ ]]; then
  echo "ERROR: invalid CREDIT_BALANCE_AS_OF (expected YYYY-MM-DD or RFC3339 timestamp)." >&2
  exit 1
fi
if [ -n "$BILLING_BQ_DATASET" ] && { ! [[ "$BILLING_BQ_DATASET" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || [ "${#BILLING_BQ_DATASET}" -gt 1024 ]; }; then
  echo "ERROR: invalid BILLING_BQ_DATASET '$BILLING_BQ_DATASET'." >&2
  exit 1
fi
if [ -n "$BILLING_BQ_TABLE" ] && ! [[ "$BILLING_BQ_TABLE" =~ ^[a-z][-a-z0-9]{4,29}\.[A-Za-z_][A-Za-z0-9_]*\.[A-Za-z_][A-Za-z0-9_]*$ ]]; then
  echo "ERROR: invalid BILLING_BQ_TABLE '$BILLING_BQ_TABLE' (expected project.dataset.table)." >&2
  exit 1
fi
if ! [[ "$BILLING_SYNC_INTERVAL_MINUTES" =~ ^[1-9][0-9]*$ ]] || [ "$BILLING_SYNC_INTERVAL_MINUTES" -lt 5 ] || [ "$BILLING_SYNC_INTERVAL_MINUTES" -gt 1440 ]; then
  echo "ERROR: BILLING_SYNC_INTERVAL_MINUTES must be an integer between 5 and 1440." >&2
  exit 1
fi
case "$GUARD_CALIBRATION_MODE" in
  display|daily_writeback) ;;
  *) echo "ERROR: GUARD_CALIBRATION_MODE must be 'display' or 'daily_writeback'." >&2; exit 1 ;;
esac
if ! python3 - "$GUARD_CALIBRATION_MAX_EXEMPT_RATIO" <<'PY'
import math
import sys
try:
    v = float(sys.argv[1])
except ValueError:
    raise SystemExit(1)
if not math.isfinite(v) or v < 0.0 or v > 0.25:
    raise SystemExit(1)
PY
then
  echo "ERROR: GUARD_CALIBRATION_MAX_EXEMPT_RATIO must be a number between 0 and 0.25." >&2
  exit 1
fi

WARN_BYTES=$((WARN_GIB * 1073741824))
LIMIT_BYTES=$((LIMIT_GIB * 1073741824))

# Save clean config.env atomically with chmod 600
umask 077
mkdir -p "$(dirname "$CONFIG_FILE")"
CFG_TMP="$(mktemp "${CONFIG_FILE}.tmp.XXXXXX")"
cat <<EOF > "$CFG_TMP"
GCP_PROJECT_ID="${GCP_PROJECT_ID}"
GCP_BILLING_ACCOUNT_ID="${GCP_BILLING_ACCOUNT_ID}"
GCP_REGION="${GCP_REGION}"
GCP_ZONE="${GCP_ZONE}"
VM_NAME="${VM_NAME}"
SSH_USER="${SSH_USER}"
STATIC_IP_MODE="${STATIC_IP_MODE}"
REALITY_SNI="${REALITY_SNI}"
NODE_REMARK="${NODE_REMARK}"
PANEL_PORT="${PANEL_PORT}"
WARN_GIB="${WARN_GIB}"
LIMIT_GIB="${LIMIT_GIB}"
BUDGET_AMOUNT="${BUDGET_AMOUNT}"
BUDGET_CURRENCY="${BUDGET_CURRENCY}"
NET_BUDGET_AMOUNT="${NET_BUDGET_AMOUNT}"
CREDIT_NOTE="${CREDIT_NOTE}"
CREDIT_BALANCE_BASELINE="${CREDIT_BALANCE_BASELINE}"
CREDIT_BALANCE_CURRENCY="${CREDIT_BALANCE_CURRENCY}"
CREDIT_BALANCE_AS_OF="${CREDIT_BALANCE_AS_OF}"
BILLING_BQ_DATASET="${BILLING_BQ_DATASET}"
BILLING_BQ_TABLE="${BILLING_BQ_TABLE}"
BILLING_SYNC_INTERVAL_MINUTES="${BILLING_SYNC_INTERVAL_MINUTES}"
GUARD_CALIBRATION_MODE="${GUARD_CALIBRATION_MODE}"
GUARD_CALIBRATION_MAX_EXEMPT_RATIO="${GUARD_CALIBRATION_MAX_EXEMPT_RATIO}"
PROXY_URL="${PROXY_URL:-}"
EOF
chmod 600 "$CFG_TMP"
mv -f "$CFG_TMP" "$CONFIG_FILE"

mkdir -p "$LOCAL_DIR"
chmod 700 "$LOCAL_DIR"

echo ""
echo "=== [1/8] Create Project, Link Billing & Lock STANDARD Network Tier ==="
PROJECT_CREATED=0
if ! "$GCLOUD_BIN" projects describe "$GCP_PROJECT_ID" >/dev/null 2>&1; then
  "$GCLOUD_BIN" projects create "$GCP_PROJECT_ID" --name="$GCP_PROJECT_ID"
  PROJECT_CREATED=1
fi
"$GCLOUD_BIN" billing projects link "$GCP_PROJECT_ID" --billing-account="$GCP_BILLING_ACCOUNT_ID"
"$GCLOUD_BIN" services enable compute.googleapis.com iap.googleapis.com billingbudgets.googleapis.com iam.googleapis.com --project="$GCP_PROJECT_ID"

TIER_LOCKED=0
for attempt in $(seq 1 5); do
  if "$GCLOUD_BIN" compute project-info update --default-network-tier=STANDARD --project="$GCP_PROJECT_ID" >/dev/null 2>&1; then
    TIER_LOCKED=1
    break
  fi
  sleep 3
done
if [ "$TIER_LOCKED" -ne 1 ]; then
  echo "WARNING: could not update project-level default-network-tier=STANDARD; VM creation will still enforce --network-tier=STANDARD." >&2
fi

SA_EMAIL="vps-minimal-sa@${GCP_PROJECT_ID}.iam.gserviceaccount.com"
if ! "$GCLOUD_BIN" iam service-accounts describe "$SA_EMAIL" --project="$GCP_PROJECT_ID" >/dev/null 2>&1; then
  "$GCLOUD_BIN" iam service-accounts create vps-minimal-sa \
    --display-name="Zero-Role Minimal VPS Service Account" \
    --project="$GCP_PROJECT_ID"
fi

echo "=== [2/8] Configure Gross-Cost Budget Alert (Best Effort) ==="
BUDGET_NAME="FreeVPS-Gross-Alert-${GCP_PROJECT_ID}"
if ! "$GCLOUD_BIN" billing budgets list --billing-account="$GCP_BILLING_ACCOUNT_ID" --format="value(displayName)" 2>/dev/null | grep -qx "$BUDGET_NAME"; then
  "$GCLOUD_BIN" billing budgets create \
    --billing-account="$GCP_BILLING_ACCOUNT_ID" \
    --display-name="$BUDGET_NAME" \
    --filter-projects="projects/${GCP_PROJECT_ID}" \
    --budget-amount="${BUDGET_AMOUNT}${BUDGET_CURRENCY}" \
    --credit-types-treatment=exclude-all-credits \
    --threshold-rule=percent=0.1 \
    --threshold-rule=percent=0.5 \
    --threshold-rule=percent=0.9 >/dev/null 2>&1 || echo "Note: Could not auto-create Billing Budget via CLI; you can set one in GCP Billing Console."
fi

echo "=== [3/8] Harden VPC Firewall (Remove Public SSH/RDP, Allow IAP SSH + 443 Only) ==="
if [ "$PROJECT_CREATED" -eq 1 ]; then
  for fw in default-allow-ssh default-allow-rdp; do
    if "$GCLOUD_BIN" compute firewall-rules describe "$fw" --project="$GCP_PROJECT_ID" >/dev/null 2>&1; then
      "$GCLOUD_BIN" compute firewall-rules delete "$fw" --project="$GCP_PROJECT_ID" --quiet
    fi
  done
else
  echo "Note: existing GCP project detected; keeping its pre-existing default VPC firewall rules untouched (project-wide rules may serve other VMs)."
fi

validate_firewall_rule() {
  local name="$1" kind="$2" json="$3"
  FW_JSON="$json" python3 - "$name" "$kind" <<'PY'
import json
import os
import sys

name, kind = sys.argv[1], sys.argv[2]
try:
    rule = json.loads(os.environ["FW_JSON"])
except json.JSONDecodeError as exc:
    print(f"ERROR: invalid JSON for firewall rule {name}: {exc}", file=sys.stderr)
    raise SystemExit(1)

def fail(message):
    print(f"ERROR: existing firewall rule {name} does not match the required least-privilege shape: {message}", file=sys.stderr)
    raise SystemExit(1)

if not isinstance(rule, dict):
    fail("unexpected JSON shape")
if rule.get("direction") != "INGRESS":
    fail(f"direction must be INGRESS (found {rule.get('direction')!r})")
if rule.get("disabled") is True or rule.get("denied"):
    fail("rule must be enabled and ALLOW-only")
network = rule.get("network") or ""
if not network.endswith("/default"):
    fail(f"rule must target the default network (found {network!r})")
if rule.get("targetTags") != ["proxy-vps"]:
    fail(f"targetTags must be exactly ['proxy-vps'] (found {rule.get('targetTags')!r})")
if rule.get("sourceTags") or rule.get("destinationRanges"):
    fail("rule must not use sourceTags or destinationRanges")
expected_sources = ["0.0.0.0/0"] if kind == "proxy" else ["35.235.240.0/20"]
if rule.get("sourceRanges") != expected_sources:
    fail(f"sourceRanges must be exactly {expected_sources} (found {rule.get('sourceRanges')!r})")
allowed = rule.get("allowed") or []
if not isinstance(allowed, list):
    fail("allowed must be a list")
pairs = []
for entry in allowed:
    if not isinstance(entry, dict):
        fail("invalid allowed entry")
    protocol = entry.get("IPProtocol")
    ports = entry.get("ports")
    if protocol not in ("tcp", "udp") or not isinstance(ports, list):
        fail(f"unexpected protocol/ports entry {entry!r}")
    pairs.append((protocol, tuple(ports)))
expected_pairs = {("tcp", ("443",)), ("udp", ("443",))} if kind == "proxy" else {("tcp", ("22",))}
if set(pairs) != expected_pairs or len(pairs) != len(expected_pairs):
    fail(f"allowed rules must be exactly {sorted(expected_pairs)} (found {sorted(set(pairs))})")
PY
}

if FW_JSON="$("$GCLOUD_BIN" compute firewall-rules describe allow-proxy-443 --project="$GCP_PROJECT_ID" --format=json 2>/dev/null)"; then
  validate_firewall_rule allow-proxy-443 proxy "$FW_JSON"
else
  "$GCLOUD_BIN" compute firewall-rules create allow-proxy-443 \
    --project="$GCP_PROJECT_ID" \
    --network=default \
    --direction=INGRESS \
    --action=ALLOW \
    --rules=tcp:443,udp:443 \
    --source-ranges=0.0.0.0/0 \
    --target-tags=proxy-vps \
    --description="Allow VLESS-Reality and optional Hysteria2 on port 443"
fi

if FW_JSON="$("$GCLOUD_BIN" compute firewall-rules describe allow-ssh-from-iap --project="$GCP_PROJECT_ID" --format=json 2>/dev/null)"; then
  validate_firewall_rule allow-ssh-from-iap iap "$FW_JSON"
else
  "$GCLOUD_BIN" compute firewall-rules create allow-ssh-from-iap \
    --project="$GCP_PROJECT_ID" \
    --network=default \
    --direction=INGRESS \
    --action=ALLOW \
    --rules=tcp:22 \
    --source-ranges=35.235.240.0/20 \
    --target-tags=proxy-vps \
    --description="Allow SSH strictly via Google Cloud IAP TCP forwarding"
fi

echo "=== [4/8] Generate Dedicated SSH Key & Provision Always Free e2-micro VM ==="
SSH_KEY_FILE="${LOCAL_DIR}/id_ed25519"
assert_safe_path "SSH_KEY_FILE" "$SSH_KEY_FILE"
if [ ! -f "$SSH_KEY_FILE" ]; then
  ssh-keygen -t ed25519 -N "" -C "${SSH_USER}@gcp-free-vps" -f "$SSH_KEY_FILE" >/dev/null
  chmod 600 "$SSH_KEY_FILE"
  chmod 644 "${SSH_KEY_FILE}.pub"
fi

SSH_META_TMP="$(mktemp)"
DESCRIBE_ERR_TMP="$(mktemp)"
CRED_TMP=""
trap 'rm -f "$SSH_META_TMP" "$DESCRIBE_ERR_TMP" ${CFG_TMP:+"$CFG_TMP"} ${CRED_TMP:+"$CRED_TMP"}' EXIT
printf '%s:%s\n' "$SSH_USER" "$(cat "${SSH_KEY_FILE}.pub")" > "$SSH_META_TMP"

validate_existing_vm() {
  INSTANCE_JSON="$INSTANCE_JSON" BOOT_DISK_JSON="$BOOT_DISK_JSON" SA_EMAIL="$SA_EMAIL" python3 - "$GCP_ZONE" "$GCP_REGION" <<'PY'
import json
import os
import sys

expected_zone, expected_region = sys.argv[1:3]

def fail(message):
    print(f"ERROR: existing VM violates deployment redlines: {message}", file=sys.stderr)
    raise SystemExit(1)

try:
    instance = json.loads(os.environ["INSTANCE_JSON"])
    boot_disk = json.loads(os.environ["BOOT_DISK_JSON"])
except (KeyError, json.JSONDecodeError) as exc:
    fail(f"invalid describe JSON ({exc})")

zone = instance.get("zone", "").rstrip("/").split("/")[-1]
if zone != expected_zone:
    fail(f"zone is '{zone}', expected '{expected_zone}'")
if expected_zone.rsplit("-", 1)[0] != expected_region:
    fail(f"zone '{expected_zone}' is outside region '{expected_region}'")
machine_type = instance.get("machineType", "").rstrip("/").split("/")[-1]
if machine_type != "e2-micro":
    fail(f"machine type is '{machine_type}', expected 'e2-micro'")
scheduling = instance.get("scheduling") or {}
provisioning = scheduling.get("provisioningModel", "UNKNOWN")
if provisioning != "STANDARD" or bool(scheduling.get("preemptible", False)):
    fail(f"scheduling must be non-preemptible STANDARD (found provisioningModel={provisioning!r}, preemptible={scheduling.get('preemptible')!r})")
accounts = instance.get("serviceAccounts") or []
expected_sa = os.environ.get("SA_EMAIL", "")
if len(accounts) != 1 or not isinstance(accounts[0], dict) or accounts[0].get("email") != expected_sa or bool(accounts[0].get("scopes")):
    fail(f"VM must use the dedicated minimal service account {expected_sa!r} with zero scopes (--no-scopes)")
raw_disks = instance.get("disks") or []
if len(raw_disks) != 1:
    fail(f"expected exactly one disk attached (found {len(raw_disks)})")
boot_disks = [disk for disk in raw_disks if isinstance(disk, dict) and disk.get("boot") is True]
if len(boot_disks) != 1:
    fail("expected exactly one boot disk")
try:
    instance_disk_size = int(str(boot_disks[0].get("diskSizeGb", "")))
    disk_size = int(str(boot_disk.get("sizeGb", "")))
except ValueError:
    fail("boot disk size is missing or invalid")
if instance_disk_size <= 0 or instance_disk_size > 30 or disk_size <= 0 or disk_size > 30:
    fail(f"boot disk must be <=30GB (instance={instance_disk_size}GB, disk={disk_size}GB)")
disk_type = boot_disk.get("type", "").rstrip("/").split("/")[-1]
if disk_type != "pd-standard":
    fail(f"boot disk type is '{disk_type}', expected 'pd-standard'")
interfaces = instance.get("networkInterfaces") or []
tiers = [
    access.get("networkTier")
    for interface in interfaces if isinstance(interface, dict)
    for access in (interface.get("accessConfigs") or []) if isinstance(access, dict)
]
if not tiers or any(tier != "STANDARD" for tier in tiers):
    fail(f"all external access configs must use networkTier=STANDARD (found {tiers})")
PY
}

CREATED_NEW_VM=0
if ! INSTANCE_JSON="$("$GCLOUD_BIN" compute instances describe "$VM_NAME" --zone="$GCP_ZONE" --project="$GCP_PROJECT_ID" --format=json 2>"$DESCRIBE_ERR_TMP")"; then
  if grep -Eqi "instances/${VM_NAME}([^A-Za-z0-9-]|$)" "$DESCRIBE_ERR_TMP" && grep -Eqi 'not found|NOT_FOUND|HTTPError 404' "$DESCRIBE_ERR_TMP"; then
    "$GCLOUD_BIN" compute instances create "$VM_NAME" \
      --project="$GCP_PROJECT_ID" \
      --zone="$GCP_ZONE" \
      --machine-type=e2-micro \
      --provisioning-model=STANDARD \
      --image-family=debian-12 \
      --image-project=debian-cloud \
      --boot-disk-size=30GB \
      --boot-disk-type=pd-standard \
      --network-tier=STANDARD \
      --tags=proxy-vps \
      --service-account="$SA_EMAIL" \
      --no-scopes \
      --metadata=block-project-ssh-keys=true,enable-oslogin=FALSE \
      --metadata-from-file=ssh-keys="$SSH_META_TMP"
    CREATED_NEW_VM=1
  else
    cat "$DESCRIBE_ERR_TMP" >&2
    echo "ERROR: instances describe failed with an API error other than NotFound; refusing to create or reuse a VM." >&2
    exit 1
  fi
else
  if [ "$(printf '%s' "$INSTANCE_JSON" | jq -re '.disks | length')" != "1" ]; then
    echo "ERROR: existing VM must have exactly one attached boot disk (no extra data disks)." >&2
    exit 1
  fi
  BOOT_DISK_NAME="$(printf '%s' "$INSTANCE_JSON" | jq -re '[.disks[] | select(.boot == true)] | if length == 1 then .[0].source | split("/")[-1] else error("expected exactly one boot disk") end')" || {
    echo "ERROR: failed to identify the existing VM boot disk." >&2
    exit 1
  }
  BOOT_DISK_JSON="$("$GCLOUD_BIN" compute disks describe "$BOOT_DISK_NAME" --zone="$GCP_ZONE" --project="$GCP_PROJECT_ID" --format=json 2>"$DESCRIBE_ERR_TMP")" || {
    cat "$DESCRIBE_ERR_TMP" >&2
    echo "ERROR: failed to describe existing VM boot disk '$BOOT_DISK_NAME'." >&2
    exit 1
  }
  validate_existing_vm
  "$GCLOUD_BIN" compute instances add-metadata "$VM_NAME" --zone="$GCP_ZONE" --project="$GCP_PROJECT_ID" \
    --metadata=block-project-ssh-keys=true,enable-oslogin=FALSE \
    --metadata-from-file=ssh-keys="$SSH_META_TMP" >/dev/null
  "$GCLOUD_BIN" compute instances add-tags "$VM_NAME" --zone="$GCP_ZONE" --project="$GCP_PROJECT_ID" \
    --tags=proxy-vps >/dev/null
fi

EXT_IP="$("$GCLOUD_BIN" compute instances describe "$VM_NAME" --zone="$GCP_ZONE" --project="$GCP_PROJECT_ID" --format='value(networkInterfaces[0].accessConfigs[0].natIP)')"
[ -n "$EXT_IP" ] || { echo "ERROR: failed to read VM external IP" >&2; exit 1; }

IP_STATUS="EPHEMERAL"
if [ "$STATIC_IP_MODE" = "static" ]; then
  STATIC_NAME="${VM_NAME}-static-ip"
  if ! "$GCLOUD_BIN" compute addresses describe "$STATIC_NAME" --region="$GCP_REGION" --project="$GCP_PROJECT_ID" >/dev/null 2>&1; then
    "$GCLOUD_BIN" compute addresses create "$STATIC_NAME" \
      --addresses="$EXT_IP" \
      --region="$GCP_REGION" \
      --network-tier=STANDARD \
      --project="$GCP_PROJECT_ID"
  fi
  STATIC_ADDR="$("$GCLOUD_BIN" compute addresses describe "$STATIC_NAME" --region="$GCP_REGION" --project="$GCP_PROJECT_ID" --format='value(address)')"
  if [ "$STATIC_ADDR" != "$EXT_IP" ]; then
    echo "ERROR: existing static IP '${STATIC_NAME}' (${STATIC_ADDR}) does not match VM '${VM_NAME}' IP (${EXT_IP}). Please resolve manually before continuing." >&2
    exit 1
  fi
  EXT_IP="$STATIC_ADDR"
  IP_STATUS="STANDARD_STATIC_LOCKED"
elif "$GCLOUD_BIN" compute addresses describe "${VM_NAME}-static-ip" --region="$GCP_REGION" --project="$GCP_PROJECT_ID" >/dev/null 2>&1; then
  echo "ERROR: STATIC_IP_MODE=ephemeral, but managed static IP '${VM_NAME}-static-ip' still exists in ${GCP_REGION}." >&2
  echo "Release it manually (gcloud compute addresses delete ${VM_NAME}-static-ip --region=${GCP_REGION} --project=${GCP_PROJECT_ID}) before switching modes." >&2
  exit 1
fi

echo "=== [5/8] Write IAP SSH Config & Wait for Tunnel Readiness ==="
SSH_CFG_FILE="${LOCAL_DIR}/ssh_config"
assert_safe_path "SSH_CFG_FILE" "$SSH_CFG_FILE"
ssh_config_quote() {
  local value="${1//\\/\\\\}"
  value="${value//\"/\\\"}"
  value="${value//\$/\\\$}"
  value="${value//\`/\\\`}"
  printf '"%s"' "$value"
}
ssh_file_quote() {
  local value="${1//\\/\\\\}"
  value="${value//\"/\\\"}"
  printf '"%s"' "$value"
}
KNOWN_HOSTS_FILE="${LOCAL_DIR}/known_hosts"
HOST_KEY_ALIAS="${GCP_PROJECT_ID}.${VM_NAME}.${GCP_ZONE}"
if [ "$CREATED_NEW_VM" -eq 1 ]; then
  rm -f "$KNOWN_HOSTS_FILE"
fi
cat <<EOF > "$SSH_CFG_FILE"
Host gcp-free-vps
  User ${SSH_USER}
  IdentityFile $(ssh_file_quote "$SSH_KEY_FILE")
  IdentitiesOnly yes
  HostKeyAlias ${HOST_KEY_ALIAS}
  UserKnownHostsFile $(ssh_file_quote "$KNOWN_HOSTS_FILE")
  StrictHostKeyChecking accept-new
  ProxyCommand $(ssh_config_quote "$GCLOUD_BIN") compute start-iap-tunnel ${VM_NAME} 22 --listen-on-stdin --project=${GCP_PROJECT_ID} --zone=${GCP_ZONE} --verbosity=warning
EOF
chmod 600 "$SSH_CFG_FILE"
SSH_OPTS=(-F "$SSH_CFG_FILE" -o BatchMode=yes -o ConnectTimeout=15)
SCP_OPTS=(-F "$SSH_CFG_FILE" -o BatchMode=yes -o ConnectTimeout=15)

SSH_READY=0
SSH_LAST_ERR=""
for attempt in $(seq 1 10); do
  if SSH_PROBE_OUT="$(ssh "${SSH_OPTS[@]}" gcp-free-vps "true" 2>&1)"; then
    SSH_READY=1
    break
  fi
  SSH_LAST_ERR="$SSH_PROBE_OUT"
  echo "Waiting for IAP SSH tunnel (${attempt}/10)..."
  sleep 6
done
if [ "$SSH_READY" -ne 1 ]; then
  echo "ERROR: IAP SSH did not become ready in time." >&2
  [ -z "$SSH_LAST_ERR" ] || printf '%s\n' "$SSH_LAST_ERR" >&2
  exit 1
fi

echo "=== [6/8] Harden OS & Install Two-Stage Egress Guard (${WARN_GIB}G Warn / ${LIMIT_GIB}G Cutoff) ==="
REMOTE_DIR="$(ssh "${SSH_OPTS[@]}" gcp-free-vps "mktemp -d /tmp/gcp-vps-XXXX")"
[[ "$REMOTE_DIR" =~ ^/tmp/gcp-vps-[A-Za-z0-9]{4}$ ]] || {
  echo "ERROR: remote mktemp returned an unsafe directory path." >&2
  exit 1
}
scp "${SCP_OPTS[@]}" \
  "${REPO_DIR}/vps/setup_vps.sh" \
  "${REPO_DIR}/vps/gcp-egress-guard.sh" \
  "${REPO_DIR}/vps/install_3xui.sh" \
  "gcp-free-vps:${REMOTE_DIR}/"
scp "${SCP_OPTS[@]}" -r "${REPO_DIR}/vps/systemd" "gcp-free-vps:${REMOTE_DIR}/systemd"

ssh "${SSH_OPTS[@]}" gcp-free-vps "sudo env SSH_USER='${SSH_USER}' WARN_BYTES='${WARN_BYTES}' LIMIT_BYTES='${LIMIT_BYTES}' CALIBRATION_MODE='${GUARD_CALIBRATION_MODE}' CALIBRATION_MAX_EXEMPT_RATIO='${GUARD_CALIBRATION_MAX_EXEMPT_RATIO}' REMOTE_DIR='${REMOTE_DIR}' bash -s" <<'REMOTE_GUARD'
set -euo pipefail
trap 'rm -rf "$REMOTE_DIR"' EXIT

bash "$REMOTE_DIR/setup_vps.sh"

install -o root -g root -m 700 "$REMOTE_DIR/gcp-egress-guard.sh" /usr/local/sbin/gcp-egress-guard.sh
# Generate guard config from deploy parameters: this remains the single source of truth.
cat <<CONF > /etc/gcp-egress-guard.conf
WARN_BYTES=${WARN_BYTES}
LIMIT_BYTES=${LIMIT_BYTES}
STATE_FILE="/var/lib/gcp-egress-guard/state"
SENTINEL_FILE="/var/lib/gcp-egress-guard/initialized"
DAILY_CHECKPOINTS_FILE="/var/lib/gcp-egress-guard/daily_checkpoints"
CALIBRATION_FILE="/var/lib/gcp-egress-guard/calibration"
LOCK_FILE="/run/gcp-egress-guard.lock"
UNLOCK_FLAG="/etc/gcp-egress-guard.unlock"
BILLING_TZ="PST8PDT,M3.2.0,M11.1.0"
CALIBRATION_MODE="${CALIBRATION_MODE}"
CALIBRATION_MAX_EXEMPT_RATIO="${CALIBRATION_MAX_EXEMPT_RATIO}"
CONF
chown root:root /etc/gcp-egress-guard.conf
chmod 644 /etc/gcp-egress-guard.conf

install -o root -g root -m 644 "$REMOTE_DIR/systemd/gcp-egress-guard-boot.service" /etc/systemd/system/gcp-egress-guard-boot.service
install -o root -g root -m 644 "$REMOTE_DIR/systemd/gcp-egress-guard.service" /etc/systemd/system/gcp-egress-guard.service
install -o root -g root -m 644 "$REMOTE_DIR/systemd/gcp-egress-guard.timer" /etc/systemd/system/gcp-egress-guard.timer
mkdir -p /etc/systemd/system/x-ui.service.d
install -o root -g root -m 644 "$REMOTE_DIR/systemd/x-ui-guard.conf" /etc/systemd/system/x-ui.service.d/guard.conf

systemctl daemon-reload
systemctl enable gcp-egress-guard-boot.service
systemctl enable --now gcp-egress-guard.timer
/usr/local/sbin/gcp-egress-guard.sh
DRY_RUN_OUT="$(DRY_RUN=1 WARN_BYTES=1 LIMIT_BYTES=2 /usr/local/sbin/gcp-egress-guard.sh)"
printf '%s\n' "$DRY_RUN_OUT"
case "$DRY_RUN_OUT" in
  *"[DRY_RUN]"*"used_bytes="*"limit_bytes=2"*) ;;
  *)
    echo "ERROR: egress guard DRY_RUN smoke output did not contain the expected fields." >&2
    exit 1
    ;;
esac
REMOTE_GUARD

echo "=== [7/8] Install 3X-UI & Configure VLESS + REALITY Inbound ==="
REMOTE_INSTALL_DIR="$(ssh "${SSH_OPTS[@]}" gcp-free-vps "mktemp -d /tmp/gcp-vps-XXXX")"
[[ "$REMOTE_INSTALL_DIR" =~ ^/tmp/gcp-vps-[A-Za-z0-9]{4}$ ]] || {
  echo "ERROR: remote mktemp returned an unsafe install directory path." >&2
  exit 1
}
scp "${SCP_OPTS[@]}" "${REPO_DIR}/vps/install_3xui.sh" "gcp-free-vps:${REMOTE_INSTALL_DIR}/install_3xui.sh"
INSTALL_OUT="$(ssh "${SSH_OPTS[@]}" gcp-free-vps "sudo env PANEL_PORT='${PANEL_PORT}' REALITY_SNI='${REALITY_SNI}' NODE_REMARK='${NODE_REMARK}' LIMIT_BYTES='${LIMIT_BYTES}' REMOTE_DIR='${REMOTE_INSTALL_DIR}' XUI_FORCE_RESET='${FORCE_RESET_XUI}' bash -s" <<'REMOTE_INSTALL'
set -euo pipefail
trap 'rm -rf "$REMOTE_DIR"' EXIT
if [ "${XUI_FORCE_RESET:-0}" = "1" ]; then
  bash "$REMOTE_DIR/install_3xui.sh" --force-reset
else
  bash "$REMOTE_DIR/install_3xui.sh"
fi
REMOTE_INSTALL
)"
RESULT_JSON="$(printf '%s\n' "$INSTALL_OUT" | sed -n '/===RESULT_JSON_BEGIN===/,/===RESULT_JSON_END===/p' | sed '1d;$d')"
[ -n "$RESULT_JSON" ] || { echo "ERROR: failed to parse 3X-UI install result" >&2; exit 1; }

PANEL_USER="$(printf '%s' "$RESULT_JSON" | jq -re '.panel_user | strings | select(length > 0)')" || { echo "ERROR: missing panel_user in 3X-UI result." >&2; exit 1; }
PANEL_PASS="$(printf '%s' "$RESULT_JSON" | jq -re '.panel_pass | strings | select(length > 0)')" || { echo "ERROR: missing panel_pass in 3X-UI result." >&2; exit 1; }
PANEL_PATH="$(printf '%s' "$RESULT_JSON" | jq -re '.panel_path | strings | select(length > 0)')" || { echo "ERROR: missing panel_path in 3X-UI result." >&2; exit 1; }
API_TOKEN="$(printf '%s' "$RESULT_JSON" | jq -re '.api_token | strings | select(length > 0)')" || { echo "ERROR: missing api_token in 3X-UI result." >&2; exit 1; }
UUID="$(printf '%s' "$RESULT_JSON" | jq -re '.uuid | strings | select(length > 0)')" || { echo "ERROR: missing uuid in 3X-UI result." >&2; exit 1; }
PUB_KEY="$(printf '%s' "$RESULT_JSON" | jq -re '.public_key | strings | select(length > 0)')" || { echo "ERROR: missing public_key in 3X-UI result." >&2; exit 1; }
SHORT_ID="$(printf '%s' "$RESULT_JSON" | jq -re '.short_id | strings | select(length > 0)')" || { echo "ERROR: missing short_id in 3X-UI result." >&2; exit 1; }
ENCODED_REMARK="$(jq -rn --arg r "$NODE_REMARK" '$r|@uri')"

SHADOWROCKET_URI="vless://${UUID}@${EXT_IP}:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${REALITY_SNI}&fp=chrome&pbk=${PUB_KEY}&sid=${SHORT_ID}&type=tcp#${ENCODED_REMARK}"

echo "=== [8/8] Save Local Credentials & Generate Client QR ==="
CRED_FILE="${LOCAL_DIR}/credentials.txt"
assert_safe_path "CRED_FILE" "$CRED_FILE"
CRED_TMP="$(mktemp "${CRED_FILE}.tmp.XXXXXX")"
cat <<EOF > "$CRED_TMP"
# Local VPS Credentials (NEVER SHARE OR COMMIT TO GIT)
GCP_PROJECT_ID=${GCP_PROJECT_ID}
GCP_BILLING_ACCOUNT_ID=${GCP_BILLING_ACCOUNT_ID}
GCP_REGION=${GCP_REGION}
GCP_ZONE=${GCP_ZONE}
VM_NAME=${VM_NAME}
SSH_USER=${SSH_USER}
CURRENT_IP=${EXT_IP}
IP_STATUS=${IP_STATUS}
SSH_KEY_LOCAL=${SSH_KEY_FILE}
SSH_CONFIG_LOCAL=${SSH_CFG_FILE}

PANEL_LOCAL_TUNNEL_URL=http://127.0.0.1:${PANEL_PORT}/${PANEL_PATH}/
PANEL_PORT=${PANEL_PORT}
PANEL_PATH=${PANEL_PATH}
PANEL_USER=${PANEL_USER}
PANEL_PASS=${PANEL_PASS}
API_TOKEN=${API_TOKEN}

UUID=${UUID}
REALITY_PUBLIC_KEY=${PUB_KEY}
REALITY_SHORT_ID=${SHORT_ID}
REALITY_SNI=${REALITY_SNI}
REALITY_FLOW=xtls-rprx-vision
REALITY_FP=chrome
SHADOWROCKET_URI=${SHADOWROCKET_URI}
EOF
chmod 600 "$CRED_TMP"
mv -f "$CRED_TMP" "$CRED_FILE"

# Local credentials are safely written; the remote root-only recovery copy is no longer needed.
if ! ssh "${SSH_OPTS[@]}" gcp-free-vps "sudo rm -f /root/.gcp-free-vps-kit-3xui-recovery" >/dev/null 2>&1; then
  echo "WARNING: failed to remove plaintext recovery file /root/.gcp-free-vps-kit-3xui-recovery; remove it manually with 'sudo rm -f /root/.gcp-free-vps-kit-3xui-recovery'." >&2
fi

"${REPO_DIR}/scripts/generate_qr.sh" --config "$CONFIG_FILE" --cred "$CRED_FILE" --out "${LOCAL_DIR}/shadowrocket-vless-qr.png"

echo ""
echo "===================================================================="
echo "Deployment complete!"
echo "  Credentials saved (chmod 600): ${CRED_FILE}"
if [ -f "${LOCAL_DIR}/shadowrocket-vless-qr.png" ]; then
  echo "  QR image saved    (chmod 600): ${LOCAL_DIR}/shadowrocket-vless-qr.png"
fi
echo ""
echo "Next steps:"
NEXT_ARGS=""
if [ "$CONFIG_EXPLICIT" -eq 1 ]; then
  printf -v NEXT_ARGS '%s --config %q' "$NEXT_ARGS" "$CONFIG_FILE"
fi
if [ "$LOCAL_DIR_EXPLICIT" -eq 1 ]; then
  printf -v NEXT_ARGS '%s --local-dir %q' "$NEXT_ARGS" "$LOCAL_DIR"
fi
echo "  1. Import into Shadowrocket (Home tab -> scan QR or copy VLESS URI)"
echo "  2. Check live redlines/traffic:  ./scripts/check_status.sh${NEXT_ARGS}"
echo "  3. Open 3X-UI panel safely:      ./scripts/open_panel.sh${NEXT_ARGS}"
if [ "$(uname -s)" = "Darwin" ]; then
  echo "  4. Install macOS monitor widget: bash mac-widget/build.sh"
fi
echo "===================================================================="

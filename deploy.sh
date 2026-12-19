#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOCAL_DIR="${REPO_DIR}/local"
CONFIG_FILE="${REPO_DIR}/config.env"
ALLOW_PAID_REGION=0
NON_INTERACTIVE=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --config)
      CONFIG_FILE="${2:?missing path for --config}"
      shift 2
      ;;
    --allow-paid-region)
      ALLOW_PAID_REGION=1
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
  --allow-paid-region     Allow GCP regions outside Always Free US regions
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
export PATH="$(dirname "$GCLOUD_BIN"):$PATH"

for cmd in ssh-keygen jq curl ssh scp python3 openssl; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: required command '$cmd' not found in PATH." >&2
    exit 1
  fi
done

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
CREDIT_NOTE="${CREDIT_NOTE:-Always Free + 可选月度赠金}"

load_env_file() {
  local file="$1"
  [ -f "$file" ] || return 0
  while IFS='=' read -r k v || [ -n "${k:-}" ]; do
    k="$(printf '%s' "$k" | tr -d '[:space:]')"
    [ -z "$k" ] && continue
    case "$k" in \#*) continue ;; esac
    v="${v#\"}"
    v="${v%\"}"
    v="${v#\'}"
    v="${v%\'}"
    case "$k" in
      GCP_PROJECT_ID|GCP_BILLING_ACCOUNT_ID|GCP_REGION|GCP_ZONE|VM_NAME|SSH_USER|STATIC_IP_MODE|REALITY_SNI|NODE_REMARK|PANEL_PORT|WARN_GIB|LIMIT_GIB|BUDGET_AMOUNT|BUDGET_CURRENCY|CREDIT_NOTE)
        printf -v "$k" '%s' "$v"
        ;;
    esac
  done < "$file"
}

load_env_file "$CONFIG_FILE"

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
[[ "$GCP_PROJECT_ID" =~ ^[a-z][-a-z0-9]{4,29}[a-z0-9]$ ]] || {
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
[[ "$GCP_BILLING_ACCOUNT_ID" =~ ^[A-Z0-9]{6}-[A-Z0-9]{6}-[A-Z0-9]{6}$ ]] || {
  echo "ERROR: invalid GCP_BILLING_ACCOUNT_ID '$GCP_BILLING_ACCOUNT_ID' (expected format XXXXXX-XXXXXX-XXXXXX)." >&2
  exit 1
}
[[ "$REALITY_SNI" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+$ ]] || {
  echo "ERROR: invalid REALITY_SNI '$REALITY_SNI' (must be a valid hostname)." >&2
  exit 1
}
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
[[ "$PANEL_PORT" =~ ^[1-9][0-9]*$ ]] && [ "$PANEL_PORT" -ge 1024 ] && [ "$PANEL_PORT" -le 65535 ] || {
  echo "ERROR: invalid PANEL_PORT '$PANEL_PORT'." >&2
  exit 1
}
case "$STATIC_IP_MODE" in
  ephemeral|static) ;;
  *) echo "ERROR: STATIC_IP_MODE must be 'ephemeral' or 'static'." >&2; exit 1 ;;
esac

WARN_BYTES=$((WARN_GIB * 1073741824))
LIMIT_BYTES=$((LIMIT_GIB * 1073741824))

# Save clean config.env atomically with chmod 600
umask 077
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
CREDIT_NOTE="${CREDIT_NOTE}"
EOF
chmod 600 "$CFG_TMP"
mv -f "$CFG_TMP" "$CONFIG_FILE"

mkdir -p "$LOCAL_DIR"
chmod 700 "$LOCAL_DIR"

echo ""
echo "=== [1/8] Create Project, Link Billing & Lock STANDARD Network Tier ==="
if ! "$GCLOUD_BIN" projects describe "$GCP_PROJECT_ID" >/dev/null 2>&1; then
  "$GCLOUD_BIN" projects create "$GCP_PROJECT_ID" --name="$GCP_PROJECT_ID"
fi
"$GCLOUD_BIN" billing projects link "$GCP_PROJECT_ID" --billing-account="$GCP_BILLING_ACCOUNT_ID"
"$GCLOUD_BIN" services enable compute.googleapis.com iap.googleapis.com billingbudgets.googleapis.com --project="$GCP_PROJECT_ID"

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
for fw in default-allow-ssh default-allow-rdp; do
  if "$GCLOUD_BIN" compute firewall-rules describe "$fw" --project="$GCP_PROJECT_ID" >/dev/null 2>&1; then
    "$GCLOUD_BIN" compute firewall-rules delete "$fw" --project="$GCP_PROJECT_ID" --quiet
  fi
done

if ! "$GCLOUD_BIN" compute firewall-rules describe allow-proxy-443 --project="$GCP_PROJECT_ID" >/dev/null 2>&1; then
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

if ! "$GCLOUD_BIN" compute firewall-rules describe allow-ssh-from-iap --project="$GCP_PROJECT_ID" >/dev/null 2>&1; then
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
if [ ! -f "$SSH_KEY_FILE" ]; then
  ssh-keygen -t ed25519 -N "" -C "${SSH_USER}@gcp-free-vps" -f "$SSH_KEY_FILE" >/dev/null
  chmod 600 "$SSH_KEY_FILE"
  chmod 644 "${SSH_KEY_FILE}.pub"
fi

SSH_META_TMP="$(mktemp)"
trap 'rm -f "$SSH_META_TMP"' EXIT
printf '%s:%s\n' "$SSH_USER" "$(cat "${SSH_KEY_FILE}.pub")" > "$SSH_META_TMP"

if ! "$GCLOUD_BIN" compute instances describe "$VM_NAME" --zone="$GCP_ZONE" --project="$GCP_PROJECT_ID" >/dev/null 2>&1; then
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
fi

echo "=== [5/8] Write IAP SSH Config & Wait for Tunnel Readiness ==="
SSH_CFG_FILE="${LOCAL_DIR}/ssh_config"
cat <<EOF > "$SSH_CFG_FILE"
Host gcp-free-vps
  User ${SSH_USER}
  IdentityFile "${SSH_KEY_FILE}"
  StrictHostKeyChecking accept-new
  ProxyCommand "${GCLOUD_BIN}" compute start-iap-tunnel ${VM_NAME} 22 --listen-on-stdin --project=${GCP_PROJECT_ID} --zone=${GCP_ZONE} --verbosity=warning
EOF
chmod 600 "$SSH_CFG_FILE"

SSH_READY=0
for attempt in $(seq 1 10); do
  if ssh -F "$SSH_CFG_FILE" -o ConnectTimeout=15 -o BatchMode=yes gcp-free-vps "true" >/dev/null 2>&1; then
    SSH_READY=1
    break
  fi
  echo "Waiting for IAP SSH tunnel (${attempt}/10)..."
  sleep 6
done
[ "$SSH_READY" -eq 1 ] || { echo "ERROR: IAP SSH did not become ready in time." >&2; exit 1; }

echo "=== [6/8] Harden OS & Install Two-Stage Egress Guard (${WARN_GIB}G Warn / ${LIMIT_GIB}G Cutoff) ==="
ssh -F "$SSH_CFG_FILE" gcp-free-vps "rm -rf /tmp/gcp-kit-setup && mkdir -p /tmp/gcp-kit-setup"
scp -F "$SSH_CFG_FILE" -r "${REPO_DIR}/vps/"* gcp-free-vps:/tmp/gcp-kit-setup/

ssh -F "$SSH_CFG_FILE" gcp-free-vps "sudo env SSH_USER='${SSH_USER}' WARN_BYTES='${WARN_BYTES}' LIMIT_BYTES='${LIMIT_BYTES}' bash -s" <<'REMOTE_GUARD'
set -euo pipefail
trap 'rm -rf /tmp/gcp-kit-setup' EXIT

bash /tmp/gcp-kit-setup/setup_vps.sh

install -o root -g root -m 700 /tmp/gcp-kit-setup/gcp-egress-guard.sh /usr/local/sbin/gcp-egress-guard.sh
cat <<CONF > /etc/gcp-egress-guard.conf
WARN_BYTES=${WARN_BYTES}
LIMIT_BYTES=${LIMIT_BYTES}
STATE_FILE="/var/lib/gcp-egress-guard/state"
SENTINEL_FILE="/var/lib/gcp-egress-guard/initialized"
LOCK_FILE="/run/gcp-egress-guard.lock"
UNLOCK_FLAG="/etc/gcp-egress-guard.unlock"
CONF
chown root:root /etc/gcp-egress-guard.conf
chmod 644 /etc/gcp-egress-guard.conf

install -o root -g root -m 644 /tmp/gcp-kit-setup/systemd/gcp-egress-guard-boot.service /etc/systemd/system/gcp-egress-guard-boot.service
install -o root -g root -m 644 /tmp/gcp-kit-setup/systemd/gcp-egress-guard.service /etc/systemd/system/gcp-egress-guard.service
install -o root -g root -m 644 /tmp/gcp-kit-setup/systemd/gcp-egress-guard.timer /etc/systemd/system/gcp-egress-guard.timer
mkdir -p /etc/systemd/system/x-ui.service.d
install -o root -g root -m 644 /tmp/gcp-kit-setup/systemd/x-ui-guard.conf /etc/systemd/system/x-ui.service.d/guard.conf

systemctl daemon-reload
systemctl enable gcp-egress-guard-boot.service
systemctl enable --now gcp-egress-guard.timer
/usr/local/sbin/gcp-egress-guard.sh
DRY_RUN=1 WARN_BYTES=1 LIMIT_BYTES=1 /usr/local/sbin/gcp-egress-guard.sh
REMOTE_GUARD

echo "=== [7/8] Install 3X-UI & Configure VLESS + REALITY Inbound ==="
scp -F "$SSH_CFG_FILE" "${REPO_DIR}/vps/install_3xui.sh" gcp-free-vps:/tmp/install_3xui.sh
INSTALL_OUT="$(ssh -F "$SSH_CFG_FILE" gcp-free-vps "sudo env PANEL_PORT='${PANEL_PORT}' REALITY_SNI='${REALITY_SNI}' NODE_REMARK='${NODE_REMARK}' LIMIT_BYTES='${LIMIT_BYTES}' bash /tmp/install_3xui.sh; rc=\$?; rm -f /tmp/install_3xui.sh; exit \$rc")"
RESULT_JSON="$(printf '%s\n' "$INSTALL_OUT" | sed -n '/===RESULT_JSON_BEGIN===/,/===RESULT_JSON_END===/p' | sed '1d;$d')"
[ -n "$RESULT_JSON" ] || { echo "ERROR: failed to parse 3X-UI install result" >&2; exit 1; }

PANEL_USER="$(printf '%s' "$RESULT_JSON" | jq -r '.panel_user')"
PANEL_PASS="$(printf '%s' "$RESULT_JSON" | jq -r '.panel_pass')"
PANEL_PATH="$(printf '%s' "$RESULT_JSON" | jq -r '.panel_path')"
API_TOKEN="$(printf '%s' "$RESULT_JSON" | jq -r '.api_token')"
UUID="$(printf '%s' "$RESULT_JSON" | jq -r '.uuid')"
PUB_KEY="$(printf '%s' "$RESULT_JSON" | jq -r '.public_key')"
SHORT_ID="$(printf '%s' "$RESULT_JSON" | jq -r '.short_id')"
ENCODED_REMARK="$(jq -rn --arg r "$NODE_REMARK" '$r|@uri')"

SHADOWROCKET_URI="vless://${UUID}@${EXT_IP}:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${REALITY_SNI}&fp=chrome&pbk=${PUB_KEY}&sid=${SHORT_ID}&type=tcp#${ENCODED_REMARK}"

echo "=== [8/8] Save Local Credentials & Generate Client QR ==="
CRED_FILE="${LOCAL_DIR}/credentials.txt"
cat <<EOF > "$CRED_FILE"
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
chmod 600 "$CRED_FILE"

"${REPO_DIR}/scripts/generate_qr.sh" --cred "$CRED_FILE" --out "${LOCAL_DIR}/shadowrocket-vless-qr.png"

echo ""
echo "===================================================================="
echo "Deployment complete!"
echo "  Credentials saved (chmod 600): ${CRED_FILE}"
if [ -f "${LOCAL_DIR}/shadowrocket-vless-qr.png" ]; then
  echo "  QR image saved    (chmod 600): ${LOCAL_DIR}/shadowrocket-vless-qr.png"
fi
echo ""
echo "Next steps:"
echo "  1. Import into Shadowrocket (Home tab -> scan QR or copy VLESS URI)"
echo "  2. Check live redlines/traffic:  ./scripts/check_status.sh"
echo "  3. Open 3X-UI panel safely:      ./scripts/open_panel.sh"
if [ "$(uname -s)" = "Darwin" ]; then
  echo "  4. Install macOS monitor widget: bash mac-widget/build.sh"
fi
echo "===================================================================="

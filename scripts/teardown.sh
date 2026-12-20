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
FORCE_YES=0
DELETE_FIREWALL=0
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
    --yes) FORCE_YES=1; shift ;;
    --delete-firewall) DELETE_FIREWALL=1; shift ;;
    --) STOP_OPTIONS=1; shift ;;
    -h|--help)
      echo "Usage: ./scripts/teardown.sh [--config <path>] [--local-dir <dir>] [--yes] [--delete-firewall]"
      echo "  --delete-firewall  Also delete project-level allow-proxy-443/allow-ssh-from-iap rules (off by default)"
      exit 0
      ;;
    *) echo "ERROR: unknown argument '$1'" >&2; exit 1 ;;
  esac
done

LOCAL_DIR="$(resolve_local_dir "$REPO_DIR" "$CONFIG_FILE" "$CONFIG_EXPLICIT" "$LOCAL_DIR" "$LOCAL_DIR_EXPLICIT")"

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

GCLOUD_BIN="$(find_gcloud)" || { echo "ERROR: gcloud not found." >&2; exit 1; }
[ -f "$CONFIG_FILE" ] || { echo "ERROR: $CONFIG_FILE not found." >&2; exit 1; }

GCP_PROJECT_ID=""
GCP_ZONE=""
GCP_REGION=""
VM_NAME=""
load_config_keys "$CONFIG_FILE" GCP_PROJECT_ID GCP_ZONE GCP_REGION VM_NAME
apply_gcloud_proxy "$CONFIG_FILE"
[ -n "$GCP_REGION" ] || GCP_REGION="${GCP_ZONE%-*}"

[ -n "$GCP_PROJECT_ID" ] && [ -n "$GCP_ZONE" ] && [ -n "$GCP_REGION" ] && [ -n "$VM_NAME" ] || {
  echo "ERROR: missing GCP_PROJECT_ID/GCP_ZONE/VM_NAME in $CONFIG_FILE" >&2
  exit 1
}
[[ "$GCP_PROJECT_ID" =~ ^[a-z][-a-z0-9]{4,28}[a-z0-9]$ ]] || { echo "ERROR: invalid GCP_PROJECT_ID" >&2; exit 1; }
[[ "$GCP_ZONE" =~ ^[a-z]+-[a-z]+[0-9]+-[a-z]$ ]] || { echo "ERROR: invalid GCP_ZONE" >&2; exit 1; }
[[ "$GCP_REGION" =~ ^[a-z]+-[a-z]+[0-9]+$ ]] || { echo "ERROR: invalid GCP_REGION" >&2; exit 1; }
[[ "$GCP_ZONE" == "${GCP_REGION}-"* ]] || { echo "ERROR: GCP_ZONE does not match GCP_REGION" >&2; exit 1; }
[[ "$VM_NAME" =~ ^[a-z]([-a-z0-9]{0,61}[a-z0-9])?$ ]] || { echo "ERROR: invalid VM_NAME" >&2; exit 1; }

is_not_found_error() {
  local error="$1"
  local resource="${2:-}"
  printf '%s' "$error" | grep -qiE 'NOT_FOUND|not[[:space:]]+found|notFound|could not be found|does not exist' || return 1
  if [ -n "$resource" ]; then
    printf '%s' "$error" | grep -Eqi "${resource}([^A-Za-z0-9-]|$)" || return 1
  fi
  return 0
}

echo "This will PERMANENTLY DELETE VM '${VM_NAME}' (${GCP_ZONE}) and release static IPs in '${GCP_REGION}' attached to this VM in project '${GCP_PROJECT_ID}'."
if [ "$DELETE_FIREWALL" -eq 1 ]; then
  echo "Project-level firewall rules allow-proxy-443 and allow-ssh-from-iap will ALSO be deleted."
else
  echo "Project-level firewall rules will be kept (use --delete-firewall to opt in explicitly)."
fi
if [ "$FORCE_YES" -ne 1 ]; then
  read -r -p "Type the project ID (${GCP_PROJECT_ID}) to confirm: " confirm
  [ "$confirm" = "$GCP_PROJECT_ID" ] || { echo "Aborted."; exit 1; }
  if [ "$DELETE_FIREWALL" -eq 1 ]; then
    read -r -p "Type DELETE-FIREWALL to confirm project-level rule deletion: " fw_confirm
    [ "$fw_confirm" = "DELETE-FIREWALL" ] || { echo "Aborted."; exit 1; }
  fi
fi

ADDR_OUT=""
ADDR_TMP="$(mktemp)"
trap 'rm -f "$ADDR_TMP"' EXIT
chmod 600 "$ADDR_TMP"
if ! ADDR_OUT="$("$GCLOUD_BIN" compute addresses list --project="$GCP_PROJECT_ID" --format=json 2>"$ADDR_TMP")"; then
  echo "ERROR: failed to list addresses; refusing to guess what to delete." >&2
  cat "$ADDR_TMP" >&2
  exit 1
fi
printf '%s' "$ADDR_OUT" > "$ADDR_TMP"
TARGET_ADDRS="$(python3 - "$ADDR_TMP" "$VM_NAME" "$GCP_ZONE" "$GCP_REGION" <<'PY'
import json
import sys

vm_name, zone, region = sys.argv[2:5]
try:
    with open(sys.argv[1], "r", encoding="utf-8") as f:
        addrs = json.load(f)
except Exception as exc:
    print(f"ERROR: invalid addresses JSON: {exc}", file=sys.stderr)
    raise SystemExit(1)
if not isinstance(addrs, list):
    print("ERROR: unexpected addresses JSON shape", file=sys.stderr)
    raise SystemExit(1)

target_suffix = f"/zones/{zone}/instances/{vm_name}"
for a in addrs:
    name = a.get("name", "") if isinstance(a, dict) else ""
    if not name or a.get("addressType") != "EXTERNAL":
        continue
    reg = (a.get("region") or "global").rsplit("/", 1)[-1]
    if reg != region:
        continue
    users = [u for u in (a.get("users") or []) if isinstance(u, str)]
    attached_here = any(u == target_suffix or u.endswith(target_suffix) for u in users)
    attached_other_vm = any("/instances/" in u and not (u == target_suffix or u.endswith(target_suffix)) for u in users)
    owned_name = name == f"{vm_name}-static-ip"
    if attached_here or (owned_name and not attached_other_vm and not users):
        print(f"{name}\t{reg}")
PY
)"

if "$GCLOUD_BIN" compute instances describe "$VM_NAME" --zone="$GCP_ZONE" --project="$GCP_PROJECT_ID" >/dev/null 2>"$ADDR_TMP"; then
  echo "Deleting VM ${VM_NAME}..."
  "$GCLOUD_BIN" compute instances delete "$VM_NAME" --zone="$GCP_ZONE" --project="$GCP_PROJECT_ID" --quiet
elif is_not_found_error "$(<"$ADDR_TMP")" "instances/${VM_NAME}"; then
  echo "VM ${VM_NAME} was not found in ${GCP_ZONE}; continuing with associated resource cleanup."
else
  echo "ERROR: failed to inspect VM ${VM_NAME}; refusing to continue with ambiguous cloud state." >&2
  cat "$ADDR_TMP" >&2
  exit 1
fi

if [ -n "$TARGET_ADDRS" ]; then
  while IFS=$'\t' read -r addr_name addr_region; do
    [ -n "$addr_name" ] || continue
    echo "Deleting static IP ${addr_name} (${addr_region})..."
    "$GCLOUD_BIN" compute addresses delete "$addr_name" --region="$addr_region" --project="$GCP_PROJECT_ID" --quiet
  done <<< "$TARGET_ADDRS"
fi

if [ "$DELETE_FIREWALL" -eq 1 ]; then
  for fw in allow-proxy-443 allow-ssh-from-iap; do
    if "$GCLOUD_BIN" compute firewall-rules describe "$fw" --project="$GCP_PROJECT_ID" >/dev/null 2>"$ADDR_TMP"; then
      echo "Deleting project-level firewall rule ${fw}..."
      "$GCLOUD_BIN" compute firewall-rules delete "$fw" --project="$GCP_PROJECT_ID" --quiet
    elif is_not_found_error "$(<"$ADDR_TMP")" "firewall-rules/${fw}"; then
      echo "Firewall rule ${fw} not found; skipping."
    else
      echo "ERROR: failed to inspect firewall rule ${fw}." >&2
      cat "$ADDR_TMP" >&2
      exit 1
    fi
  done
fi

KNOWN_HOSTS_FILE="${LOCAL_DIR}/known_hosts"
HOST_KEY_ALIAS="${GCP_PROJECT_ID}.${VM_NAME}.${GCP_ZONE}"
if [ -f "$KNOWN_HOSTS_FILE" ] && command -v ssh-keygen >/dev/null 2>&1; then
  ssh-keygen -R "$HOST_KEY_ALIAS" -f "$KNOWN_HOSTS_FILE" >/dev/null 2>&1 || true
  rm -f "${KNOWN_HOSTS_FILE}.old"
fi

echo ""
echo "=== Remaining billable resources check in ${GCP_PROJECT_ID} ==="
"$GCLOUD_BIN" compute instances list --project="$GCP_PROJECT_ID"
"$GCLOUD_BIN" compute addresses list --project="$GCP_PROJECT_ID"
"$GCLOUD_BIN" compute disks list --project="$GCP_PROJECT_ID"
"$GCLOUD_BIN" compute snapshots list --project="$GCP_PROJECT_ID"
echo ""
echo "Manual residual checks (not deleted automatically):"
echo "  - IAM service accounts created for this VM"
echo "  - Billing budget alerts and attached notification channels"
echo "  - Local credentials, SSH private key, and QR files under: ${LOCAL_DIR}"
echo "Teardown finished for '${VM_NAME}' (confirm the project lists above contain no unexpected VM, disk, snapshot, or static IP)."

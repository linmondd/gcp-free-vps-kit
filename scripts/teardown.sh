#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
CONFIG_FILE="${REPO_DIR}/config.env"
FORCE_YES=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --yes) FORCE_YES=1; shift ;;
    -h|--help)
      echo "Usage: ./scripts/teardown.sh [--yes]"
      exit 0
      ;;
    *) echo "ERROR: unknown argument '$1'" >&2; exit 1 ;;
  esac
done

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
while IFS='=' read -r k v || [ -n "${k:-}" ]; do
  k="$(printf '%s' "$k" | tr -d '[:space:]')"
  v="${v#\"}"; v="${v%\"}"; v="${v#\'}"; v="${v%\'}"
  case "$k" in
    GCP_PROJECT_ID|GCP_ZONE|GCP_REGION|VM_NAME) printf -v "$k" '%s' "$v" ;;
  esac
done < "$CONFIG_FILE"

[ -n "$GCP_PROJECT_ID" ] && [ -n "$GCP_ZONE" ] && [ -n "$VM_NAME" ] || {
  echo "ERROR: missing GCP_PROJECT_ID/GCP_ZONE/VM_NAME in $CONFIG_FILE" >&2
  exit 1
}

echo "This will PERMANENTLY DELETE VM '${VM_NAME}' (${GCP_ZONE}) and release static IPs attached to '${VM_NAME}' in project '${GCP_PROJECT_ID}'."
if [ "$FORCE_YES" -ne 1 ]; then
  read -r -p "Type the project ID (${GCP_PROJECT_ID}) to confirm: " confirm
  [ "$confirm" = "$GCP_PROJECT_ID" ] || { echo "Aborted."; exit 1; }
fi

# Collect only static IPs attached to or exclusively named for this VM before deleting the VM
ADDR_JSON="$("$GCLOUD_BIN" compute addresses list --project="$GCP_PROJECT_ID" --format=json)"
TARGET_ADDRS="$(printf '%s' "$ADDR_JSON" | python3 - "$VM_NAME" <<'PY'
import json, sys
vm_name = sys.argv[1]
addrs = json.load(sys.stdin)
for a in addrs:
    name = a.get("name", "")
    reg = (a.get("region") or "global").rsplit("/", 1)[-1]
    users = a.get("users") or []
    attached_to_vm = any(u.endswith(f"/instances/{vm_name}") for u in users)
    owned_by_name = (name == f"{vm_name}-static-ip") and (attached_to_vm or len(users) == 0)
    if attached_to_vm or owned_by_name:
        print(f"{name}\t{reg}")
PY
)"

if "$GCLOUD_BIN" compute instances describe "$VM_NAME" --zone="$GCP_ZONE" --project="$GCP_PROJECT_ID" >/dev/null 2>&1; then
  echo "Deleting VM ${VM_NAME}..."
  "$GCLOUD_BIN" compute instances delete "$VM_NAME" --zone="$GCP_ZONE" --project="$GCP_PROJECT_ID" --quiet
fi

if [ -n "$TARGET_ADDRS" ]; then
  while IFS=$'\t' read -r addr_name addr_region; do
    [ -n "$addr_name" ] || continue
    echo "Deleting static IP ${addr_name} (${addr_region})..."
    if [ -n "$addr_region" ] && [ "$addr_region" != "global" ]; then
      "$GCLOUD_BIN" compute addresses delete "$addr_name" --region="$addr_region" --project="$GCP_PROJECT_ID" --quiet
    else
      "$GCLOUD_BIN" compute addresses delete "$addr_name" --global --project="$GCP_PROJECT_ID" --quiet
    fi
  done <<< "$TARGET_ADDRS"
fi

for fw in allow-proxy-443 allow-ssh-from-iap; do
  if "$GCLOUD_BIN" compute firewall-rules describe "$fw" --project="$GCP_PROJECT_ID" >/dev/null 2>&1; then
    "$GCLOUD_BIN" compute firewall-rules delete "$fw" --project="$GCP_PROJECT_ID" --quiet
  fi
done

echo ""
echo "=== Remaining billable resources check in ${GCP_PROJECT_ID} ==="
"$GCLOUD_BIN" compute instances list --project="$GCP_PROJECT_ID"
"$GCLOUD_BIN" compute addresses list --project="$GCP_PROJECT_ID"
"$GCLOUD_BIN" compute disks list --project="$GCP_PROJECT_ID"
"$GCLOUD_BIN" compute snapshots list --project="$GCP_PROJECT_ID"
echo "Teardown finished for '${VM_NAME}' (check tables above to confirm no unexpected disks or static IPs remain)."

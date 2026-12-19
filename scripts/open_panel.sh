#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
CRED_FILE="${REPO_DIR}/local/credentials.txt"
SSH_CFG="${REPO_DIR}/local/ssh_config"

[ -f "$CRED_FILE" ] || { echo "ERROR: $CRED_FILE not found (run ./deploy.sh first)" >&2; exit 1; }
[ -f "$SSH_CFG" ] || { echo "ERROR: $SSH_CFG not found (run ./deploy.sh first)" >&2; exit 1; }

PANEL_PORT="$(awk -F= '/^PANEL_PORT=/{print $2; exit}' "$CRED_FILE")"
PANEL_URL="$(awk -F= '/^PANEL_LOCAL_TUNNEL_URL=/{print $2; exit}' "$CRED_FILE")"
PANEL_USER="$(awk -F= '/^PANEL_USER=/{print $2; exit}' "$CRED_FILE")"

echo "Opening secure IAP SSH tunnel for 3X-UI panel..."
echo "  Browser URL : ${PANEL_URL}"
echo "  Username    : ${PANEL_USER}"
echo "  Password    : stored inside ${CRED_FILE} (PANEL_PASS)"
echo ""
echo "Keep this terminal open while using the panel; press Ctrl+C to close."
echo ""

exec ssh -F "$SSH_CFG" -o ExitOnForwardFailure=yes -o ConnectTimeout=20 -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -N -L "127.0.0.1:${PANEL_PORT}:127.0.0.1:${PANEL_PORT}" gcp-free-vps

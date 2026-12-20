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
    --) STOP_OPTIONS=1; shift ;;
    -h|--help)
      echo "Usage: ./scripts/open_panel.sh [--config <path>] [--local-dir <dir>]"
      exit 0
      ;;
    *) echo "ERROR: unknown argument '$1'" >&2; exit 1 ;;
  esac
done

LOCAL_DIR="$(resolve_local_dir "$REPO_DIR" "$CONFIG_FILE" "$CONFIG_EXPLICIT" "$LOCAL_DIR" "$LOCAL_DIR_EXPLICIT")"
CRED_FILE="${LOCAL_DIR}/credentials.txt"
SSH_CFG="${LOCAL_DIR}/ssh_config"

[ -f "$CONFIG_FILE" ] || { echo "ERROR: config file not found: $CONFIG_FILE" >&2; exit 1; }
apply_gcloud_proxy "$CONFIG_FILE"
[ -f "$CRED_FILE" ] || { echo "ERROR: $CRED_FILE not found (run ./deploy.sh first)" >&2; exit 1; }
[ -f "$SSH_CFG" ] || { echo "ERROR: $SSH_CFG not found (run ./deploy.sh first)" >&2; exit 1; }

PANEL_PORT=""
PANEL_LOCAL_TUNNEL_URL=""
PANEL_URL=""
PANEL_USER=""
load_config_keys "$CRED_FILE" PANEL_PORT PANEL_LOCAL_TUNNEL_URL PANEL_USER
PANEL_URL="$PANEL_LOCAL_TUNNEL_URL"
[[ "$PANEL_PORT" =~ ^[0-9]{1,5}$ ]] || { echo "ERROR: invalid PANEL_PORT in $CRED_FILE" >&2; exit 1; }
PANEL_PORT=$((10#$PANEL_PORT))
if [ "$PANEL_PORT" -lt 1 ] || [ "$PANEL_PORT" -gt 65535 ]; then
  echo "ERROR: PANEL_PORT must be between 1 and 65535" >&2
  exit 1
fi
[ -n "$PANEL_USER" ] || { echo "ERROR: PANEL_USER is missing in $CRED_FILE" >&2; exit 1; }
[ -n "$PANEL_URL" ] || { echo "ERROR: PANEL_LOCAL_TUNNEL_URL is missing in $CRED_FILE" >&2; exit 1; }

echo "Opening secure IAP SSH tunnel for 3X-UI panel..."
echo "  Browser URL : ${PANEL_URL}"
echo "  Username    : ${PANEL_USER}"
echo "  Password    : stored inside ${CRED_FILE} (PANEL_PASS)"
echo ""
echo "Keep this terminal open while using the panel; press Ctrl+C to close."
echo ""

exec ssh -F "$SSH_CFG" -o BatchMode=yes -o ExitOnForwardFailure=yes -o ConnectTimeout=15 -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -N -L "127.0.0.1:${PANEL_PORT}:127.0.0.1:${PANEL_PORT}" gcp-free-vps

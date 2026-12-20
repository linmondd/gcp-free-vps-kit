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
MONTH_ARG=""
ALL_PROJECTS=0
JSON_OUT=0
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
    --month)
      require_option_value "$@"
      MONTH_ARG="$2"
      shift 2
      ;;
    --all-projects)
      ALL_PROJECTS=1
      shift
      ;;
    --json)
      JSON_OUT=1
      shift
      ;;
    --) STOP_OPTIONS=1; shift ;;
    -h|--help)
      echo "Usage: ./scripts/check_billing.sh [--config <path>] [--local-dir <dir>] [--month YYYY-MM] [--all-projects] [--json]"
      exit 0
      ;;
    *) echo "ERROR: unknown argument '$1'" >&2; exit 1 ;;
  esac
done

LOCAL_DIR="$(resolve_local_dir "$REPO_DIR" "$CONFIG_FILE" "$CONFIG_EXPLICIT" "$LOCAL_DIR" "$LOCAL_DIR_EXPLICIT")"
[ -f "$CONFIG_FILE" ] || { echo "ERROR: config file not found: $CONFIG_FILE (run ./deploy.sh first)" >&2; exit 1; }
apply_gcloud_proxy "$CONFIG_FILE"

PY_ARGS=(--config "$CONFIG_FILE" --local-dir "$LOCAL_DIR")
[ -n "$MONTH_ARG" ] && PY_ARGS+=(--month "$MONTH_ARG")
[ "$ALL_PROJECTS" -eq 1 ] && PY_ARGS+=(--all-projects)
[ "$JSON_OUT" -eq 1 ] && PY_ARGS+=(--json)

exec python3 "${SCRIPT_DIR}/billing_bq.py" "${PY_ARGS[@]}"

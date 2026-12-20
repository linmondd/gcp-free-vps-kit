#!/usr/bin/env bash
# Data feeder for the Windows tray widget (win-widget/GcpVpsWidget.exe).
# Invoked via WSL:  wsl -d <distro> -e bash <repo>/win-widget/scripts/collect.sh <repo>
# Prints the collector JSON to stdout. collect_status.py reads PROXY_URL safely.
set -euo pipefail

REPO="${1:-/root/gcp-free-vps-kit}"
shift || true
cd "$REPO"

exec python3 mac-widget/scripts/collect_status.py --config config.env --local-dir local "$@"

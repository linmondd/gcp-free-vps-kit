#!/usr/bin/env bash
# Data feeder for the Windows tray widget (win-widget/GcpVpsWidget.exe).
# Invoked via WSL:  wsl -d <distro> -e bash <repo>/win-widget/scripts/collect.sh <repo>
# Prints the collector JSON to stdout. Keeps PROXY_URL handling in one place.
set -euo pipefail

REPO="${1:-/root/gcp-free-vps-kit}"
cd "$REPO"

P="$(sed -n 's/^PROXY_URL="\?\([^"]*\)"\?$/\1/p' config.env 2>/dev/null || true)"
if [ -n "$P" ]; then
  export HTTPS_PROXY="$P" HTTP_PROXY="$P" https_proxy="$P" http_proxy="$P"
fi

exec python3 mac-widget/scripts/collect_status.py --config config.env --local-dir local

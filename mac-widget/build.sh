#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
CHECK_ONLY=0

if [ "${1:-}" = "--check-only" ]; then
  CHECK_ONLY=1
fi

if [ ! -x /usr/bin/swiftc ] && ! command -v swiftc >/dev/null 2>&1; then
  echo "ERROR: swiftc not found. Please install Xcode Command Line Tools first: xcode-select --install" >&2
  exit 1
fi

ARCH="$(uname -m)"
case "$ARCH" in
  arm64|aarch64) TARGET="arm64-apple-macosx14.0" ;;
  x86_64)        TARGET="x86_64-apple-macosx14.0" ;;
  *)
    echo "ERROR: unsupported macOS architecture '$ARCH'" >&2
    exit 1
    ;;
esac

if [ "$CHECK_ONLY" -eq 1 ]; then
  TMP_BIN="$(mktemp)"
  trap 'rm -f "$TMP_BIN"' EXIT
  echo "=== Running compile-only check (${TARGET}) ==="
  /usr/bin/swiftc -O -parse-as-library \
    -target "$TARGET" \
    -framework Cocoa -framework SwiftUI \
    "${SCRIPT_DIR}/Sources/GCPVPSMonitor.swift" \
    -o "$TMP_BIN"
  echo "=== Compile check passed ==="
  exit 0
fi

APP_DIR="${HOME}/Applications/GCPVPSMonitor.app"
PLIST_PATH="${HOME}/Library/LaunchAgents/com.gcpfreevps.monitor.plist"
BUNDLE_ID="com.gcpfreevps.monitor"
UID_NUM="$(id -u)"

echo "=== [1/4] Compile GCPVPSMonitor (${TARGET}) ==="
mkdir -p "${APP_DIR}/Contents/MacOS" "${APP_DIR}/Contents/Resources" "${HOME}/Library/LaunchAgents" "${SCRIPT_DIR}/cache"
/usr/bin/swiftc -O -parse-as-library \
  -target "$TARGET" \
  -framework Cocoa -framework SwiftUI \
  "${SCRIPT_DIR}/Sources/GCPVPSMonitor.swift" \
  -o "${APP_DIR}/Contents/MacOS/GCPVPSMonitor"

xml_escape() {
  python3 -c 'import sys, xml.sax.saxutils as x; print(x.escape(sys.argv[1]))' "$1"
}

REPO_ROOT_XML="$(xml_escape "$REPO_ROOT")"
APP_BIN_XML="$(xml_escape "${APP_DIR}/Contents/MacOS/GCPVPSMonitor")"
STDOUT_XML="$(xml_escape "${SCRIPT_DIR}/cache/widget.stdout.log")"
STDERR_XML="$(xml_escape "${SCRIPT_DIR}/cache/widget.stderr.log")"

echo "=== [2/4] Write Info.plist ==="
cat <<EOF > "${APP_DIR}/Contents/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleExecutable</key>
  <string>GCPVPSMonitor</string>
  <key>CFBundleIdentifier</key>
  <string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>GCPVPSMonitor</string>
  <key>CFBundleDisplayName</key>
  <string>GCP VPS 监控</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>GCPVPSRepoRoot</key>
  <string>${REPO_ROOT_XML}</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
</dict>
</plist>
EOF

echo "=== [3/4] Ad-hoc codesign ==="
codesign --force --deep --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

echo "=== [4/4] Install LaunchAgent & start widget ==="
cat <<EOF > "$PLIST_PATH"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${BUNDLE_ID}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${APP_BIN_XML}</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <false/>
  <key>StandardOutPath</key>
  <string>${STDOUT_XML}</string>
  <key>StandardErrorPath</key>
  <string>${STDERR_XML}</string>
</dict>
</plist>
EOF

launchctl bootout "gui/${UID_NUM}/${BUNDLE_ID}" 2>/dev/null || true
pkill -x GCPVPSMonitor 2>/dev/null || true
sleep 1
launchctl bootstrap "gui/${UID_NUM}" "$PLIST_PATH"
echo "Done! Check your macOS menu bar for the ☁️ icon."

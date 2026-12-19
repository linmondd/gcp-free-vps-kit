#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_DIR="${HOME}/Applications/GCPVPSMonitor.app"
STAGING_DIR="${APP_DIR}.staging"
PLIST_PATH="${HOME}/Library/LaunchAgents/com.gcpfreevps.monitor.plist"
PLIST_STAGING="${PLIST_PATH}.staging"
BUNDLE_ID="com.gcpfreevps.monitor"
UID_NUM="$(id -u)"
MODE="${1:-}"
BACKUP_ROOT=""
NEED_ROLLBACK=0

case "$MODE" in
  ""|--check-only|--uninstall) ;;
  *)
    echo "Usage: $0 [--check-only|--uninstall]" >&2
    exit 2
    ;;
esac

if [[ "$MODE" != "--uninstall" ]]; then
  if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "ERROR: GCPVPSMonitor requires macOS (Darwin)." >&2
    exit 1
  fi
  MACOS_VERSION="$(sw_vers -productVersion)"
  IFS=. read -r MACOS_MAJOR _ <<< "$MACOS_VERSION"
  if [[ ! "$MACOS_MAJOR" =~ ^[0-9]+$ ]] || (( MACOS_MAJOR < 14 )); then
    echo "ERROR: macOS >= 14.0 is required (current: ${MACOS_VERSION})." >&2
    exit 1
  fi

  if [[ -x /usr/bin/swiftc ]]; then
    SWIFTC_BIN="/usr/bin/swiftc"
  elif SWIFTC_BIN="$(command -v swiftc 2>/dev/null)" && [[ -n "$SWIFTC_BIN" ]]; then
    :
  else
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
fi

if [[ "$MODE" == "--check-only" ]]; then
  TMP_BIN="$(mktemp "${TMPDIR:-/tmp}/gcpvps-check.XXXXXX")"
  trap 'rm -f "$TMP_BIN"' EXIT
  echo "=== Running compile-only check (${TARGET}) ==="
  "$SWIFTC_BIN" -O -parse-as-library \
    -target "$TARGET" \
    -framework Cocoa -framework SwiftUI \
    "${SCRIPT_DIR}/Sources/GCPVPSMonitor.swift" \
    -o "$TMP_BIN"
  echo "=== Compile check passed ==="
  exit 0
fi

list_widget_pids() {
  ps -u "$UID_NUM" -o pid=,args= | awk -v bin="${APP_DIR}/Contents/MacOS/GCPVPSMonitor" '{
    pid=$1; $1=""; sub(/^[[:space:]]+/, "")
    if ($0 == bin || index($0, bin " ") == 1) print pid
  }'
}

process_running() {
  [[ -n "$(list_widget_pids)" ]]
}

stop_widget() {
  launchctl bootout "gui/${UID_NUM}/${BUNDLE_ID}" 2>/dev/null || true
  for _ in {1..50}; do
    process_running || return 0
    sleep 0.1
  done
  for pid in $(list_widget_pids); do
    kill -TERM "$pid" 2>/dev/null || true
  done
  sleep 0.2
  if process_running; then
    for pid in $(list_widget_pids); do
      kill -KILL "$pid" 2>/dev/null || true
    done
    sleep 0.2
  fi
  ! process_running
}

bootstrap_widget() {
  for _ in 1 2 3; do
    if launchctl bootstrap "gui/${UID_NUM}" "$PLIST_PATH"; then
      return 0
    fi
    sleep 0.3
  done
  return 1
}

if [[ "$MODE" == "--uninstall" ]]; then
  if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "ERROR: GCPVPSMonitor requires macOS (Darwin) to uninstall." >&2
    exit 1
  fi
  stop_widget || true
  rm -f "$PLIST_PATH" "$PLIST_STAGING"
  rm -rf "$APP_DIR" "$STAGING_DIR"
  defaults delete "$BUNDLE_ID" 2>/dev/null || true
  echo "GCPVPSMonitor and its LaunchAgent have been removed."
  echo "Runtime cache and any rollback backups were preserved; remove cache manually at ${SCRIPT_DIR}/cache if no longer needed."
  exit 0
fi

xml_escape() {
  python3 -c 'import sys, xml.sax.saxutils as x; print(x.escape(sys.argv[1]))' "$1"
}

cleanup_temp() {
  local exit_code=$?
  if [[ "$NEED_ROLLBACK" -eq 1 ]]; then
    rollback
  fi
  if [[ -n "$STAGING_DIR" && "$STAGING_DIR" == *.staging && -d "$STAGING_DIR" ]]; then
    rm -rf "$STAGING_DIR"
  fi
  rm -f "$PLIST_STAGING"
  if [[ -n "$BACKUP_ROOT" && -d "$BACKUP_ROOT" ]]; then
    rmdir "$BACKUP_ROOT" 2>/dev/null || true
  fi
  return "$exit_code"
}
trap cleanup_temp EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -p "${HOME}/Applications" "${HOME}/Library/LaunchAgents" "${SCRIPT_DIR}/cache"
chmod 700 "${SCRIPT_DIR}/cache"
rm -rf "$STAGING_DIR"
rm -f "$PLIST_STAGING"

echo "=== [1/5] Compile into staging (${TARGET}) ==="
mkdir -p "${STAGING_DIR}/Contents/MacOS" "${STAGING_DIR}/Contents/Resources"
"$SWIFTC_BIN" -O -parse-as-library \
  -target "$TARGET" \
  -framework Cocoa -framework SwiftUI \
  "${SCRIPT_DIR}/Sources/GCPVPSMonitor.swift" \
  -o "${STAGING_DIR}/Contents/MacOS/GCPVPSMonitor"

REPO_ROOT_XML="$(xml_escape "$REPO_ROOT")"
APP_BIN_XML="$(xml_escape "${APP_DIR}/Contents/MacOS/GCPVPSMonitor")"
STDOUT_XML="$(xml_escape "${SCRIPT_DIR}/cache/widget.stdout.log")"
STDERR_XML="$(xml_escape "${SCRIPT_DIR}/cache/widget.stderr.log")"

echo "=== [2/5] Write staged Info.plist and LaunchAgent ==="
cat <<EOF > "${STAGING_DIR}/Contents/Info.plist"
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

cat <<EOF > "$PLIST_STAGING"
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
  <key>WorkingDirectory</key>
  <string>${REPO_ROOT_XML}</string>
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

echo "=== [3/5] Verify staged ad-hoc codesign ==="
codesign --force --deep --sign - "$STAGING_DIR"
codesign --verify --deep --strict "$STAGING_DIR"

rollback() {
  set +e
  echo "ERROR: installation failed; rolling back." >&2
  stop_widget
  rm -rf "$APP_DIR"
  if [[ -n "$BACKUP_ROOT" && -d "${BACKUP_ROOT}/GCPVPSMonitor.app" ]]; then
    mv "${BACKUP_ROOT}/GCPVPSMonitor.app" "$APP_DIR"
  fi
  rm -f "$PLIST_PATH"
  if [[ -n "$BACKUP_ROOT" && -f "${BACKUP_ROOT}/LaunchAgent.plist" ]]; then
    mv "${BACKUP_ROOT}/LaunchAgent.plist" "$PLIST_PATH"
    if [[ -d "$APP_DIR" ]]; then
      launchctl bootstrap "gui/${UID_NUM}" "$PLIST_PATH" 2>/dev/null
    fi
  fi
}

echo "=== [4/5] Stop old widget and stage rollback copies ==="
stop_widget || { echo "ERROR: existing GCPVPSMonitor process did not stop." >&2; exit 1; }
BACKUP_ROOT="$(mktemp -d "${HOME}/Applications/.GCPVPSMonitor-backup.XXXXXX")"
NEED_ROLLBACK=1
if [[ -d "$APP_DIR" ]]; then
  mv "$APP_DIR" "${BACKUP_ROOT}/GCPVPSMonitor.app"
fi
if [[ -f "$PLIST_PATH" ]]; then
  mv "$PLIST_PATH" "${BACKUP_ROOT}/LaunchAgent.plist"
fi

echo "=== [5/5] Install, bootstrap, and verify ==="
mv "$STAGING_DIR" "$APP_DIR"
mv "$PLIST_STAGING" "$PLIST_PATH"
bootstrap_widget

HEALTHY=0
for _ in {1..50}; do
  candidate="$(list_widget_pids | awk 'NR == 1 { print; exit }')"
  if [[ -n "$candidate" ]]; then
    sleep 1.0
    service_state="$(launchctl print "gui/${UID_NUM}/${BUNDLE_ID}" 2>/dev/null || true)"
    if list_widget_pids | awk -v target="$candidate" '$0 == target { found=1 } END { exit(found ? 0 : 1) }' &&
       [[ "$service_state" == *"state = running"* || "$service_state" == *"state = active"* ]]; then
      HEALTHY=1
      break
    fi
  fi
  sleep 0.1
done
if [[ "$HEALTHY" -ne 1 ]]; then
  echo "ERROR: new GCPVPSMonitor process did not remain healthy." >&2
  exit 1
fi

NEED_ROLLBACK=0
rm -rf "$BACKUP_ROOT"
BACKUP_ROOT=""
echo "Done! Check your macOS menu bar for the ☁️ icon."

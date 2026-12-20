#!/usr/bin/env bash
set -euo pipefail
umask 077

GCLOUD_ERR_FILE=""
QR_TMP_DIR=""
cleanup_qr_temp() {
  local rc=$?
  [ -z "$GCLOUD_ERR_FILE" ] || rm -f "$GCLOUD_ERR_FILE"
  [ -z "$QR_TMP_DIR" ] || rm -rf "$QR_TMP_DIR"
  return "$rc"
}
trap cleanup_qr_temp EXIT

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
. "${SCRIPT_DIR}/common.sh"

CONFIG_FILE="${GCP_VPS_CONFIG:-${REPO_DIR}/config.env}"
CONFIG_EXPLICIT=0
[ -n "${GCP_VPS_CONFIG:-}" ] && CONFIG_EXPLICIT=1
LOCAL_DIR="${LOCAL_DIR:-}"
LOCAL_DIR_EXPLICIT=0
[ -n "${LOCAL_DIR:-}" ] && LOCAL_DIR_EXPLICIT=1
CRED_FILE=""
OUT_FILE=""
URI=""
SHOW_TERMINAL=1
OPEN_SHADOWROCKET=0
REFRESH_IP=0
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
    --cred)
      require_option_value "$@"
      CRED_FILE="$2"
      shift 2
      ;;
    --out)
      require_option_value "$@"
      OUT_FILE="$2"
      shift 2
      ;;
    --uri)
      require_option_value "$@"
      URI="$2"
      shift 2
      ;;
    --no-terminal) SHOW_TERMINAL=0; shift ;;
    --open-shadowrocket) OPEN_SHADOWROCKET=1; shift ;;
    --refresh-ip) REFRESH_IP=1; shift ;;
    --) STOP_OPTIONS=1; shift ;;
    -h|--help)
      cat <<'EOF'
Usage: ./scripts/generate_qr.sh [options]

Options:
  --config <path>         Config file (default: ./config.env or GCP_VPS_CONFIG)
  --local-dir <dir>       Override per-profile local directory
  --uri <vless://...>     Generate QR for a specific VLESS URI instead of credentials.txt
  --cred <path>           Path to credentials.txt (default: <local-dir>/credentials.txt)
  --out <path>            Output PNG path (default: <local-dir>/shadowrocket-vless-qr.png)
  --refresh-ip            Query live VM IP from GCP and atomically update credentials.txt
  --no-terminal           Skip printing ASCII/UTF-8 QR code to terminal
  --open-shadowrocket     (macOS) Directly trigger Shadowrocket URL scheme import
  -h, --help              Show this help
EOF
      exit 0
      ;;
    *) echo "ERROR: unknown argument '$1'" >&2; exit 1 ;;
  esac
done

LOCAL_DIR="$(resolve_local_dir "$REPO_DIR" "$CONFIG_FILE" "$CONFIG_EXPLICIT" "$LOCAL_DIR" "$LOCAL_DIR_EXPLICIT")"
[ -n "$CRED_FILE" ] || CRED_FILE="${LOCAL_DIR}/credentials.txt"
[ -n "$OUT_FILE" ] || OUT_FILE="${LOCAL_DIR}/shadowrocket-vless-qr.png"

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

if [ "$REFRESH_IP" -eq 1 ]; then
  [ -f "$CONFIG_FILE" ] || { echo "ERROR: config file not found at $CONFIG_FILE" >&2; exit 1; }
  [ -f "$CRED_FILE" ] || { echo "ERROR: credentials file not found at $CRED_FILE" >&2; exit 1; }
  GCLOUD_BIN="$(find_gcloud)" || { echo "ERROR: gcloud not found." >&2; exit 1; }
  GCP_PROJECT_ID=""
  GCP_ZONE=""
  VM_NAME=""
  STATIC_IP_MODE=""
  load_config_keys "$CONFIG_FILE" GCP_PROJECT_ID GCP_ZONE VM_NAME STATIC_IP_MODE
  apply_gcloud_proxy "$CONFIG_FILE"
  [ -n "$GCP_PROJECT_ID" ] && [ -n "$GCP_ZONE" ] && [ -n "$VM_NAME" ] || {
    echo "ERROR: GCP_PROJECT_ID/GCP_ZONE/VM_NAME missing in $CONFIG_FILE" >&2
    exit 1
  }
  if [ "$STATIC_IP_MODE" = "static" ]; then
    echo "WARNING: STATIC_IP_MODE=static in $CONFIG_FILE. Confirm why the static external IP changed before continuing." >&2
  fi
  GCLOUD_ERR_FILE="$(mktemp)"
  chmod 600 "$GCLOUD_ERR_FILE"
  if ! GCLOUD_IP_OUT="$("$GCLOUD_BIN" compute instances describe "$VM_NAME" --zone="$GCP_ZONE" --project="$GCP_PROJECT_ID" --format='value(networkInterfaces[0].accessConfigs[0].natIP)' 2>"$GCLOUD_ERR_FILE")"; then
    echo "ERROR: failed to query VM external IP." >&2
    [ ! -s "$GCLOUD_ERR_FILE" ] || cat "$GCLOUD_ERR_FILE" >&2
    rm -f "$GCLOUD_ERR_FILE"
    GCLOUD_ERR_FILE=""
    exit 1
  fi
  rm -f "$GCLOUD_ERR_FILE"
  GCLOUD_ERR_FILE=""
  NEW_IP="$(printf '%s' "$GCLOUD_IP_OUT" | tr -d '\r\n')"
  if ! python3 -I - "$NEW_IP" <<'PY'
import ipaddress
import sys
try:
    ipaddress.ip_address(sys.argv[1])
except ValueError:
    raise SystemExit(1)
PY
  then
    echo "ERROR: VM '${VM_NAME}' has no valid external IP (is it stopped?)" >&2
    exit 1
  fi

  if ! python3 -I - "$CRED_FILE" "$NEW_IP" <<'PY'
import ipaddress
import os
import sys
import tempfile
from urllib.parse import urlsplit, urlunsplit

cred_path, new_ip = sys.argv[1], sys.argv[2]
new_ip = str(ipaddress.ip_address(new_ip))
with open(cred_path, "r", encoding="utf-8", newline="") as f:
    lines = f.read().splitlines(keepends=True)

found_ip = False
found_uri = False
out = []
for line in lines:
    stripped = line.rstrip("\r\n")
    ending = line[len(stripped):]
    if stripped.startswith("CURRENT_IP="):
        found_ip = True
        out.append(f"CURRENT_IP={new_ip}{ending or os.linesep}")
    elif stripped.startswith("SHADOWROCKET_URI="):
        found_uri = True
        raw_uri = stripped[len("SHADOWROCKET_URI="):]
        try:
            parts = urlsplit(raw_uri)
            if parts.scheme != "vless" or not parts.hostname:
                raise ValueError("not a VLESS URI with a host")
            if "@" not in parts.netloc or not parts.netloc.rsplit("@", 1)[0]:
                raise ValueError("VLESS URI must include userinfo@host")
            userinfo = parts.netloc.rsplit("@", 1)[0]
            host = f"[{new_ip}]" if ":" in new_ip else new_ip
            try:
                port = parts.port
            except ValueError as exc:
                raise ValueError(f"invalid URI port: {exc}") from exc
            netloc = f"{userinfo}@{host}" + (f":{port}" if port is not None else "")
            updated_uri = urlunsplit((parts.scheme, netloc, parts.path, parts.query, parts.fragment))
        except Exception as exc:
            print(f"ERROR: cannot parse SHADOWROCKET_URI: {exc}", file=sys.stderr)
            raise SystemExit(1)
        out.append(f"SHADOWROCKET_URI={updated_uri}{ending or os.linesep}")
    else:
        out.append(line)

if not found_ip or not found_uri:
    missing = []
    if not found_ip:
        missing.append("CURRENT_IP=")
    if not found_uri:
        missing.append("SHADOWROCKET_URI=")
    print(f"ERROR: credentials file is missing required line(s): {', '.join(missing)}", file=sys.stderr)
    raise SystemExit(1)

directory = os.path.dirname(os.path.abspath(cred_path))
fd, tmp = tempfile.mkstemp(prefix=".cred.", dir=directory)
try:
    os.fchmod(fd, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8", newline="") as f:
        f.writelines(out)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, cred_path)
except Exception:
    try:
        os.unlink(tmp)
    except OSError:
        pass
    raise
PY
  then
    exit 1
  fi
  echo "Updated CURRENT_IP and SHADOWROCKET_URI to ${NEW_IP} in ${CRED_FILE}"
fi

if [ -z "$URI" ]; then
  if [ ! -f "$CRED_FILE" ]; then
    echo "ERROR: credentials file not found at $CRED_FILE (run ./deploy.sh first or pass --uri)" >&2
    exit 1
  fi
  SHADOWROCKET_URI=""
  load_config_keys "$CRED_FILE" SHADOWROCKET_URI
  URI="$SHADOWROCKET_URI"
fi

if [ -z "$URI" ]; then
  echo "ERROR: SHADOWROCKET_URI is empty" >&2
  exit 1
fi
if [[ "$URI" != vless://* ]]; then
  echo "ERROR: URI must start with vless://" >&2
  exit 1
fi

OUT_DIR="$(dirname "$OUT_FILE")"
mkdir -p "$OUT_DIR"
QR_TMP_DIR="$(mktemp -d "${OUT_DIR}/.qr-tmp.XXXXXX")"

if command -v qrencode >/dev/null 2>&1; then
  TMP_RAW="${QR_TMP_DIR}/raw.png"
  TMP_VERIFY="${QR_TMP_DIR}/verified.png"
  printf '%s' "$URI" | qrencode -s 10 -m 4 -l M -o "$TMP_RAW"

  if [ "$(uname -s)" = "Darwin" ] && command -v swift >/dev/null 2>&1; then
    VPS_QR_URI="$URI" VPS_QR_SRC="$TMP_RAW" VPS_QR_DST="$TMP_VERIFY" swift - <<'SWIFT'
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

let env = ProcessInfo.processInfo.environment
guard let srcPath = env["VPS_QR_SRC"],
      let dstPath = env["VPS_QR_DST"],
      let expected = env["VPS_QR_URI"] else {
    fputs("ERROR: missing QR verification environment variables\n", stderr)
    exit(1)
}
let srcURL = URL(fileURLWithPath: srcPath)
let dstURL = URL(fileURLWithPath: dstPath)

guard let src = CGImageSourceCreateWithURL(srcURL as CFURL, nil),
      let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
    fputs("ERROR: failed to read raw QR PNG\n", stderr)
    exit(1)
}

let w = cg.width
let h = cg.height
let cs = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(
    data: nil,
    width: w,
    height: h,
    bitsPerComponent: 8,
    bytesPerRow: w * 4,
    space: cs,
    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
) else {
    fputs("ERROR: failed to allocate RGB context\n", stderr)
    exit(1)
}

ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
ctx.interpolationQuality = .none
ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

guard let rgb = ctx.makeImage(),
      let dst = CGImageDestinationCreateWithURL(dstURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
    fputs("ERROR: failed to create RGB QR destination\n", stderr)
    exit(1)
}
CGImageDestinationAddImage(dst, rgb, nil)
guard CGImageDestinationFinalize(dst) else {
    fputs("ERROR: failed to finalize RGB QR PNG\n", stderr)
    exit(1)
}

guard let ci = CIImage(contentsOf: dstURL) else {
    fputs("ERROR: failed to reload QR PNG for verification\n", stderr)
    exit(1)
}
let det = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])!
let decoded = (det.features(in: ci).first as? CIQRCodeFeature)?.messageString
if decoded != expected {
    fputs("ERROR: macOS CoreImage QR verification mismatch\n", stderr)
    exit(2)
}
SWIFT
    [ -s "$TMP_VERIFY" ] || { echo "ERROR: verified QR PNG was not produced" >&2; exit 1; }
    chmod 600 "$TMP_VERIFY"
    mv -f "$TMP_VERIFY" "$OUT_FILE"
  else
    chmod 600 "$TMP_RAW"
    mv -f "$TMP_RAW" "$OUT_FILE"
  fi

  chmod 600 "$OUT_FILE"
  if [ "$(uname -s)" = "Darwin" ] && command -v swift >/dev/null 2>&1; then
    echo "QR image saved & verified (macOS CoreImage): $OUT_FILE"
  else
    echo "QR image saved: $OUT_FILE"
  fi

  if [ "$SHOW_TERMINAL" -eq 1 ]; then
    echo ""
    echo "Scan with Shadowrocket (Home tab -> '+') or v2rayNG:"
    printf '%s' "$URI" | qrencode -t ANSIUTF8 -m 2 -l M
  fi
else
  echo "Note: 'qrencode' not installed (PNG/terminal QR skipped)."
  echo "  Install on macOS: brew install qrencode"
  echo "  Install on Debian/Ubuntu: sudo apt-get install qrencode"
fi

echo ""
echo "Shadowrocket / v2rayNG Share Link:"
printf '%s\n' "$URI"

if [ "$(uname -s)" = "Darwin" ]; then
  echo ""
  echo "macOS Shadowrocket direct import command:"
  echo "open -a Shadowrocket '<上述 URI>'"
  if [ "$OPEN_SHADOWROCKET" -eq 1 ]; then
    if [ -d "/Applications/Shadowrocket.app" ] || [ -d "${HOME}/Applications/Shadowrocket.app" ]; then
      open -a Shadowrocket "$URI"
    else
      echo "WARNING: Shadowrocket.app not found in /Applications or ~/Applications." >&2
    fi
  fi
fi

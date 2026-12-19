#!/usr/bin/env bash
set -euo pipefail
umask 077

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
CRED_FILE="${REPO_DIR}/local/credentials.txt"
CONFIG_FILE="${REPO_DIR}/config.env"
OUT_FILE="${REPO_DIR}/local/shadowrocket-vless-qr.png"
URI=""
SHOW_TERMINAL=1
OPEN_SHADOWROCKET=0
REFRESH_IP=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --cred)
      CRED_FILE="${2:?missing path}"
      shift 2
      ;;
    --out)
      OUT_FILE="${2:?missing path}"
      shift 2
      ;;
    --uri)
      URI="${2:?missing uri}"
      shift 2
      ;;
    --no-terminal)
      SHOW_TERMINAL=0
      shift
      ;;
    --open-shadowrocket)
      OPEN_SHADOWROCKET=1
      shift
      ;;
    --refresh-ip)
      REFRESH_IP=1
      shift
      ;;
    -h|--help)
      cat <<'EOF'
Usage: ./scripts/generate_qr.sh [options]

Options:
  --uri <vless://...>     Generate QR for a specific VLESS URI instead of reading local/credentials.txt
  --cred <path>           Path to credentials.txt (default: ./local/credentials.txt)
  --out <path>            Output PNG path (default: ./local/shadowrocket-vless-qr.png)
  --refresh-ip            Query live VM IP from GCP (useful after ephemeral IP restart) and update local/credentials.txt
  --no-terminal           Skip printing ASCII/UTF-8 QR code to terminal
  --open-shadowrocket     (macOS) Directly trigger Shadowrocket URL scheme import
  -h, --help              Show this help
EOF
      exit 0
      ;;
    *)
      echo "ERROR: unknown argument '$1'" >&2
      exit 1
      ;;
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

if [ "$REFRESH_IP" -eq 1 ]; then
  [ -f "$CRED_FILE" ] || { echo "ERROR: credentials file not found at $CRED_FILE" >&2; exit 1; }
  GCLOUD_BIN="$(find_gcloud)" || { echo "ERROR: gcloud not found." >&2; exit 1; }
  GCP_PROJECT_ID="$(awk -F= '/^GCP_PROJECT_ID=/{print $2; exit}' "$CRED_FILE")"
  GCP_ZONE="$(awk -F= '/^GCP_ZONE=/{print $2; exit}' "$CRED_FILE")"
  VM_NAME="$(awk -F= '/^VM_NAME=/{print $2; exit}' "$CRED_FILE")"
  NEW_IP="$("$GCLOUD_BIN" compute instances describe "$VM_NAME" --zone="$GCP_ZONE" --project="$GCP_PROJECT_ID" --format='value(networkInterfaces[0].accessConfigs[0].natIP)')"
  [ -n "$NEW_IP" ] || { echo "ERROR: VM '${VM_NAME}' has no external IP (is it stopped?)" >&2; exit 1; }

  python3 - "$CRED_FILE" "$NEW_IP" <<'PY'
import os, re, sys, tempfile
cred_path, new_ip = sys.argv[1], sys.argv[2]
lines = open(cred_path, "r", encoding="utf-8").read().splitlines(True)
out = []
for line in lines:
    if line.startswith("CURRENT_IP="):
        out.append(f"CURRENT_IP={new_ip}\n")
    elif line.startswith("SHADOWROCKET_URI="):
        uri = line[len("SHADOWROCKET_URI="):]
        uri = re.sub(r"@[^:/?#]+(:[0-9]+)?\?", f"@{new_ip}\\1?", uri, count=1)
        out.append(f"SHADOWROCKET_URI={uri}")
    else:
        out.append(line)
fd, tmp = tempfile.mkstemp(prefix=".cred.", dir=os.path.dirname(cred_path))
with os.fdopen(fd, "w", encoding="utf-8") as f:
    f.writelines(out)
os.chmod(tmp, 0o600)
os.replace(tmp, cred_path)
PY
  echo "Updated CURRENT_IP and SHADOWROCKET_URI to ${NEW_IP} in ${CRED_FILE}"
fi

if [ -z "$URI" ]; then
  if [ ! -f "$CRED_FILE" ]; then
    echo "ERROR: credentials file not found at $CRED_FILE (run ./deploy.sh first or pass --uri)" >&2
    exit 1
  fi
  URI="$(awk -F= '/^SHADOWROCKET_URI=/{sub(/^SHADOWROCKET_URI=/, ""); print; exit}' "$CRED_FILE")"
fi

if [ -z "$URI" ]; then
  echo "ERROR: SHADOWROCKET_URI is empty" >&2
  exit 1
fi

mkdir -p "$(dirname "$OUT_FILE")"

if command -v qrencode >/dev/null 2>&1; then
  TMP_RAW="${OUT_FILE}.raw.tmp"
  trap 'rm -f "$TMP_RAW"' EXIT
  qrencode -s 10 -m 4 -l M -o "$TMP_RAW" -- "$URI"

  if [ "$(uname -s)" = "Darwin" ] && command -v swift >/dev/null 2>&1; then
    swift - "$TMP_RAW" "$OUT_FILE" "$URI" <<'SWIFT'
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
let srcURL = URL(fileURLWithPath: args[1])
let dstURL = URL(fileURLWithPath: args[2])
let expected = args[3]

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
    fputs("ERROR: failed to write RGB PNG\n", stderr)
    exit(1)
}
CGImageDestinationAddImage(dst, rgb, nil)
guard CGImageDestinationFinalize(dst) else {
    fputs("ERROR: failed to finalize RGB PNG\n", stderr)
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
    rm -f "$TMP_RAW"
  else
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
    qrencode -t ANSIUTF8 -m 2 -l M -- "$URI"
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
  printf "open -a Shadowrocket '%s'\n" "$URI"
  if [ "$OPEN_SHADOWROCKET" -eq 1 ]; then
    if [ -d "/Applications/Shadowrocket.app" ] || [ -d "${HOME}/Applications/Shadowrocket.app" ]; then
      open -a Shadowrocket "$URI"
    else
      echo "WARNING: Shadowrocket.app not found in /Applications or ~/Applications." >&2
    fi
  fi
fi

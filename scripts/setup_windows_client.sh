#!/usr/bin/env bash
# One-command takeover of the Windows v2rayN client:
#   1. read the vless:// node link (from --uri or ./local/credentials.txt)
#   2. upsert the node into v2rayN's SQLite profile database (idempotent)
#   3. patch guiNConfig.json: select the node + enable system proxy
#      (patch-only; every other user setting is preserved)
#   4. restart v2rayN and verify the local socks port can reach Google
#
# Run inside WSL (v1 or v2). Windows path example for --v2rayn-dir:
#   C:\Users\<you>\Tools\v2rayN   or   C:/Users/<you>/Tools/v2rayN
set -euo pipefail
umask 077

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
. "${SCRIPT_DIR}/common.sh"

V2RAYN_DIR=""
URI=""
SOCKS_PORT=""
SHOW_HELP=0

usage() {
  cat <<'EOF'
Usage: ./scripts/setup_windows_client.sh --v2rayn-dir <path> [options]

Required:
  --v2rayn-dir <path>   Windows install dir of v2rayN, e.g. C:\Users\you\Tools\v2rayN
                        (auto-detected under common locations if omitted)

Options:
  --uri <vless://...>   Node link; default: read from ./local/credentials.txt
  --local-dir <dir>     State dir holding credentials.txt (default: ./local)
  --socks-port <port>   v2rayN local socks port (default: read guiNConfig.json Inbound[0].LocalPort, fallback 10808)
  -h, --help            Show this help

Examples:
  ./scripts/setup_windows_client.sh --v2rayn-dir 'C:\Users\me\Tools\v2rayN'
  ./scripts/setup_windows_client.sh --v2rayn-dir /mnt/c/Users/me/Tools/v2rayN \
      --uri 'vless://<UUID>@<IP>:443?security=reality&...'
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --v2rayn-dir) require_option_value "$@"; V2RAYN_DIR="$2"; shift 2 ;;
    --uri)        require_option_value "$@"; URI="$2"; shift 2 ;;
    --local-dir)  require_option_value "$@"; LOCAL_DIR="$2"; shift 2 ;;
    --socks-port) require_option_value "$@"; SOCKS_PORT="$2"; shift 2 ;;
    -h|--help)    SHOW_HELP=1; shift ;;
    *) echo "ERROR: unknown argument '$1'" >&2; exit 1 ;;
  esac
done

[ "$SHOW_HELP" -eq 1 ] && { usage; exit 0; }

if [ -n "$SOCKS_PORT" ]; then
  [[ "$SOCKS_PORT" =~ ^[0-9]+$ ]] && [ "$SOCKS_PORT" -ge 1 ] && [ "$SOCKS_PORT" -le 65535 ] || {
    echo "ERROR: invalid --socks-port '$SOCKS_PORT'" >&2
    exit 1
  }
fi

LOCAL_DIR="${LOCAL_DIR:-${REPO_DIR}/local}"

# ---------------------------------------------------------------- resolve URI
if [ -z "$URI" ]; then
  CRED_FILE="${LOCAL_DIR}/credentials.txt"
  [ -f "$CRED_FILE" ] || {
    echo "ERROR: node link not found. Provide --uri 'vless://...' or run" >&2
    echo "       generate_qr.sh first so ${CRED_FILE} exists." >&2
    exit 1
  }
  URI="$(grep -oE 'vless://[^[:space:]"'\''>]+' "$CRED_FILE" | head -n 1 || true)"
  if [ -z "$URI" ]; then
    URI="$( { grep -E '^SHADOWROCKET_URI=' "$CRED_FILE" | head -n 1 | cut -d= -f2- | tr -d '"'\'''; } || true )"
  fi
  [ -n "$URI" ] || { echo "ERROR: no vless:// link inside $CRED_FILE" >&2; exit 1; }
  echo "INFO: node link read from ${CRED_FILE}"
fi

# Validate the URI BEFORE killing v2rayN or touching any of its files, so a
# bad link can never leave the user with a stopped client and a dead proxy.
KIT_URI="$URI" python3 <<'PY'
import os
import sys
from urllib.parse import parse_qs, urlparse

parsed = urlparse(os.environ["KIT_URI"])
qs = {k: v[0] for k, v in parse_qs(parsed.query).items()}
if parsed.scheme != "vless":
    sys.exit("ERROR: only vless:// links are supported")
if not parsed.hostname or not parsed.username:
    sys.exit("ERROR: vless link must include uuid@host")
try:
    port = parsed.port
except ValueError:
    sys.exit("ERROR: invalid port in vless link")
if port is not None and not 1 <= port <= 65535:
    sys.exit("ERROR: invalid port in vless link")
if qs.get("security", "") != "reality":
    sys.exit("ERROR: link is not VLESS+Reality (security=%s)" % qs.get("security"))
if not qs.get("pbk"):
    sys.exit("ERROR: link is missing the Reality public key (pbk)")
PY

# ------------------------------------------------- resolve v2rayN install dir
win_to_mnt() {
  # C:\Users\me\... | C:/Users/me/... | /mnt/c/Users/me/... -> /mnt/c/Users/me/...
  local p="$1"
  if [[ "$p" == /mnt/* ]]; then
    printf '%s\n' "$p"
    return 0
  fi
  if command -v wslpath >/dev/null 2>&1; then
    local converted
    if converted="$(wslpath -u "$p" 2>/dev/null)" && [ -n "$converted" ]; then
      printf '%s\n' "$converted"
      return 0
    fi
  fi
  local drive="${p:0:1}"
  local rest="${p:2}"
  rest="${rest//\\//}"
  printf '/mnt/%s%s\n' "$(printf '%s' "$drive" | tr 'A-Z' 'a-z')" "$rest"
}

if [ -z "$V2RAYN_DIR" ]; then
  for candidate in /mnt/c/Users/*/Tools/v2rayN*/v2rayN.exe \
                   /mnt/c/Users/*/Downloads/v2rayN*/v2rayN.exe \
                   /mnt/c/Program\ Files/v2rayN*/v2rayN.exe; do
    [ -f "$candidate" ] || continue
    V2RAYN_DIR="$(dirname "$candidate")"
    break
  done
fi
[ -n "$V2RAYN_DIR" ] || { echo "ERROR: v2rayN not found; pass --v2rayn-dir." >&2; exit 1; }

MNT_DIR="$(win_to_mnt "$V2RAYN_DIR")"
DB_FILE="${MNT_DIR}/guiConfigs/guiNDB.db"
CFG_FILE="${MNT_DIR}/guiConfigs/guiNConfig.json"
[ -f "${MNT_DIR}/v2rayN.exe" ] || { echo "ERROR: v2rayN.exe not found in ${MNT_DIR}" >&2; exit 1; }
[ -f "$DB_FILE" ] || { echo "ERROR: ${DB_FILE} not found; start v2rayN once and retry." >&2; exit 1; }
echo "INFO: v2rayN dir = ${MNT_DIR}"

DETECTED_PORT="$(KIT_DB="$DB_FILE" KIT_CFG="$CFG_FILE" KIT_USER_PORT="$SOCKS_PORT" python3 <<'PY'
import json
import os
import sqlite3
import sys
from pathlib import Path

db_path = os.environ["KIT_DB"]
cfg_path = os.environ["KIT_CFG"]
user_port = os.environ.get("KIT_USER_PORT", "").strip()
cfg = {}
if os.path.exists(cfg_path):
    try:
        with open(cfg_path, "r", encoding="utf-8-sig") as f:
            cfg = json.load(f)
        if cfg is None:
            cfg = {}
    except (OSError, json.JSONDecodeError) as exc:
        sys.exit(f"ERROR: cannot parse {cfg_path}: {exc}")
    if not isinstance(cfg, dict):
        sys.exit(f"ERROR: {cfg_path} must contain a JSON object")

conn = None
try:
    conn = sqlite3.connect(Path(db_path).resolve().as_uri() + "?mode=ro", uri=True)
    cols = [r[1] for r in conn.execute("PRAGMA table_info(ProfileItem)")]
    required = {
        "IndexId", "ConfigType", "ConfigVersion", "Subid", "IsSub",
        "PreSocksPort", "DisplayLog", "Remarks", "Address", "Port",
        "Password", "Username", "Network", "HeaderType", "RequestHost",
        "Path", "StreamSecurity", "AllowInsecure", "Sni", "Alpn",
        "Fingerprint", "PublicKey", "ShortId", "SpiderX", "MuxEnabled",
        "CoreType", "ProtoExtra",
    }
    missing = required - set(cols)
    if missing:
        sys.exit("ERROR: ProfileItem schema missing columns %s; "
                 "your v2rayN version is incompatible, please report." % sorted(missing))
except sqlite3.Error as exc:
    sys.exit(f"ERROR: cannot inspect {db_path}: {exc}")
finally:
    if conn is not None:
        conn.close()

resolved_port = 10808
if user_port:
    resolved_port = int(user_port)
else:
    inbound = cfg.get("Inbound")
    if isinstance(inbound, list) and inbound and isinstance(inbound[0], dict):
        candidate = inbound[0].get("LocalPort")
        if isinstance(candidate, int) and not isinstance(candidate, bool) and 1 <= candidate <= 65535:
            resolved_port = candidate
print(resolved_port)
PY
)"
SOCKS_PORT="$DETECTED_PORT"
echo "INFO: local socks port = ${SOCKS_PORT}"

# ------------------------------------------------------------ stop v2rayN
if tasklist.exe /FI "IMAGENAME eq v2rayN.exe" 2>/dev/null | grep -qi v2rayN.exe; then
  echo "INFO: stopping v2rayN (process tree)..."
  taskkill.exe /F /T /IM v2rayN.exe >/dev/null 2>&1 || true
  for _ in $(seq 1 10); do
    tasklist.exe /FI "IMAGENAME eq v2rayN.exe" 2>/dev/null | grep -qi v2rayN.exe || break
    sleep 1
  done
  if tasklist.exe /FI "IMAGENAME eq v2rayN.exe" 2>/dev/null | grep -qi v2rayN.exe; then
    echo "ERROR: v2rayN.exe is still running; close it manually and rerun." >&2
    exit 1
  fi
fi

# Back up both files before modifying anything, so an interrupted write is
# always recoverable. Use SQLite's online backup API to handle WAL/journal safely.
BACKUP_TAG=".gcp-vps-kit-backup.$(date +%Y%m%d%H%M%S)"
KIT_SRC_DB="$DB_FILE" KIT_BAK_DB="${DB_FILE}${BACKUP_TAG}" python3 <<'PY'
import os
import sqlite3
from pathlib import Path

src_path = os.environ["KIT_SRC_DB"]
dst_path = os.environ["KIT_BAK_DB"]
src = sqlite3.connect(Path(src_path).resolve().as_uri() + "?mode=ro", uri=True)
try:
    dst = sqlite3.connect(dst_path)
    try:
        src.backup(dst)
    finally:
        dst.close()
finally:
    src.close()
PY
chmod 600 "${DB_FILE}${BACKUP_TAG}" 2>/dev/null || true
if [ -f "$CFG_FILE" ]; then
  cp -p "$CFG_FILE" "${CFG_FILE}${BACKUP_TAG}"
fi
echo "INFO: backups saved next to the originals (suffix ${BACKUP_TAG})"

# -------------------------------------------- write node + config (one shot)
export KIT_URI="$URI" KIT_DB="$DB_FILE" KIT_CFG="$CFG_FILE"
python3 <<'PY'
import json
import os
import sqlite3
import sys
import uuid
from urllib.parse import parse_qs, unquote, urlparse

uri = os.environ["KIT_URI"]
db_path = os.environ["KIT_DB"]
cfg_path = os.environ["KIT_CFG"]

parsed = urlparse(uri)
if parsed.scheme != "vless":
    sys.exit("ERROR: only vless:// links are supported")
password = unquote(parsed.username or "")
address = parsed.hostname or ""
port = parsed.port or 443
qs = {k: v[0] for k, v in parse_qs(parsed.query).items()}
remark = unquote(parsed.fragment or "gcp-free-vps")

if qs.get("security", "") != "reality":
    sys.exit("ERROR: link is not VLESS+Reality (security=%s)" % qs.get("security"))
if not qs.get("pbk"):
    sys.exit("ERROR: link is missing the Reality public key (pbk)")

proto_extra = {"Flow": qs.get("flow", "xtls-rprx-vision"),
               "VlessEncryption": qs.get("encryption", "none")}

columns = {
    "ConfigType": 5,            # EConfigType.VLESS
    "ConfigVersion": 4,         # current v2rayN v7 profile schema version
    "Subid": "",
    "IsSub": 0,
    "PreSocksPort": None,
    "DisplayLog": 1,
    "Remarks": remark,
    "Address": address,
    "Port": port,
    "Password": password,       # v2rayN v7 stores the VLESS UUID here
    "Username": "",
    "Network": qs.get("type", "tcp") or "tcp",
    "HeaderType": qs.get("headerType", "none") or "none",
    "RequestHost": "",
    "Path": "",
    "StreamSecurity": "reality",
    "AllowInsecure": "",
    "Sni": qs.get("sni", ""),
    "Alpn": "",
    "Fingerprint": qs.get("fp", "chrome") or "chrome",
    "PublicKey": qs.get("pbk", ""),
    "ShortId": qs.get("sid", ""),
    "SpiderX": qs.get("spx", "/") or "/",
    "MuxEnabled": 0,            # xtls-rprx-vision requires Mux off
    "CoreType": None,           # default core (Xray)
    "ProtoExtra": json.dumps(proto_extra, ensure_ascii=False),
}

conn = sqlite3.connect(db_path)
cur = conn.cursor()
row = cur.execute(
    "SELECT IndexId FROM ProfileItem WHERE Address=? AND Port=? AND Password=?",
    (address, port, password),
).fetchone()
if row:
    index_id = row[0]
    assignments = ", ".join(f"{k}=?" for k in columns)
    cur.execute(f"UPDATE ProfileItem SET {assignments} WHERE IndexId=?",
                (*columns.values(), index_id))
    print(f"INFO: updated existing profile {index_id}")
else:
    index_id = str(uuid.uuid4())
    all_cols = ["IndexId", *columns.keys()]
    placeholders = ", ".join("?" for _ in all_cols)
    cur.execute(
        f"INSERT INTO ProfileItem ({', '.join(all_cols)}) VALUES ({placeholders})",
        (index_id, *columns.values()),
    )
    print(f"INFO: inserted new profile {index_id}")
conn.commit()
conn.close()

cfg = {}
if os.path.exists(cfg_path):
    try:
        with open(cfg_path, "r", encoding="utf-8-sig") as f:
            cfg = json.load(f) or {}
    except json.JSONDecodeError as e:
        sys.exit(f"ERROR: cannot parse {cfg_path}: {e}")
if not isinstance(cfg, dict):
    cfg = {}
cfg["IndexId"] = index_id
spy = cfg.get("SystemProxyItem")
if not isinstance(spy, dict):
    spy = {}
spy["SysProxyType"] = 1  # ESysProxyType.ForcedChange
cfg["SystemProxyItem"] = spy
tmp = cfg_path + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(cfg, f, ensure_ascii=False, indent=2)
os.replace(tmp, cfg_path)
print("INFO: guiNConfig.json patched (IndexId + system proxy enabled)")
PY

# ------------------------------------------------------------ start v2rayN
echo "INFO: starting v2rayN..."
if command -v wslpath >/dev/null 2>&1; then
  WIN_DIR="$(wslpath -w "$MNT_DIR")"
else
  mnt_rest="${MNT_DIR#/mnt/}"
  drive="${mnt_rest%%/*}"
  sub="${mnt_rest#*/}"
  drive_up="$(printf '%s' "$drive" | tr 'a-z' 'A-Z')"
  WIN_DIR="${drive_up}:\\${sub//\//\\}"
fi
cmd.exe /c start "" /D "$WIN_DIR" v2rayN.exe >/dev/null 2>&1 || true

# ------------------------------------------------------------- verification
# 127.0.0.1 inside WSL2 (default NAT mode) is WSL itself, NOT the Windows host
# running v2rayN. Try loopback first (WSL1 / mirrored networking), then the
# Windows host addresses visible from WSL2.
host_candidates() {
  printf '%s\n' 127.0.0.1
  if grep -qi 'microsoft-standard' /proc/version 2>/dev/null; then
    local gw ns
    gw="$(ip route show default 2>/dev/null | awk 'NR==1 {print $3}' || true)"
    ns="$(awk '/^nameserver/ {print $2; exit}' /etc/resolv.conf 2>/dev/null || true)"
    [ -n "${gw:-}" ] && printf '%s\n' "$gw"
    [ -n "${ns:-}" ] && [ "$ns" != "${gw:-}" ] && printf '%s\n' "$ns"
  fi
}

HOSTS=()
while IFS= read -r h; do
  [ -n "$h" ] && HOSTS+=("$h")
done < <(host_candidates)

port_is_open() {
  python3 - "$1" "$2" <<'PY'
import socket
import sys

try:
    with socket.create_connection((sys.argv[1], int(sys.argv[2])), timeout=2.0):
        sys.exit(0)
except OSError:
    sys.exit(1)
PY
}

PORT_UP=""
SELECTED_HOST=""
for _ in $(seq 1 25); do
  for h in "${HOSTS[@]}"; do
    if port_is_open "$h" "$SOCKS_PORT"; then
      PORT_UP="1"
      SELECTED_HOST="$h"
      break 2
    fi
  done
  sleep 1
done
if [ -z "$PORT_UP" ]; then
  echo "ERROR: could not reach v2rayN socks port ${SOCKS_PORT} on: ${HOSTS[*]}" >&2
  if [ "${#HOSTS[@]}" -gt 1 ]; then
    echo "      WSL2 (NAT) detected. v2rayN listens on the Windows host, and by default" >&2
    echo "      only on Windows loopback. Do ONE of the following, then rerun:" >&2
    echo "        1) v2rayN 设置 → 开启『允许来自局域网的连接 (AllowLANConn)』；或" >&2
    echo "        2) 使用 WSL 镜像网络：.wslconfig 里 [wsl2] networkingMode=mirrored；或" >&2
    echo "        3) 改用 WSL1（与 Windows 共享 localhost）。" >&2
  fi
  echo "      Also confirm v2rayN actually started and its socks port is ${SOCKS_PORT}." >&2
  exit 1
fi
if [ "$SELECTED_HOST" != "127.0.0.1" ]; then
  echo "INFO: verifying through Windows host ${SELECTED_HOST}:${SOCKS_PORT} (WSL2 NAT)."
fi

sleep 3
CODE="$(curl -s -m 20 -x "socks5h://${SELECTED_HOST}:${SOCKS_PORT}" -o /dev/null -w '%{http_code}' \
  https://www.google.com/generate_204 || true)"
if [ "$CODE" = "204" ]; then
  echo ""
  echo "OK: node imported, system proxy enabled via v2rayN, Google reachable."
else
  echo "WARN: local port is up (${SELECTED_HOST}:${SOCKS_PORT}) but Google test returned '${CODE}'." >&2
  echo "      Check the server side (x-ui running? 443 open?)." >&2
  exit 1
fi

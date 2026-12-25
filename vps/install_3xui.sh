#!/usr/bin/env bash
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "ERROR: must run as root" >&2
  exit 1
fi

XUI_VERSION="${XUI_VERSION:-v3.12.0}"
PANEL_PORT="${PANEL_PORT:-20530}"
REALITY_SNI="${REALITY_SNI:-aws.amazon.com}"
NODE_REMARK="${NODE_REMARK:-GCP-Free-Reality}"
LIMIT_BYTES="${LIMIT_BYTES:-214748364800}"
FORCE_RESET=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --force-reset) FORCE_RESET=1; shift ;;
    -h|--help)
      echo "Usage: sudo bash install_3xui.sh [--force-reset]"
      echo "  --force-reset  Back up 3X-UI DB and remove the existing 443/shadowrocket-client inbound before reinstall"
      exit 0
      ;;
    *)
      echo "ERROR: unknown argument '$1'" >&2
      exit 2
      ;;
  esac
done

UNAME_ARCH="$(uname -m)"
case "$UNAME_ARCH" in
  x86_64|amd64)
    ARCH="amd64"
    EXPECTED_SHA256="1ec662ba9339c97e827e8f6ddf6f3487421203dc95151bb587f68399416bafd2"
    ;;
  aarch64|arm64)
    ARCH="arm64"
    EXPECTED_SHA256="0c86dbb958849a92f0c80203267b74055cb1783066fba5570784ab30b82d10c3"
    ;;
  *)
    echo "ERROR: unsupported CPU architecture '$UNAME_ARCH'" >&2
    exit 1
    ;;
esac

TAR_FILE="x-ui-linux-${ARCH}.tar.gz"
TAR_URL="https://github.com/MHSanaei/3x-ui/releases/download/${XUI_VERSION}/${TAR_FILE}"
TMP_DIR="$(mktemp -d)"
trap 'rc=$?; if [ "$rc" -ne 0 ] && [ -f /root/.gcp-free-vps-kit-3xui-recovery ]; then echo "NOTICE: install did not finish; root-only recovery credentials remain at /root/.gcp-free-vps-kit-3xui-recovery" >&2; fi; rm -rf "$TMP_DIR"' EXIT

# Fail before stopping x-ui, removing binaries, or rotating credentials.
# Guard months follow the GCP billing month (US Pacific Time), same TZ rules as
# gcp-egress-guard.sh; a POSIX TZ string needs no tzdata.
read_guard_billing_tz() {
  local conf_file="$1"
  local key value
  local billing_tz="PST8PDT,M3.2.0,M11.1.0"
  [ -f "$conf_file" ] || { printf '%s\n' "$billing_tz"; return 0; }
  while IFS='=' read -r key value || [ -n "${key:-}" ]; do
    key="$(printf '%s' "$key" | tr -d '[:space:]')"
    [ -z "$key" ] && continue
    case "$key" in \#*) continue ;; esac
    case "$key" in
      BILLING_TZ)
        value="${value%%#*}"
        value="$(printf '%s' "$value" | tr -d '[:space:]"'\''')"
        [ -n "$value" ] && billing_tz="$value"
        ;;
    esac
  done < "$conf_file"
  printf '%s\n' "$billing_tz"
}
BILLING_TZ="$(read_guard_billing_tz /etc/gcp-egress-guard.conf)"
NOW_MONTH="$(TZ="$BILLING_TZ" date +%Y-%m)"
GUARD_MONTH=""
GUARD_USED_BYTES=""
GUARD_LAST_RAW=""
GUARD_BOOT_ID=""
GUARD_WARNED=""
GUARD_STATE_TRIPPED=""
if [ -f /var/lib/gcp-egress-guard/state ]; then
  while IFS='=' read -r guard_key guard_value || [ -n "${guard_key:-}" ]; do
    case "$guard_key" in
      MONTH_UTC|MONTH_PT) GUARD_MONTH="$guard_value" ;;
      USED_BYTES) GUARD_USED_BYTES="$guard_value" ;;
      LAST_RAW) GUARD_LAST_RAW="$guard_value" ;;
      BOOT_ID) GUARD_BOOT_ID="$guard_value" ;;
      WARNED) GUARD_WARNED="$guard_value" ;;
      TRIPPED) GUARD_STATE_TRIPPED="$guard_value" ;;
    esac
  done < /var/lib/gcp-egress-guard/state
  if ! [[ "$GUARD_MONTH" =~ ^[0-9]{4}-(0[1-9]|1[0-2])$ ]] ||
     ! [[ "$GUARD_USED_BYTES" =~ ^[0-9]+$ ]] ||
     ! [[ "$GUARD_LAST_RAW" =~ ^[0-9]+$ ]] ||
     [ -z "$GUARD_BOOT_ID" ] ||
     ! [[ "$GUARD_WARNED" =~ ^[01]$ ]] ||
     ! [[ "$GUARD_STATE_TRIPPED" =~ ^[01]$ ]]; then
    echo "ERROR: egress guard state is corrupt; refusing to modify x-ui until state is repaired fail-closed." >&2
    exit 1
  fi
elif [ -f /var/lib/gcp-egress-guard/initialized ]; then
  echo "ERROR: egress guard state is missing while initialized sentinel exists; refusing to modify x-ui fail-closed." >&2
  exit 1
fi
if [ "$GUARD_STATE_TRIPPED" = "1" ]; then
  if [[ "$GUARD_MONTH" > "$NOW_MONTH" ]] || { [ "$GUARD_MONTH" = "$NOW_MONTH" ] && [ ! -f /etc/gcp-egress-guard.unlock ]; }; then
    echo "ERROR: egress guard is TRIPPED for state month $GUARD_MONTH (current $NOW_MONTH); refusing to modify x-ui before a valid-month unlock or cutoff end." >&2
    exit 1
  fi
fi

# The script creates a fixed 443/email inbound; refuse a normal rerun before
# changing credentials. --force-reset performs a backed-up, scoped replacement.
if [ -f /etc/x-ui/x-ui.db ] && [ "$FORCE_RESET" -eq 0 ]; then
  if ! python3 - /etc/x-ui/x-ui.db <<'PY'
import json
import sqlite3
import sys

try:
    conn = sqlite3.connect(f"file:{sys.argv[1]}?mode=ro", uri=True)
    tables = {
        row[0]
        for row in conn.execute(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name IN (?, ?)",
            ("inbounds", "client_traffics"),
        )
    }
    rows = []
    if "inbounds" in tables:
        rows = conn.execute("SELECT port, settings FROM inbounds").fetchall()
    duplicate_traffic = False
    if "client_traffics" in tables:
        columns = {row[1] for row in conn.execute("PRAGMA table_info(client_traffics)")}
        if "email" in columns:
            duplicate_traffic = conn.execute(
                "SELECT 1 FROM client_traffics WHERE email = ? LIMIT 1",
                ("shadowrocket-client",),
            ).fetchone() is not None
except Exception as exc:
    print(f"ERROR: cannot inspect existing 3X-UI database safely: {exc}", file=sys.stderr)
    raise SystemExit(2)

for port, settings in rows:
    duplicate_email = False
    try:
        clients = json.loads(settings or "{}").get("clients", [])
        duplicate_email = any(c.get("email") == "shadowrocket-client" for c in clients)
    except (TypeError, ValueError, AttributeError):
        pass
    if port == 443 or duplicate_email:
        print(
            "ERROR: existing 443 or shadowrocket-client inbound detected; rerun with "
            "--force-reset (backs up DB and replaces the matching inbound) or clean it manually.",
            file=sys.stderr,
        )
        raise SystemExit(1)
if duplicate_traffic:
    print(
        "ERROR: existing 443 or shadowrocket-client inbound detected; rerun with "
        "--force-reset (backs up DB and replaces the matching inbound) or clean it manually.",
        file=sys.stderr,
    )
    raise SystemExit(1)
PY
  then
    exit 1
  fi
fi

echo "=== [1/6] Download & verify 3X-UI ${XUI_VERSION} (${ARCH}) ===" >&2
curl -fL --retry 3 --connect-timeout 15 -o "${TMP_DIR}/${TAR_FILE}" "$TAR_URL"
(
  cd "$TMP_DIR"
  echo "${EXPECTED_SHA256}  ${TAR_FILE}" | sha256sum -c - >&2
)

echo "=== [2/6] Extract & install service ===" >&2
systemctl stop x-ui 2>/dev/null || true
if [ "$FORCE_RESET" -eq 1 ] && [ -f /etc/x-ui/x-ui.db ]; then
  DB_BACKUP="/etc/x-ui/x-ui.db.pre-force-reset.$(date -u +%Y%m%dT%H%M%SZ).$$"
  echo "WARNING: --force-reset is backing up and removing the matching 3X-UI inbound to $DB_BACKUP" >&2
  if ! (
    umask 077
    : > "$DB_BACKUP"
    python3 - /etc/x-ui/x-ui.db "$DB_BACKUP" <<'PY'
import json
import sqlite3
import sys

db_path, backup_path = sys.argv[1], sys.argv[2]
try:
    src = sqlite3.connect(db_path)
    src.execute("PRAGMA foreign_keys = ON")
    dst = sqlite3.connect(backup_path)
    try:
        src.backup(dst)
    finally:
        dst.close()
    tables = {
        row[0]
        for row in src.execute(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name IN (?, ?, ?, ?)",
            ("inbounds", "client_traffics", "client_inbounds", "clients"),
        )
    }
    rows = []
    if "inbounds" in tables:
        rows = src.execute("SELECT id, port, settings FROM inbounds").fetchall()
    remove = []
    for row_id, port, settings in rows:
        duplicate_email = False
        try:
            clients = json.loads(settings or "{}").get("clients", [])
            duplicate_email = any(c.get("email") == "shadowrocket-client" for c in clients)
        except (TypeError, ValueError, AttributeError):
            pass
        if port == 443 or duplicate_email:
            remove.append(row_id)

    with src:
        columns = {
            table: {row[1] for row in src.execute(f"PRAGMA table_info({table})")}
            for table in tables
        }
        remove_placeholders = ",".join("?" for _ in remove)
        client_ids = set()
        if (
            "client_inbounds" in tables
            and remove
            and {"client_id", "inbound_id"}.issubset(columns["client_inbounds"])
        ):
            client_ids = {
                row[0]
                for row in src.execute(
                    f"SELECT DISTINCT client_id FROM client_inbounds WHERE inbound_id IN ({remove_placeholders})",
                    remove,
                )
                if row[0] is not None
            }

        if "client_traffics" in tables:
            predicates = []
            params = []
            if "inbound_id" in columns["client_traffics"] and remove:
                predicates.append(f"inbound_id IN ({remove_placeholders})")
                params.extend(remove)
            if "email" in columns["client_traffics"]:
                predicates.append("email = ?")
                params.append("shadowrocket-client")
            if predicates:
                src.execute(
                    f"DELETE FROM client_traffics WHERE {' OR '.join(predicates)}",
                    params,
                )

        if "client_inbounds" in tables and "inbound_id" in columns["client_inbounds"] and remove:
            src.execute(
                f"DELETE FROM client_inbounds WHERE inbound_id IN ({remove_placeholders})",
                remove,
            )

        if "clients" in tables:
            predicates = []
            params = []
            if "email" in columns["clients"]:
                predicates.append("email = ?")
                params.append("shadowrocket-client")
            if client_ids and "id" in columns["clients"]:
                client_placeholders = ",".join("?" for _ in client_ids)
                client_predicate = f"id IN ({client_placeholders})"
                if "client_inbounds" in tables:
                    client_predicate += (
                        " AND NOT EXISTS (SELECT 1 FROM client_inbounds "
                        "WHERE client_inbounds.client_id = clients.id)"
                    )
                predicates.append(f"({client_predicate})")
                params.extend(sorted(client_ids))
            if predicates:
                src.execute(
                    f"DELETE FROM clients WHERE {' OR '.join(predicates)}",
                    params,
                )

        if remove:
            src.executemany("DELETE FROM inbounds WHERE id = ?", [(row_id,) for row_id in remove])
    src.close()
    print(f"Removed {len(remove)} matching inbound(s); backup saved to {backup_path}", file=sys.stderr)
except Exception as exc:
    print(f"ERROR: --force-reset database operation failed; existing DB was not replaced: {exc}", file=sys.stderr)
    raise SystemExit(2)
PY
  ); then
    systemctl start x-ui 2>/dev/null || true
    exit 1
  fi
  chmod 600 "$DB_BACKUP"
fi
rm -rf /usr/local/x-ui
tar zxf "${TMP_DIR}/${TAR_FILE}" -C /usr/local/

cd /usr/local/x-ui
XRAY_BIN="bin/xray-linux-${ARCH}"
if [ ! -f "$XRAY_BIN" ]; then
  echo "ERROR: expected binary $XRAY_BIN not found" >&2
  exit 1
fi
chmod +x x-ui x-ui.sh "$XRAY_BIN"
[ -f "bin/mtg-linux-${ARCH}" ] && chmod +x "bin/mtg-linux-${ARCH}" || true
install -m 755 x-ui.sh /usr/bin/x-ui
mkdir -p /etc/x-ui /var/log/x-ui
chmod 700 /etc/x-ui /var/log/x-ui

if [ -f x-ui.service.debian ]; then
  install -o root -g root -m 644 x-ui.service.debian /etc/systemd/system/x-ui.service
elif [ -f x-ui.service ]; then
  install -o root -g root -m 644 x-ui.service /etc/systemd/system/x-ui.service
else
  echo "ERROR: no systemd unit found in archive" >&2
  exit 1
fi

echo "=== [3/6] Configure panel strictly on 127.0.0.1:${PANEL_PORT} ===" >&2
PANEL_USER="admin$(openssl rand -hex 4)"
PANEL_PASS="$(openssl rand -base64 32 | tr -dc 'A-Za-z0-9' | head -c 20)"
PANEL_PATH="$(openssl rand -hex 8)"
RECOVERY_FILE="/root/.gcp-free-vps-kit-3xui-recovery"
API_TOKEN=""
write_recovery_credentials() {
  local recovery_tmp
  recovery_tmp="$(mktemp "${RECOVERY_FILE}.tmp.XXXXXX")"
  chmod 600 "$recovery_tmp"
  {
    printf 'PANEL_PORT=%s\n' "$PANEL_PORT"
    printf 'PANEL_USER=%s\n' "$PANEL_USER"
    printf 'PANEL_PASS=%s\n' "$PANEL_PASS"
    printf 'PANEL_PATH=%s\n' "$PANEL_PATH"
    printf 'API_TOKEN=%s\n' "$API_TOKEN"
  } > "$recovery_tmp"
  mv -f "$recovery_tmp" "$RECOVERY_FILE"
  chmod 600 "$RECOVERY_FILE"
}
write_recovery_credentials

# Limitation: 3X-UI CLI only accepts the password as an argv option. This runs
# briefly as local root and the password must never be echoed to logs/output.
./x-ui setting -username "$PANEL_USER" -password "$PANEL_PASS" -port "$PANEL_PORT" -webBasePath "$PANEL_PATH" >&2
./x-ui setting -listenIP "127.0.0.1" >&2
API_TOKEN_OUT="$(./x-ui setting -getApiToken)"
API_TOKEN="$(printf '%s\n' "$API_TOKEN_OUT" | awk '/^[[:space:]]*apiToken:/ {sub(/^[^:]*:[[:space:]]*/, ""); print; exit}' | tr -d '[:space:]')"
if [ -z "$API_TOKEN" ]; then
  echo "ERROR: failed to extract 3X-UI API token" >&2
  exit 1
fi

CURL_AUTH_CFG="${TMP_DIR}/curl_auth.cfg"
(
  umask 077
  printf 'header = "Authorization: Bearer %s"\n' "$API_TOKEN" > "$CURL_AUTH_CFG"
)
chmod 600 "$CURL_AUTH_CFG"
write_recovery_credentials

systemctl daemon-reload
systemctl enable x-ui >&2
systemctl start x-ui >&2

BASE_URL="http://127.0.0.1:${PANEL_PORT}/${PANEL_PATH}/panel/api"
API_READY=0
for _ in $(seq 1 20); do
  if curl -sf -K "$CURL_AUTH_CFG" "${BASE_URL}/inbounds/list" >/dev/null 2>&1; then
    API_READY=1
    break
  fi
  sleep 1
done
if [ "$API_READY" -ne 1 ]; then
  echo "ERROR: 3X-UI local API did not become ready on 127.0.0.1:${PANEL_PORT}" >&2
  exit 1
fi

echo "=== [4/6] Generate X25519 keys, UUID, ShortID & add VLESS+Reality inbound ===" >&2
X25519_OUT="$(./"${XRAY_BIN}" x25519)"
PRIV_KEY="$(printf '%s\n' "$X25519_OUT" | awk -F': ' '/^(PrivateKey|Private key):/ {print $2}' | tr -d '[:space:]')"
PUB_KEY="$(printf '%s\n' "$X25519_OUT" | awk -F': ' '/^(Password \(PublicKey\)|PublicKey|Public key):/ {print $2}' | tr -d '[:space:]')"
if [ -z "$PRIV_KEY" ] || [ -z "$PUB_KEY" ]; then
  echo "ERROR: failed to parse X25519 keys from ${XRAY_BIN} (expected PrivateKey/PublicKey format)" >&2
  exit 1
fi

UUID="$(cat /proc/sys/kernel/random/uuid)"
SHORT_ID="$(openssl rand -hex 4)"
SUB_ID="$(openssl rand -hex 8)"

# 3X-UI's monthly trafficReset quota counts client up+down as a secondary
# soft limit/display. The authoritative 200 GiB hard cap remains
# gcp-egress-guard.sh, which counts NIC tx_bytes including protocol overhead.
PAYLOAD="$(
  NODE_REMARK="$NODE_REMARK" \
  UUID="$UUID" \
  PRIV_KEY="$PRIV_KEY" \
  PUB_KEY="$PUB_KEY" \
  SHORT_ID="$SHORT_ID" \
  SUB_ID="$SUB_ID" \
  REALITY_SNI="$REALITY_SNI" \
  LIMIT_BYTES="$LIMIT_BYTES" \
  jq -n '{
    enable: true,
    remark: env.NODE_REMARK,
    listen: "",
    port: 443,
    protocol: "vless",
    expiryTime: 0,
    total: (env.LIMIT_BYTES | tonumber),
    trafficReset: "monthly",
    settings: {
      clients: [
        {
          id: env.UUID,
          flow: "xtls-rprx-vision",
          email: "shadowrocket-client",
          limitIp: 0,
          totalGB: (env.LIMIT_BYTES | tonumber),
          expiryTime: 0,
          enable: true,
          tgId: 0,
          subId: env.SUB_ID,
          comment: "Personal Client",
          reset: 0
        }
      ],
      decryption: "none",
      fallbacks: []
    },
    streamSettings: {
      network: "tcp",
      security: "reality",
      externalProxy: [],
      realitySettings: {
        show: false,
        xver: 0,
        target: (env.REALITY_SNI + ":443"),
        dest: (env.REALITY_SNI + ":443"),
        serverNames: [env.REALITY_SNI],
        privateKey: env.PRIV_KEY,
        minClientVer: "",
        maxClientVer: "",
        maxTimediff: 0,
        shortIds: [env.SHORT_ID],
        settings: {
          publicKey: env.PUB_KEY,
          fingerprint: "chrome",
          serverName: "",
          spiderX: "/"
        }
      },
      tcpSettings: {
        acceptProxyProtocol: false,
        header: { type: "none" }
      },
      sockopt: {
        tcpKeepAliveIdle: 60,
        tcpKeepAliveInterval: 15
      }
    },
    sniffing: {
      enabled: true,
      destOverride: ["http", "tls", "quic", "fakedns"],
      metadataOnly: false,
      routeOnly: false
    }
  }'
)"

ADD_RESP="$(printf '%s' "$PAYLOAD" | curl -sS -K "$CURL_AUTH_CFG" -X POST "${BASE_URL}/inbounds/add" \
  -H "Content-Type: application/json" \
  -d @-)"
if ! printf '%s' "$ADD_RESP" | jq -e '.success == true' >/dev/null 2>&1; then
  echo "ERROR: failed to create VLESS inbound (API rejected payload or returned invalid JSON)" >&2
  exit 1
fi

echo "=== [5/6] Disable default Sub Server (port 2096) & persist config ===" >&2
SETTINGS_RESP="$(curl -fsS -K "$CURL_AUTH_CFG" -X POST "${BASE_URL}/setting/all")"
if ! printf '%s' "$SETTINGS_RESP" | jq -e '.success == true and (.obj | type == "object")' >/dev/null 2>&1; then
  echo "ERROR: setting/all did not return a successful object" >&2
  exit 1
fi
ALL_SET="$(printf '%s' "$SETTINGS_RESP" | jq -c '.obj')"
NEW_SET="$(printf '%s' "$ALL_SET" | jq -c '.subEnable = false | .subListen = "127.0.0.1"')"
SET_RESP="$(printf '%s' "$NEW_SET" | curl -sS -K "$CURL_AUTH_CFG" -X POST "${BASE_URL}/setting/update" \
  -H "Content-Type: application/json" \
  -d @-)"
if ! printf '%s' "$SET_RESP" | jq -e '.success == true' >/dev/null 2>&1; then
  echo "ERROR: failed to disable sub server (API rejected update or returned invalid JSON)" >&2
  exit 1
fi

systemctl restart x-ui

SERVICE_READY=0
for _ in $(seq 1 20); do
  if systemctl is-active --quiet x-ui && curl -sf -K "$CURL_AUTH_CFG" "${BASE_URL}/inbounds/list" >/dev/null 2>&1; then
    SERVICE_READY=1
    break
  fi
  sleep 1
done
if [ "$SERVICE_READY" -ne 1 ]; then
  echo "ERROR: x-ui or its local API did not become ready within 20s after restart" >&2
  exit 1
fi

echo "=== [6/6] Verify ports (443 open, ${PANEL_PORT} loopback only, 2096 closed) ===" >&2
PORT_INFO="$(ss -tulpn)"
printf '%s\n' "$PORT_INFO" | awk -v p="$PANEL_PORT" '$5 ~ (":" p "$") || $5 ~ /:443$/' >&2 || true
if ! printf '%s\n' "$PORT_INFO" | awk '
  $5 ~ /:443$/ {
    if ($5 !~ /^127\.0\.0\.1:/ && $5 !~ /^\[::1\]:/) found=1
  }
  END { exit(found ? 0 : 1) }
'; then
  echo "ERROR: Xray port 443 is not listening on a public/non-loopback address" >&2
  exit 1
fi
if printf '%s\n' "$PORT_INFO" | awk -v p="$PANEL_PORT" '
  $5 ~ (":" p "$") {
    if ($5 !~ /^127\.0\.0\.1:/ && $5 !~ /^\[::1\]:/) bad=1
    good=1
  }
  END { exit((good && !bad) ? 0 : 1) }
'; then
  :
else
  echo "ERROR: panel port ${PANEL_PORT} must listen strictly on loopback (127.0.0.1/[::1])" >&2
  exit 1
fi
if printf '%s\n' "$PORT_INFO" | awk '$5 ~ /:2096$/ { found=1 } END { exit(found ? 0 : 1) }'; then
  echo "ERROR: port 2096 is still open" >&2
  exit 1
fi

echo "===RESULT_JSON_BEGIN==="
PANEL_PORT="$PANEL_PORT" \
PANEL_PATH="$PANEL_PATH" \
PANEL_USER="$PANEL_USER" \
PANEL_PASS="$PANEL_PASS" \
API_TOKEN="$API_TOKEN" \
UUID="$UUID" \
PUB_KEY="$PUB_KEY" \
SHORT_ID="$SHORT_ID" \
REALITY_SNI="$REALITY_SNI" \
NODE_REMARK="$NODE_REMARK" \
jq -n '{
  panel_port: env.PANEL_PORT,
  panel_path: env.PANEL_PATH,
  panel_user: env.PANEL_USER,
  panel_pass: env.PANEL_PASS,
  api_token: env.API_TOKEN,
  uuid: env.UUID,
  public_key: env.PUB_KEY,
  short_id: env.SHORT_ID,
  reality_sni: env.REALITY_SNI,
  node_remark: env.NODE_REMARK
}'
echo "===RESULT_JSON_END==="
echo "Recovery credentials kept root-only at $RECOVERY_FILE; deploy.sh removes this after saving local credentials." >&2

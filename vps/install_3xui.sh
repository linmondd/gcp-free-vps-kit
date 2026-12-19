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
trap 'rm -rf "$TMP_DIR"' EXIT

echo "=== [1/6] Download & verify 3X-UI ${XUI_VERSION} (${ARCH}) ===" >&2
curl -fL --retry 3 --connect-timeout 15 -o "${TMP_DIR}/${TAR_FILE}" "$TAR_URL"
(
  cd "$TMP_DIR"
  echo "${EXPECTED_SHA256}  ${TAR_FILE}" | sha256sum -c - >&2
)

echo "=== [2/6] Extract & install service ===" >&2
systemctl stop x-ui 2>/dev/null || true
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

./x-ui setting -username "$PANEL_USER" -password "$PANEL_PASS" -port "$PANEL_PORT" -webBasePath "$PANEL_PATH" >&2
./x-ui setting -listenIP "127.0.0.1" >&2
API_TOKEN_OUT="$(./x-ui setting -getApiToken)"
API_TOKEN="$(printf '%s\n' "$API_TOKEN_OUT" | awk -F': ' '/apiToken:/ {print $2}' | tr -d '[:space:]')"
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

systemctl daemon-reload
systemctl enable --now x-ui >&2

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
          tgId: "",
          subId: env.SUB_ID,
          comment: "Personal Client",
          reset: 30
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
if [ "$(printf '%s' "$ADD_RESP" | jq -r '.success // false')" != "true" ]; then
  echo "ERROR: failed to create VLESS inbound" >&2
  exit 1
fi

echo "=== [5/6] Disable default Sub Server (port 2096) & persist config ===" >&2
ALL_SET="$(curl -sS -K "$CURL_AUTH_CFG" -X POST "${BASE_URL}/setting/all" | jq '.obj')"
NEW_SET="$(printf '%s' "$ALL_SET" | jq '.subEnable = false | .subListen = "127.0.0.1"')"
SET_RESP="$(printf '%s' "$NEW_SET" | curl -sS -K "$CURL_AUTH_CFG" -X POST "${BASE_URL}/setting/update" \
  -H "Content-Type: application/json" \
  -d @-)"
if [ "$(printf '%s' "$SET_RESP" | jq -r '.success // false')" != "true" ]; then
  echo "ERROR: failed to disable sub server" >&2
  exit 1
fi

systemctl restart x-ui
sleep 2
systemctl is-active --quiet x-ui

echo "=== [6/6] Verify ports (443 open, ${PANEL_PORT} loopback only, 2096 closed) ===" >&2
PORT_INFO="$(ss -tulpn)"
printf '%s\n' "$PORT_INFO" | grep -E ":443\b|:${PANEL_PORT}\b" >&2 || true
if ! printf '%s\n' "$PORT_INFO" | grep -qE ':443\b'; then
  echo "ERROR: Xray port 443 is not listening" >&2
  exit 1
fi
if ! printf '%s\n' "$PORT_INFO" | grep -qE "127\.0\.0\.1:${PANEL_PORT}\b" || printf '%s\n' "$PORT_INFO" | grep -qE "(0\.0\.0\.0|\[::\]):${PANEL_PORT}\b"; then
  echo "ERROR: panel port ${PANEL_PORT} must listen strictly on 127.0.0.1" >&2
  exit 1
fi
if printf '%s\n' "$PORT_INFO" | grep -qE ':2096\b'; then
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

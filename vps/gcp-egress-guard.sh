#!/usr/bin/env bash
set -euo pipefail

ENV_WARN_BYTES="${WARN_BYTES:-}"
ENV_LIMIT_BYTES="${LIMIT_BYTES:-}"
DRY_RUN="${DRY_RUN:-0}"

CONF_FILE="/etc/gcp-egress-guard.conf"
WARN_BYTES="204010946560"   # 190 GiB
LIMIT_BYTES="214748364800"  # 200 GiB
STATE_FILE="/var/lib/gcp-egress-guard/state"
SENTINEL_FILE="/var/lib/gcp-egress-guard/initialized"
LOCK_FILE="/run/gcp-egress-guard.lock"
UNLOCK_FLAG="/etc/gcp-egress-guard.unlock"

# Strictly parse whitelist config keys without sourcing arbitrary shell code
if [ -f "$CONF_FILE" ]; then
  if [ "$(stat -c '%u:%g' "$CONF_FILE")" != "0:0" ]; then
    echo "ERROR: $CONF_FILE must be owned by root:root" >&2
    exit 1
  fi
  while IFS='=' read -r ck cv || [ -n "${ck:-}" ]; do
    ck="$(printf '%s' "$ck" | tr -d '[:space:]')"
    [ -z "$ck" ] && continue
    case "$ck" in \#*) continue ;; esac
    cv="${cv%%#*}"
    cv="$(printf '%s' "$cv" | tr -d '[:space:]"'\''')"
    case "$ck" in
      WARN_BYTES)    WARN_BYTES="$cv" ;;
      LIMIT_BYTES)   LIMIT_BYTES="$cv" ;;
      STATE_FILE)    STATE_FILE="$cv" ;;
      SENTINEL_FILE) SENTINEL_FILE="$cv" ;;
      LOCK_FILE)     LOCK_FILE="$cv" ;;
      UNLOCK_FLAG)   UNLOCK_FLAG="$cv" ;;
    esac
  done < "$CONF_FILE"
fi

[ -n "$ENV_WARN_BYTES" ] && WARN_BYTES="$ENV_WARN_BYTES"
[ -n "$ENV_LIMIT_BYTES" ] && LIMIT_BYTES="$ENV_LIMIT_BYTES"

is_uint() {
  [[ "${1:-}" =~ ^(0|[1-9][0-9]{0,17})$ ]]
}

if ! is_uint "$WARN_BYTES" || [ "$WARN_BYTES" -le 0 ]; then
  echo "ERROR: invalid WARN_BYTES='$WARN_BYTES'" >&2
  exit 1
fi
if ! is_uint "$LIMIT_BYTES" || [ "$LIMIT_BYTES" -le 0 ]; then
  echo "ERROR: invalid LIMIT_BYTES='$LIMIT_BYTES'" >&2
  exit 1
fi
if [ "$WARN_BYTES" -gt "$LIMIT_BYTES" ]; then
  echo "ERROR: WARN_BYTES ($WARN_BYTES) cannot exceed LIMIT_BYTES ($LIMIT_BYTES)" >&2
  exit 1
fi

BOOT_MODE=0
if [ "${1:-}" = "--boot" ]; then
  BOOT_MODE=1
fi

mkdir -p "$(dirname "$STATE_FILE")" "$(dirname "$LOCK_FILE")"

exec 9>"$LOCK_FILE"
if ! flock -w 10 9; then
  echo "ERROR: failed to acquire lock $LOCK_FILE" >&2
  exit 1
fi

NOW_MONTH="$(date -u +%Y-%m)"
NOW_BOOT="$(cat /proc/sys/kernel/random/boot_id)"

detect_iface() {
  local dev
  dev="$(ip -o route show to default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')"
  if [ -n "$dev" ] && [ -r "/sys/class/net/$dev/statistics/tx_bytes" ]; then
    printf '%s\n' "$dev"
    return 0
  fi
  for p in /sys/class/net/*/statistics/tx_bytes; do
    [ -r "$p" ] || continue
    dev="$(basename "$(dirname "$(dirname "$p")")")"
    case "$dev" in
      lo|docker*|veth*|br-*|tun*|tap*) continue ;;
      *) printf '%s\n' "$dev"; return 0 ;;
    esac
  done
  return 1
}

read_state() {
  S_MONTH="" S_BOOT="" S_LAST_RAW="" S_USED="" S_WARNED="0" S_TRIPPED=""
  if [ ! -f "$STATE_FILE" ]; then
    if [ -f "$SENTINEL_FILE" ]; then
      return 2
    fi
    return 1
  fi
  while IFS='=' read -r k v || [ -n "${k:-}" ]; do
    case "$k" in
      MONTH_UTC)  S_MONTH="$v" ;;
      BOOT_ID)    S_BOOT="$v" ;;
      LAST_RAW)   S_LAST_RAW="$v" ;;
      USED_BYTES) S_USED="$v" ;;
      WARNED)     S_WARNED="$v" ;;
      TRIPPED)    S_TRIPPED="$v" ;;
    esac
  done < "$STATE_FILE"

  [[ "$S_MONTH" =~ ^[0-9]{4}-[0-9]{2}$ ]] || return 2
  is_uint "$S_LAST_RAW" || return 2
  is_uint "$S_USED" || return 2
  [[ "$S_WARNED" =~ ^[01]$ ]] || return 2
  [[ "$S_TRIPPED" =~ ^[01]$ ]] || return 2
  [ -n "$S_BOOT" ] || return 2
  return 0
}

write_state_atomic() {
  [ "$DRY_RUN" = "1" ] && return 0
  local m="$1" b="$2" lr="$3" u="$4" wr="$5" tr="$6"
  local tmp
  tmp="$(mktemp "${STATE_FILE}.tmp.XXXXXX")"
  chmod 600 "$tmp"
  {
    printf 'MONTH_UTC=%s\n' "$m"
    printf 'BOOT_ID=%s\n' "$b"
    printf 'LAST_RAW=%s\n' "$lr"
    printf 'USED_BYTES=%s\n' "$u"
    printf 'WARNED=%s\n' "$wr"
    printf 'TRIPPED=%s\n' "$tr"
  } > "$tmp"
  sync "$tmp" 2>/dev/null || true
  mv -f "$tmp" "$STATE_FILE"
  [ -f "$SENTINEL_FILE" ] || { : > "$SENTINEL_FILE" && chmod 600 "$SENTINEL_FILE"; }
}

enforce_proxy_block() {
  [ "$DRY_RUN" = "1" ] && return 0
  systemctl stop x-ui >/dev/null 2>&1 || true
  if command -v nft >/dev/null 2>&1; then
    nft -f - <<'NFT'
table inet gcp_egress_guard
delete table inet gcp_egress_guard
table inet gcp_egress_guard {
  chain input {
    type filter hook input priority -10; policy accept;
    tcp dport 443 drop
    udp dport 443 drop
  }
  chain output {
    type filter hook output priority -10; policy accept;
    tcp sport 443 drop
    udp sport 443 drop
  }
}
NFT
  fi
}

clear_proxy_block() {
  [ "$DRY_RUN" = "1" ] && return 0
  if command -v nft >/dev/null 2>&1 && nft list table inet gcp_egress_guard >/dev/null 2>&1; then
    nft delete table inet gcp_egress_guard >/dev/null 2>&1 || true
  fi
}

trigger_trip() {
  local used="$1"
  local reason="$2"
  logger -t gcp-egress-guard -p user.crit "TRIPPED ($reason): used_bytes=$used limit_bytes=$LIMIT_BYTES dry_run=$DRY_RUN"
  if [ "$DRY_RUN" = "1" ]; then
    echo "[DRY_RUN] TRIPPED ($reason): used_bytes=$used limit_bytes=$LIMIT_BYTES — would stop x-ui and block port 443 (VM stays up)"
    return 0
  fi
  enforce_proxy_block
  return 0
}

STATE_RC=0
read_state || STATE_RC=$?

if [ "$STATE_RC" -eq 2 ]; then
  logger -t gcp-egress-guard -p user.crit "State file $STATE_FILE missing/corrupted! Blocking proxy fail-closed."
  if [ "$DRY_RUN" = "1" ]; then
    echo "[DRY_RUN] Corrupted/missing state detected — would block proxy fail-closed"
    exit 1
  fi
  enforce_proxy_block
  exit 1
fi

if [ "$BOOT_MODE" -eq 1 ]; then
  if [ "$STATE_RC" -eq 0 ] && [ "$S_MONTH" = "$NOW_MONTH" ] && [ "$S_TRIPPED" = "1" ]; then
    if [ -f "$UNLOCK_FLAG" ]; then
      logger -t gcp-egress-guard "Unlock flag $UNLOCK_FLAG present; allowing proxy start for $NOW_MONTH"
      clear_proxy_block
      exit 0
    fi
    trigger_trip "$S_USED" "already-tripped-this-month"
    exit 1
  fi
  if [ "$STATE_RC" -eq 0 ] && [ "$S_MONTH" != "$NOW_MONTH" ]; then
    [ "$DRY_RUN" = "1" ] || rm -f "$UNLOCK_FLAG"
    clear_proxy_block
    write_state_atomic "$NOW_MONTH" "$NOW_BOOT" "0" "0" "0" "0"
  fi
  exit 0
fi

IFACE="$(detect_iface)" || {
  echo "ERROR: cannot detect external network interface" >&2
  exit 1
}
RAW="$(cat "/sys/class/net/$IFACE/statistics/tx_bytes")"
is_uint "$RAW" || {
  echo "ERROR: invalid tx_bytes '$RAW' on $IFACE" >&2
  exit 1
}

NEED_RESTORE=0
if [ "$STATE_RC" -eq 1 ]; then
  [ "$DRY_RUN" = "1" ] || rm -f "$UNLOCK_FLAG"
  USED_BYTES=0
  WARNED=0
  TRIPPED=0
  LAST_RAW="$RAW"
elif [ "$S_MONTH" != "$NOW_MONTH" ]; then
  [ "$DRY_RUN" = "1" ] || rm -f "$UNLOCK_FLAG"
  if [ "$S_BOOT" = "$NOW_BOOT" ] && [ "$RAW" -ge "$S_LAST_RAW" ]; then
    USED_BYTES=$((RAW - S_LAST_RAW))
  else
    USED_BYTES=0
  fi
  WARNED=0
  TRIPPED=0
  LAST_RAW="$RAW"
  [ "$S_TRIPPED" = "1" ] && NEED_RESTORE=1
else
  if [ "$S_BOOT" = "$NOW_BOOT" ] && [ "$RAW" -ge "$S_LAST_RAW" ]; then
    DELTA=$((RAW - S_LAST_RAW))
  else
    DELTA="$RAW"
  fi
  USED_BYTES=$((S_USED + DELTA))
  WARNED="$S_WARNED"
  TRIPPED="$S_TRIPPED"
  LAST_RAW="$RAW"
fi

# Layer 2: 200 GiB Proxy Cutoff (keep VM & IAP alive)
if [ "$USED_BYTES" -ge "$LIMIT_BYTES" ] || [ "$TRIPPED" = "1" ]; then
  if [ -f "$UNLOCK_FLAG" ] && [ "$S_MONTH" = "$NOW_MONTH" ]; then
    clear_proxy_block
    write_state_atomic "$NOW_MONTH" "$NOW_BOOT" "$LAST_RAW" "$USED_BYTES" "1" "$TRIPPED"
    exit 0
  fi
  write_state_atomic "$NOW_MONTH" "$NOW_BOOT" "$LAST_RAW" "$USED_BYTES" "1" "1"
  trigger_trip "$USED_BYTES" "proxy-cutoff"
  exit 0
fi

# Auto-restore on new UTC month if previous month was tripped
if [ "$NEED_RESTORE" -eq 1 ] && [ "$DRY_RUN" != "1" ]; then
  clear_proxy_block
  systemctl start x-ui >/dev/null 2>&1 || true
  logger -t gcp-egress-guard "New UTC month $NOW_MONTH: auto-restored x-ui proxy service"
fi

# Layer 1: 190 GiB Warning only (keep proxy running)
if [ "$USED_BYTES" -ge "$WARN_BYTES" ]; then
  if [ "$DRY_RUN" = "1" ]; then
    echo "[DRY_RUN] WARN: used_bytes=$USED_BYTES warn_bytes=$WARN_BYTES limit_bytes=$LIMIT_BYTES — proxy stays running"
    exit 0
  fi
  if [ "$WARNED" != "1" ]; then
    logger -t gcp-egress-guard -p user.warning "WARN: used_bytes=$USED_BYTES reached warn_bytes=$WARN_BYTES (cutoff at $LIMIT_BYTES)"
  fi
  write_state_atomic "$NOW_MONTH" "$NOW_BOOT" "$LAST_RAW" "$USED_BYTES" "1" "0"
  exit 0
fi

write_state_atomic "$NOW_MONTH" "$NOW_BOOT" "$LAST_RAW" "$USED_BYTES" "0" "0"

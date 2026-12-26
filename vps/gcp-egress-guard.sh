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
DAILY_CHECKPOINTS_FILE="/var/lib/gcp-egress-guard/daily_checkpoints"
CALIBRATION_FILE="/var/lib/gcp-egress-guard/calibration"
USAGE_HISTORY_FILE=""
LOCK_FILE="/run/gcp-egress-guard.lock"
UNLOCK_FLAG="/etc/gcp-egress-guard.unlock"
# Google Cloud billing months roll over at midnight US Pacific Time, NOT UTC.
# A POSIX TZ string encodes the DST rules, so this works without tzdata.
BILLING_TZ="PST8PDT,M3.2.0,M11.1.0"
CALIBRATION_MODE="display"
CALIBRATION_MAX_EXEMPT_RATIO="0.15"

# Strictly parse whitelist config keys without sourcing arbitrary shell code.
# Reject symlinks and files writable by group/other: this file is read by root.
if [ -e "$CONF_FILE" ] || [ -L "$CONF_FILE" ]; then
  if [ -L "$CONF_FILE" ] || [ ! -f "$CONF_FILE" ]; then
    echo "ERROR: $CONF_FILE must be a regular file, not a symlink" >&2
    exit 1
  fi
  CONF_META="$(stat -c '%u:%g:%a' "$CONF_FILE")"
  CONF_OWNER="${CONF_META%:*}"
  CONF_MODE="${CONF_META##*:}"
  if [ "$CONF_OWNER" != "0:0" ]; then
    echo "ERROR: $CONF_FILE must be owned by root:root" >&2
    exit 1
  fi
  if ! [[ "$CONF_MODE" =~ ^[0-7]{3,4}$ ]] || [ "$((8#$CONF_MODE & 8#022))" -ne 0 ]; then
    echo "ERROR: $CONF_FILE must not be writable by group or other users" >&2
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
      STATE_FILE)                  STATE_FILE="$cv" ;;
      SENTINEL_FILE)               SENTINEL_FILE="$cv" ;;
      DAILY_CHECKPOINTS_FILE)      [ -n "$cv" ] && DAILY_CHECKPOINTS_FILE="$cv" ;;
      CALIBRATION_FILE)            [ -n "$cv" ] && CALIBRATION_FILE="$cv" ;;
      USAGE_HISTORY_FILE)          [ -n "$cv" ] && USAGE_HISTORY_FILE="$cv" ;;
      LOCK_FILE)                   LOCK_FILE="$cv" ;;
      UNLOCK_FLAG)                 UNLOCK_FLAG="$cv" ;;
      BILLING_TZ)                  [ -n "$cv" ] && BILLING_TZ="$cv" ;;
      CALIBRATION_MODE)            [ -n "$cv" ] && CALIBRATION_MODE="$cv" ;;
      CALIBRATION_MAX_EXEMPT_RATIO) [ -n "$cv" ] && CALIBRATION_MAX_EXEMPT_RATIO="$cv" ;;
    esac
  done < "$CONF_FILE"
fi

[ -n "$ENV_WARN_BYTES" ] && WARN_BYTES="$ENV_WARN_BYTES"
[ -n "$ENV_LIMIT_BYTES" ] && LIMIT_BYTES="$ENV_LIMIT_BYTES"
[ -n "$USAGE_HISTORY_FILE" ] || USAGE_HISTORY_FILE="$(dirname "$STATE_FILE")/usage_history"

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

# Parse decimal ratio (e.g. 0.15) into basis points (0..10000), hard-clamped <= 2500 (25%).
ratio_to_bps() {
  local raw="${1:-0.15}"
  local whole frac bps
  if [[ "$raw" =~ ^([0-9]+)$ ]]; then
    whole="$raw"
    frac="0000"
  elif [[ "$raw" =~ ^([0-9]+)\.([0-9]+)$ ]]; then
    whole="${BASH_REMATCH[1]}"
    frac="${BASH_REMATCH[2]}0000"
    frac="${frac:0:4}"
  else
    printf '1500\n'
    return 0
  fi
  if [ "$((10#$whole))" -ge 1 ]; then
    bps=10000
  else
    bps=$((10#$frac))
  fi
  if [ "$bps" -gt 2500 ]; then
    bps=2500
  elif [ "$bps" -lt 0 ]; then
    bps=0
  fi
  printf '%s\n' "$bps"
}

MAX_EXEMPT_BPS="$(ratio_to_bps "$CALIBRATION_MAX_EXEMPT_RATIO")"
MAX_EXEMPT_BYTES=$(( (LIMIT_BYTES / 10000) * MAX_EXEMPT_BPS + ((LIMIT_BYTES % 10000) * MAX_EXEMPT_BPS) / 10000 ))

BOOT_MODE=0
if [ "${1:-}" = "--boot" ]; then
  BOOT_MODE=1
elif [ "$#" -gt 0 ]; then
  echo "ERROR: unknown argument '$1' (expected --boot or no arguments)" >&2
  exit 1
fi

mkdir -p "$(dirname "$STATE_FILE")" "$(dirname "$LOCK_FILE")"

exec 9>"$LOCK_FILE"
if ! flock -w 10 9; then
  echo "ERROR: failed to acquire lock $LOCK_FILE" >&2
  exit 1
fi

NOW_MONTH="$(TZ="$BILLING_TZ" date +%Y-%m)"
NOW_DATE="$(TZ="$BILLING_TZ" date +%Y-%m-%d)"
NOW_HOUR_UTC="$(date -u +%Y-%m-%dT%H)"
NOW_DAY_UTC="$(date -u +%Y-%m-%d)"
NOW_EPOCH="$(date +%s)"
NOW_BOOT="$(cat /proc/sys/kernel/random/boot_id)"

is_excluded_iface() {
  case "$1" in
    lo|wg*|tailscale*|ppp*|tun*|tap*|docker*|veth*|br-*) return 0 ;;
    *) return 1 ;;
  esac
}

detect_iface() {
  local dev candidates
  candidates="$(ip -o route show to default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1)}}' || true)"
  for dev in $candidates; do
    is_excluded_iface "$dev" && continue
    if [ -r "/sys/class/net/$dev/statistics/tx_bytes" ]; then
      printf '%s\n' "$dev"
      return 0
    fi
  done
  for p in /sys/class/net/*/statistics/tx_bytes; do
    [ -r "$p" ] || continue
    dev="$(basename "$(dirname "$(dirname "$p")")")"
    if ! is_excluded_iface "$dev"; then
      printf '%s\n' "$dev"
      return 0
    fi
  done
  return 1
}

read_state() {
  S_MONTH="" S_BOOT="" S_LAST_RAW="" S_USED="" S_WARNED="0" S_TRIPPED=""
  S_IFACE="" S_RESTORE_PENDING="0"
  LEGACY_MONTH=0
  if [ ! -f "$STATE_FILE" ]; then
    if [ -f "$SENTINEL_FILE" ]; then
      return 2
    fi
    return 1
  fi
  while IFS='=' read -r k v || [ -n "${k:-}" ]; do
    case "$k" in
      MONTH_UTC)       S_MONTH="$v"; LEGACY_MONTH=1 ;;
      MONTH_PT)        S_MONTH="$v"; LEGACY_MONTH=0 ;;
      BOOT_ID)         S_BOOT="$v" ;;
      LAST_RAW)        S_LAST_RAW="$v" ;;
      USED_BYTES)      S_USED="$v" ;;
      WARNED)          S_WARNED="$v" ;;
      TRIPPED)         S_TRIPPED="$v" ;;
      IFACE)           S_IFACE="$v" ;;
      RESTORE_PENDING) S_RESTORE_PENDING="$v" ;;
    esac
  done < "$STATE_FILE"

  [[ "$S_MONTH" =~ ^[0-9]{4}-[0-9]{2}$ ]] || return 2
  is_uint "$S_LAST_RAW" || return 2
  is_uint "$S_USED" || return 2
  [[ "$S_WARNED" =~ ^[01]$ ]] || return 2
  [[ "$S_TRIPPED" =~ ^[01]$ ]] || return 2
  [[ "$S_RESTORE_PENDING" =~ ^[01]$ ]] || return 2
  [[ -z "$S_IFACE" || "$S_IFACE" =~ ^[A-Za-z0-9_.-]+$ ]] || return 2
  [ -n "$S_BOOT" ] || return 2
  # Legacy states counted UTC months. During the overlap window (PT still on
  # the old month while UTC has already rolled over) the stored UTC month looks
  # like "the future" under Pacific billing time. Clamp it to the current
  # billing month instead: that keeps USED/TRIPPED intact and lets the normal
  # PT rollover restore on time, rather than staying tripped an extra month.
  if [ "$LEGACY_MONTH" = "1" ] && [[ "$S_MONTH" > "$NOW_MONTH" ]]; then
    S_MONTH="$NOW_MONTH"
  fi
  return 0
}

write_state_atomic() {
  [ "$DRY_RUN" = "1" ] && return 0
  local m="$1" b="$2" lr="$3" u="$4" wr="$5" tr="$6"
  local iface="${7:-}" restore_pending="${8:-0}"
  local tmp
  tmp="$(mktemp "${STATE_FILE}.tmp.XXXXXX")"
  chmod 600 "$tmp"
  {
    printf 'MONTH_PT=%s\n' "$m"
    printf 'BOOT_ID=%s\n' "$b"
    printf 'LAST_RAW=%s\n' "$lr"
    printf 'USED_BYTES=%s\n' "$u"
    printf 'WARNED=%s\n' "$wr"
    printf 'TRIPPED=%s\n' "$tr"
    printf 'IFACE=%s\n' "$iface"
    printf 'RESTORE_PENDING=%s\n' "$restore_pending"
  } > "$tmp"
  sync "$tmp" 2>/dev/null || true
  mv -f "$tmp" "$STATE_FILE"
  [ -f "$SENTINEL_FILE" ] || { : > "$SENTINEL_FILE" && chmod 600 "$SENTINEL_FILE"; }
}

update_daily_checkpoints_atomic() {
  [ "$DRY_RUN" = "1" ] && return 0
  local m="$1" used="$2" d="$3" ep="$4"
  case "$d" in
    "${m}-"*) ;;
    *) return 0 ;;
  esac
  is_uint "$used" || return 0
  is_uint "$ep" || return 0
  mkdir -p "$(dirname "$DAILY_CHECKPOINTS_FILE")"
  local cp_month="" already_recorded=0 line ck cv
  local kept=""
  if [ -f "$DAILY_CHECKPOINTS_FILE" ] && [ ! -L "$DAILY_CHECKPOINTS_FILE" ]; then
    while IFS='=' read -r ck cv || [ -n "${ck:-}" ]; do
      [ -z "${ck:-}" ] && continue
      if [ "$ck" = "MONTH_PT" ]; then
        cp_month="$cv"
      elif [[ "$ck" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] && [[ "$ck" == "${m}-"* ]]; then
        if [ "$ck" = "$d" ]; then
          already_recorded=1
        fi
        kept="${kept}${ck}=${cv}"$'\n'
      fi
    done < "$DAILY_CHECKPOINTS_FILE"
  fi
  if [ "$cp_month" = "$m" ] && [ "$already_recorded" -eq 1 ]; then
    return 0
  fi
  local tmp
  tmp="$(mktemp "${DAILY_CHECKPOINTS_FILE}.tmp.XXXXXX")"
  chmod 600 "$tmp"
  {
    printf 'MONTH_PT=%s\n' "$m"
    if [ "$cp_month" = "$m" ] && [ -n "$kept" ]; then
      printf '%s' "$kept"
    fi
    printf '%s=%s:%s\n' "$d" "$used" "$ep"
  } > "$tmp"
  sync "$tmp" 2>/dev/null || true
  mv -f "$tmp" "$DAILY_CHECKPOINTS_FILE"
}

update_usage_history_atomic() {
  [ "$DRY_RUN" = "1" ] && return 0
  local hour_key="$1" day_key="$2" delta="$3"
  is_uint "$delta" || return 0
  [ -L "$USAGE_HISTORY_FILE" ] && return 0
  if [ -e "$USAGE_HISTORY_FILE" ] && [ ! -f "$USAGE_HISTORY_FILE" ]; then
    return 0
  fi
  if [ "$delta" = "0" ] && [ -f "$USAGE_HISTORY_FILE" ]; then
    if grep -q "^H:${hour_key}=" "$USAGE_HISTORY_FILE" 2>/dev/null && \
       grep -q "^D:${day_key}=" "$USAGE_HISTORY_FILE" 2>/dev/null; then
      return 0
    fi
  fi
  mkdir -p "$(dirname "$USAGE_HISTORY_FILE")" 2>/dev/null || return 0
  local raw_tmp out_tmp
  raw_tmp="$(mktemp "${USAGE_HISTORY_FILE}.raw.XXXXXX" 2>/dev/null)" || return 0
  out_tmp="$(mktemp "${USAGE_HISTORY_FILE}.tmp.XXXXXX" 2>/dev/null)" || { rm -f "$raw_tmp"; return 0; }
  chmod 600 "$raw_tmp" "$out_tmp"
  if [ -f "$USAGE_HISTORY_FILE" ]; then
    awk -F'=' -v hk="H:${hour_key}" -v dk="D:${day_key}" -v d="$delta" '
      BEGIN { h_found=0; d_found=0 }
      NF==2 && ($1 ~ /^H:[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]$/ || $1 ~ /^D:[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/) && $2 ~ /^(0|[1-9][0-9]*)$/ {
        vals[$1] += ($2 + 0)
      }
      END {
        vals[hk] += (d + 0)
        vals[dk] += (d + 0)
        for (k in vals) {
          printf "%s=%.0f\n", k, vals[k]
        }
      }
    ' "$USAGE_HISTORY_FILE" > "$raw_tmp" 2>/dev/null || { rm -f "$raw_tmp" "$out_tmp"; return 0; }
  else
    printf 'H:%s=%s\nD:%s=%s\n' "$hour_key" "$delta" "$day_key" "$delta" > "$raw_tmp"
  fi
  {
    grep '^H:' "$raw_tmp" | sort | tail -n 72 || true
    grep '^D:' "$raw_tmp" | sort | tail -n 35 || true
  } > "$out_tmp"
  rm -f "$raw_tmp"
  sync "$out_tmp" 2>/dev/null || true
  mv -f "$out_tmp" "$USAGE_HISTORY_FILE"
}

reset_month_calibration_files() {
  [ "$DRY_RUN" = "1" ] && return 0
  local m="$1"
  rm -f "$CALIBRATION_FILE"
  if [ -e "$DAILY_CHECKPOINTS_FILE" ] || [ -L "$DAILY_CHECKPOINTS_FILE" ]; then
    local tmp
    mkdir -p "$(dirname "$DAILY_CHECKPOINTS_FILE")"
    tmp="$(mktemp "${DAILY_CHECKPOINTS_FILE}.tmp.XXXXXX")"
    chmod 600 "$tmp"
    printf 'MONTH_PT=%s\n' "$m" > "$tmp"
    sync "$tmp" 2>/dev/null || true
    mv -f "$tmp" "$DAILY_CHECKPOINTS_FILE"
  fi
}

CAL_EFFECTIVE_EXEMPT=0
CAL_SHARED_EXTRA=0
CAL_ACTIVE=0
CAL_CUTOFF_DATE=""

# Read optional root-owned calibration file. Any security or integrity anomaly
# fails closed to raw NIC counting (exempt=0, shared_extra=0).
read_calibration() {
  local cur_month="$1" cur_used="$2"
  CAL_EFFECTIVE_EXEMPT=0
  CAL_SHARED_EXTRA=0
  CAL_ACTIVE=0
  CAL_CUTOFF_DATE=""

  [ "$CALIBRATION_MODE" = "daily_writeback" ] || return 0
  if [ ! -e "$CALIBRATION_FILE" ] && [ ! -L "$CALIBRATION_FILE" ]; then
    return 0
  fi
  if [ -L "$CALIBRATION_FILE" ] || [ ! -f "$CALIBRATION_FILE" ]; then
    logger -t gcp-egress-guard -p user.warning "Ignoring invalid calibration file (symlink or non-regular file); falling back to raw NIC"
    return 0
  fi
  local cmeta cowner cmode
  cmeta="$(stat -c '%u:%g:%a' "$CALIBRATION_FILE" 2>/dev/null || true)"
  cowner="${cmeta%:*}"
  cmode="${cmeta##*:}"
  if [ "$cowner" != "0:0" ]; then
    logger -t gcp-egress-guard -p user.warning "Ignoring calibration file not owned by root:root; falling back to raw NIC"
    return 0
  fi
  if ! [[ "$cmode" =~ ^[0-7]{3,4}$ ]] || [ "$((8#$cmode & 8#022))" -ne 0 ]; then
    logger -t gcp-egress-guard -p user.warning "Ignoring group/other-writable calibration file; falling back to raw NIC"
    return 0
  fi

  local c_month="" c_cutoff="" c_ckpt="" c_exempt="" c_shared="" c_updated="" ck cv
  while IFS='=' read -r ck cv || [ -n "${ck:-}" ]; do
    ck="$(printf '%s' "$ck" | tr -d '[:space:]')"
    [ -z "$ck" ] && continue
    case "$ck" in \#*) continue ;; esac
    cv="${cv%%#*}"
    cv="$(printf '%s' "$cv" | tr -d '[:space:]"'\''')"
    case "$ck" in
      MONTH_PT)              c_month="$cv" ;;
      CUTOFF_DATE_PT)        c_cutoff="$cv" ;;
      CHECKPOINT_USED_BYTES) c_ckpt="$cv" ;;
      EXEMPT_BYTES)          c_exempt="$cv" ;;
      SHARED_EXTRA_BYTES)    c_shared="$cv" ;;
      UPDATED_AT)            c_updated="$cv" ;;
    esac
  done < "$CALIBRATION_FILE"

  if [ "$c_month" != "$cur_month" ]; then
    logger -t gcp-egress-guard -p user.warning "Ignoring stale calibration file (month=$c_month cur=$cur_month); falling back to raw NIC"
    return 0
  fi
  if ! [[ "$c_cutoff" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || [[ "$c_cutoff" != "${cur_month}-"* ]]; then
    logger -t gcp-egress-guard -p user.warning "Ignoring calibration file with invalid CUTOFF_DATE_PT; falling back to raw NIC"
    return 0
  fi
  if ! is_uint "$c_ckpt" || ! is_uint "$c_exempt" || ! is_uint "$c_shared"; then
    logger -t gcp-egress-guard -p user.warning "Ignoring calibration file with invalid numeric fields; falling back to raw NIC"
    return 0
  fi
  if [ -z "$c_updated" ]; then
    logger -t gcp-egress-guard -p user.warning "Ignoring calibration file missing UPDATED_AT; falling back to raw NIC"
    return 0
  fi
  if [ "$c_ckpt" -gt "$cur_used" ]; then
    logger -t gcp-egress-guard -p user.warning "Ignoring calibration file (checkpoint $c_ckpt > current used $cur_used); falling back to raw NIC"
    return 0
  fi

  local eff_exempt="$c_exempt"
  if [ "$c_shared" -gt 0 ]; then
    eff_exempt=0
  fi
  if [ "$eff_exempt" -gt "$MAX_EXEMPT_BYTES" ]; then
    eff_exempt="$MAX_EXEMPT_BYTES"
  fi
  if [ "$eff_exempt" -gt "$cur_used" ]; then
    eff_exempt="$cur_used"
  fi
  CAL_EFFECTIVE_EXEMPT="$eff_exempt"
  CAL_SHARED_EXTRA="$c_shared"
  CAL_CUTOFF_DATE="$c_cutoff"
  CAL_ACTIVE=1
  return 0
}

enforce_proxy_block() {
  [ "$DRY_RUN" = "1" ] && return 0
  local rc=0
  if ! systemctl stop x-ui >/dev/null 2>&1; then
    logger -t gcp-egress-guard -p user.crit "ERROR: systemctl stop x-ui failed; still applying nftables block"
    rc=1
  fi
  if ! command -v nft >/dev/null 2>&1; then
    logger -t gcp-egress-guard -p user.crit "ERROR: nft command not found; port 443 block could not be applied"
    return 1
  fi
  if ! nft -f - <<'NFT'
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
  then
    logger -t gcp-egress-guard -p user.crit "ERROR: nftables rules could not be applied"
    rc=1
  fi
  return "$rc"
}

clear_proxy_block() {
  [ "$DRY_RUN" = "1" ] && return 0
  if ! command -v nft >/dev/null 2>&1; then
    logger -t gcp-egress-guard -p user.err "ERROR: nft command not found; cannot confirm port 443 block removal"
    return 1
  fi
  if nft list table inet gcp_egress_guard >/dev/null 2>&1; then
    if ! nft delete table inet gcp_egress_guard >/dev/null 2>&1; then
      logger -t gcp-egress-guard -p user.err "ERROR: failed to delete nftables block"
      return 1
    fi
  fi
  return 0
}

proxy_block_is_effective() {
  [ "$DRY_RUN" = "1" ] && return 1
  command -v nft >/dev/null 2>&1 || return 1
  systemctl is-active --quiet x-ui && return 1
  local table_out
  table_out="$(nft list table inet gcp_egress_guard 2>/dev/null)" || return 1
  [[ "$table_out" == *"tcp dport 443 drop"* ]] || return 1
  [[ "$table_out" == *"udp dport 443 drop"* ]] || return 1
  [[ "$table_out" == *"tcp sport 443 drop"* ]] || return 1
  [[ "$table_out" == *"udp sport 443 drop"* ]] || return 1
}

trigger_trip() {
  local used="$1"
  local reason="$2"
  if [ "$DRY_RUN" = "1" ]; then
    echo "[DRY_RUN] TRIPPED ($reason): used_bytes=$used limit_bytes=$LIMIT_BYTES — would stop x-ui and block port 443 (VM stays up)"
    return 0
  fi
  logger -t gcp-egress-guard -p user.crit "TRIPPED ($reason): used_bytes=$used limit_bytes=$LIMIT_BYTES dry_run=$DRY_RUN"
  enforce_proxy_block
}

STATE_RC=0
read_state || STATE_RC=$?

if [ "$STATE_RC" -eq 2 ]; then
  if [ "$DRY_RUN" = "1" ]; then
    echo "[DRY_RUN] Corrupted/missing state detected — would block proxy fail-closed"
    exit 1
  fi
  logger -t gcp-egress-guard -p user.crit "State file $STATE_FILE missing/corrupted! Blocking proxy fail-closed."
  enforce_proxy_block || true
  exit 1
fi

if [ "$BOOT_MODE" -eq 1 ]; then
  if [ "$STATE_RC" -eq 0 ] && [ "$S_MONTH" = "$NOW_MONTH" ] && [ "$S_TRIPPED" = "1" ]; then
    if [ -f "$UNLOCK_FLAG" ]; then
      logger -t gcp-egress-guard "Unlock flag $UNLOCK_FLAG present; allowing proxy start for $NOW_MONTH"
      clear_proxy_block
      exit 0
    fi
    trigger_trip "$S_USED" "already-tripped-this-month" || true
    exit 1
  fi
  if [ "$STATE_RC" -eq 0 ] && [[ "$NOW_MONTH" < "$S_MONTH" ]]; then
    logger -t gcp-egress-guard -p user.warning "Clock rollback detected: state=$S_MONTH now=$NOW_MONTH; keeping state"
    if [ "$S_TRIPPED" = "1" ]; then
      trigger_trip "$S_USED" "clock-rollback-while-tripped" || true
      exit 1
    fi
    exit 0
  fi
  if [ "$STATE_RC" -eq 0 ] && [[ "$NOW_MONTH" > "$S_MONTH" ]]; then
    [ "$DRY_RUN" = "1" ] || rm -f "$UNLOCK_FLAG"
    # Sample the current counter before writing the new month. If the network is
    # not up yet, leave the old month intact; the timer will safely reset it.
    if BOOT_IFACE="$(detect_iface)" && BOOT_RAW="$(cat "/sys/class/net/$BOOT_IFACE/statistics/tx_bytes")" && is_uint "$BOOT_RAW"; then
      BOOT_RESTORE_PENDING=0
      if [ "$S_TRIPPED" = "1" ] || [ "$S_RESTORE_PENDING" = "1" ]; then
        BOOT_RESTORE_PENDING=1
      fi
      write_state_atomic "$NOW_MONTH" "$NOW_BOOT" "$BOOT_RAW" "0" "0" "0" "$BOOT_IFACE" "$BOOT_RESTORE_PENDING"
      reset_month_calibration_files "$NOW_MONTH"
      clear_proxy_block
    else
      logger -t gcp-egress-guard -p user.warning "Network counter unavailable during boot; deferring new-month initialization and block removal to timer"
    fi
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

STATE_MONTH="$NOW_MONTH"
USED_BYTES=0
DELTA_BYTES=0
WARNED=0
TRIPPED=0
LAST_RAW="$RAW"
RESTORE_PENDING=0
NEED_RESTORE=0
CLOCK_ROLLBACK=0

if [ "$STATE_RC" -eq 1 ]; then
  [ "$DRY_RUN" = "1" ] || rm -f "$UNLOCK_FLAG"
elif [[ "$NOW_MONTH" < "$S_MONTH" ]]; then
  # A backwards clock must never erase usage, trip state, or the unlock marker.
  CLOCK_ROLLBACK=1
  STATE_MONTH="$S_MONTH"
  logger -t gcp-egress-guard -p user.warning "Clock rollback detected: state=$S_MONTH now=$NOW_MONTH; keeping state"
  if [ -n "$S_IFACE" ] && [ "$S_IFACE" != "$IFACE" ]; then
    USED_BYTES="$S_USED"
    DELTA_BYTES=0
    logger -t gcp-egress-guard -p user.warning "Interface changed from $S_IFACE to $IFACE; resetting delta baseline without adding counters"
  elif [ "$S_BOOT" = "$NOW_BOOT" ] && [ "$RAW" -ge "$S_LAST_RAW" ]; then
    DELTA_BYTES=$((RAW - S_LAST_RAW))
    USED_BYTES=$((S_USED + DELTA_BYTES))
  else
    DELTA_BYTES="$RAW"
    USED_BYTES=$((S_USED + DELTA_BYTES))
  fi
  WARNED="$S_WARNED"
  TRIPPED="$S_TRIPPED"
  RESTORE_PENDING="$S_RESTORE_PENDING"
  [ "$RESTORE_PENDING" = "1" ] && NEED_RESTORE=1
elif [[ "$NOW_MONTH" > "$S_MONTH" ]]; then
  [ "$DRY_RUN" = "1" ] || rm -f "$UNLOCK_FLAG"
  reset_month_calibration_files "$NOW_MONTH"
  if { [ -z "$S_IFACE" ] || [ "$S_IFACE" = "$IFACE" ]; } && [ "$S_BOOT" = "$NOW_BOOT" ] && [ "$RAW" -ge "$S_LAST_RAW" ]; then
    DELTA_BYTES=$((RAW - S_LAST_RAW))
    USED_BYTES="$DELTA_BYTES"
  fi
  if [ "$S_TRIPPED" = "1" ] || [ "$S_RESTORE_PENDING" = "1" ]; then
    NEED_RESTORE=1
    RESTORE_PENDING=1
  fi
else
  if [ -n "$S_IFACE" ] && [ "$S_IFACE" != "$IFACE" ]; then
    USED_BYTES="$S_USED"
    DELTA_BYTES=0
    logger -t gcp-egress-guard -p user.warning "Interface changed from $S_IFACE to $IFACE; resetting delta baseline without adding counters"
  elif [ "$S_BOOT" = "$NOW_BOOT" ] && [ "$RAW" -ge "$S_LAST_RAW" ]; then
    DELTA_BYTES=$((RAW - S_LAST_RAW))
    USED_BYTES=$((S_USED + DELTA_BYTES))
  else
    DELTA_BYTES="$RAW"
    USED_BYTES=$((S_USED + DELTA_BYTES))
  fi
  WARNED="$S_WARNED"
  TRIPPED="$S_TRIPPED"
  RESTORE_PENDING="$S_RESTORE_PENDING"
  [ "$RESTORE_PENDING" = "1" ] && NEED_RESTORE=1
fi

# Apply Scheme B-Daily calibration only when CALIBRATION_MODE=daily_writeback.
if [ "$CLOCK_ROLLBACK" -eq 0 ]; then
  read_calibration "$STATE_MONTH" "$USED_BYTES"
  update_daily_checkpoints_atomic "$STATE_MONTH" "$USED_BYTES" "$NOW_DATE" "$NOW_EPOCH"
  update_usage_history_atomic "$NOW_HOUR_UTC" "$NOW_DAY_UTC" "$DELTA_BYTES" || true
fi
EFFECTIVE_USED_BYTES=$((USED_BYTES - CAL_EFFECTIVE_EXEMPT + CAL_SHARED_EXTRA))
if [ "$EFFECTIVE_USED_BYTES" -lt 0 ]; then
  EFFECTIVE_USED_BYTES=0
fi

# Layer 2: 200 GiB Proxy Cutoff (keep VM & IAP alive)
if [ "$EFFECTIVE_USED_BYTES" -ge "$LIMIT_BYTES" ] || [ "$TRIPPED" = "1" ]; then
  if [ "$CLOCK_ROLLBACK" -eq 0 ] && [ "$STATE_RC" -eq 0 ] && [ "$S_MONTH" = "$NOW_MONTH" ] && [ -f "$UNLOCK_FLAG" ]; then
    if [ "$DRY_RUN" = "1" ]; then
      if [ "$CAL_ACTIVE" -eq 1 ]; then
        echo "[DRY_RUN] UNLOCKED used_bytes=$USED_BYTES effective_used_bytes=$EFFECTIVE_USED_BYTES exempt_bytes=$CAL_EFFECTIVE_EXEMPT shared_extra_bytes=$CAL_SHARED_EXTRA warn_bytes=$WARN_BYTES limit_bytes=$LIMIT_BYTES — unlock flag honored"
      else
        echo "[DRY_RUN] UNLOCKED used_bytes=$USED_BYTES warn_bytes=$WARN_BYTES limit_bytes=$LIMIT_BYTES — unlock flag honored"
      fi
      exit 0
    fi
    clear_proxy_block
    write_state_atomic "$NOW_MONTH" "$NOW_BOOT" "$LAST_RAW" "$USED_BYTES" "1" "$TRIPPED" "$IFACE" "0"
    exit 0
  fi
  write_state_atomic "$STATE_MONTH" "$NOW_BOOT" "$LAST_RAW" "$USED_BYTES" "1" "1" "$IFACE" "0"
  if [ "$STATE_RC" -eq 0 ] && [ "$S_TRIPPED" = "1" ] && [ "$STATE_MONTH" = "$S_MONTH" ] && proxy_block_is_effective; then
    exit 0
  fi
  if trigger_trip "$EFFECTIVE_USED_BYTES" "proxy-cutoff"; then
    exit 0
  else
    exit 1
  fi
fi

# Restore outside the guard flock: x-ui Requires the boot unit, which takes the
# same lock. Persist a retry marker before releasing it and verify real startup.
if [ "$NEED_RESTORE" -eq 1 ] && [ "$DRY_RUN" != "1" ]; then
  write_state_atomic "$STATE_MONTH" "$NOW_BOOT" "$LAST_RAW" "$USED_BYTES" "$WARNED" "0" "$IFACE" "1"
  exec 9>&-
  RESTORE_OK=0
  if clear_proxy_block && systemctl start x-ui >/dev/null 2>&1 && systemctl is-active --quiet x-ui; then
    RESTORE_OK=1
  else
    logger -t gcp-egress-guard -p user.err "ERROR: automatic x-ui restore failed; RESTORE_PENDING=1 will retry"
  fi
  exec 9>"$LOCK_FILE"
  if ! flock -w 10 9; then
    logger -t gcp-egress-guard -p user.err "ERROR: failed to reacquire guard lock after restore attempt"
    exit 1
  fi
  if ! read_state; then
    logger -t gcp-egress-guard -p user.err "ERROR: state became unreadable during restore; blocking proxy fail-closed"
    enforce_proxy_block || true
    exit 1
  fi
  if [ "$RESTORE_OK" -eq 1 ] && [ "$S_TRIPPED" = "0" ] && [ "$S_RESTORE_PENDING" = "1" ]; then
    write_state_atomic "$S_MONTH" "$S_BOOT" "$S_LAST_RAW" "$S_USED" "$S_WARNED" "$S_TRIPPED" "$S_IFACE" "0"
    systemctl reset-failed gcp-egress-guard-boot.service >/dev/null 2>&1 || true
    logger -t gcp-egress-guard "New billing month $S_MONTH (US Pacific): auto-restored x-ui proxy service"
    exit 0
  fi
  if [ "$RESTORE_OK" -eq 1 ] && [ "$S_TRIPPED" = "0" ] && [ "$S_RESTORE_PENDING" = "0" ]; then
    exit 0
  fi
  if [ "$RESTORE_OK" -eq 1 ]; then
    logger -t gcp-egress-guard -p user.warning "Restore completed but another guard run tripped the proxy; enforcing latest state"
    trigger_trip "$S_USED" "concurrent-trip-during-restore" || true
  fi
  exit 1
fi

if [ "$NEED_RESTORE" -eq 1 ]; then
  echo "[DRY_RUN] New month restore pending — would clear port 443 block and start x-ui"
fi

# Layer 1: 190 GiB Warning only (keep proxy running)
if [ "$EFFECTIVE_USED_BYTES" -ge "$WARN_BYTES" ]; then
  if [ "$DRY_RUN" = "1" ]; then
    if [ "$CAL_ACTIVE" -eq 1 ]; then
      echo "[DRY_RUN] WARN: used_bytes=$USED_BYTES effective_used_bytes=$EFFECTIVE_USED_BYTES exempt_bytes=$CAL_EFFECTIVE_EXEMPT shared_extra_bytes=$CAL_SHARED_EXTRA warn_bytes=$WARN_BYTES limit_bytes=$LIMIT_BYTES — proxy stays running"
    else
      echo "[DRY_RUN] WARN: used_bytes=$USED_BYTES warn_bytes=$WARN_BYTES limit_bytes=$LIMIT_BYTES — proxy stays running"
    fi
    exit 0
  fi
  if [ "$WARNED" != "1" ]; then
    logger -t gcp-egress-guard -p user.warning "WARN: used_bytes=$USED_BYTES effective_used_bytes=$EFFECTIVE_USED_BYTES reached warn_bytes=$WARN_BYTES (cutoff at $LIMIT_BYTES)"
  fi
  write_state_atomic "$STATE_MONTH" "$NOW_BOOT" "$LAST_RAW" "$USED_BYTES" "1" "0" "$IFACE" "$RESTORE_PENDING"
  exit 0
fi

if [ "$DRY_RUN" = "1" ]; then
  if [ "$CAL_ACTIVE" -eq 1 ]; then
    echo "[DRY_RUN] OK used_bytes=$USED_BYTES effective_used_bytes=$EFFECTIVE_USED_BYTES exempt_bytes=$CAL_EFFECTIVE_EXEMPT shared_extra_bytes=$CAL_SHARED_EXTRA warn_bytes=$WARN_BYTES limit_bytes=$LIMIT_BYTES — below warn threshold"
  else
    echo "[DRY_RUN] OK used_bytes=$USED_BYTES warn_bytes=$WARN_BYTES limit_bytes=$LIMIT_BYTES — below warn threshold"
  fi
  exit 0
fi

write_state_atomic "$STATE_MONTH" "$NOW_BOOT" "$LAST_RAW" "$USED_BYTES" "0" "0" "$IFACE" "$RESTORE_PENDING"

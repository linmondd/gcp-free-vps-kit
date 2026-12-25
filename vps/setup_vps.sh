#!/usr/bin/env bash
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "ERROR: must run as root" >&2
  exit 1
fi

SSH_USER="${SSH_USER:-vpsadmin}"

echo "=== [1/5] Configure 2GB Swap ==="
SWAP_ACTIVE=0
swapon --show=NAME --noheadings | grep -qx '/swapfile' && SWAP_ACTIVE=1
RECREATE_SWAP=0
if [ -e /swapfile ] && [ ! -f /swapfile ]; then
  echo "ERROR: /swapfile exists but is not a regular file" >&2
  exit 1
fi
if [ -f /swapfile ]; then
  SWAP_SIZE="$(stat -c '%s' /swapfile)"
  # Accept an existing 1 GiB swap with 5% tolerance; otherwise recreate at 2 GiB.
  if [ "$SWAP_SIZE" -lt 1020054733 ]; then
    RECREATE_SWAP=1
  elif [ "$(blkid -p -o value -s TYPE /swapfile 2>/dev/null || true)" != "swap" ]; then
    RECREATE_SWAP=1
  fi
else
  RECREATE_SWAP=1
fi
if [ "$RECREATE_SWAP" -eq 1 ]; then
  AVAIL_MB=$(df -BM --output=avail / | tail -n 1 | tr -dc '0-9')
  if [ "${AVAIL_MB:-0}" -lt 3072 ]; then
    echo "ERROR: insufficient disk space (${AVAIL_MB}MB) for 2GB swap; existing swap state left unchanged" >&2
    exit 1
  fi
  if [ "$SWAP_ACTIVE" -eq 1 ]; then
    swapoff /swapfile
  fi
  fallocate -l 2G /swapfile || dd if=/dev/zero of=/swapfile bs=1M count=2048 status=none
  chmod 600 /swapfile
  mkswap /swapfile
  swapon /swapfile
elif [ "$SWAP_ACTIVE" -eq 0 ]; then
  chmod 600 /swapfile
  swapon /swapfile
fi
chmod 600 /swapfile
if ! grep -qE '^/swapfile[[:space:]]' /etc/fstab; then
  echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

echo "=== [2/5] Configure BBR + TCP stability + Swappiness ==="
cat <<'EOF' > /etc/sysctl.d/99-swap-bbr.conf
vm.swappiness=10
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
net.ipv4.tcp_keepalive_time=60
net.ipv4.tcp_keepalive_intvl=15
net.ipv4.tcp_keepalive_probes=5
net.ipv4.tcp_mtu_probing=1
net.ipv4.tcp_slow_start_after_idle=0
net.core.rmem_max=8388608
net.core.wmem_max=8388608
net.ipv4.tcp_rmem=4096 131072 8388608
net.ipv4.tcp_wmem=4096 131072 8388608
EOF
chmod 644 /etc/sysctl.d/99-swap-bbr.conf
sysctl --system >/dev/null

echo "=== [3/5] Limit systemd-journald size ==="
mkdir -p /etc/systemd/journald.conf.d
cat <<'EOF' > /etc/systemd/journald.conf.d/99-size.conf
[Journal]
SystemMaxUse=100M
MaxRetentionSec=14day
EOF
chmod 644 /etc/systemd/journald.conf.d/99-size.conf
systemctl restart systemd-journald

echo "=== [4/5] Install base tools, nftables & keep unattended-upgrades active ==="
export DEBIAN_FRONTEND=noninteractive
apt-get -o DPkg::Lock::Timeout=120 update -qq
apt-get -o DPkg::Lock::Timeout=120 install -y -qq curl tar jq util-linux openssl ca-certificates unattended-upgrades nftables iproute2 python3
dpkg-reconfigure -f noninteractive unattended-upgrades >/dev/null 2>&1 || true

# Schedule daily apt/man-db maintenance off-peak (04:00-04:45 Beijing / 20:00-20:45 UTC).
UPDATED_TIMERS=()
for TIMER_SPEC in \
  "apt-daily.timer|20:00:00" \
  "apt-daily-upgrade.timer|20:30:00" \
  "man-db.timer|20:45:00"
do
  TIMER_NAME="${TIMER_SPEC%%|*}"
  TIMER_UTC="${TIMER_SPEC#*|}"
  if [ -f "/lib/systemd/system/${TIMER_NAME}" ] || [ -f "/usr/lib/systemd/system/${TIMER_NAME}" ]; then
    DROPIN_DIR="/etc/systemd/system/${TIMER_NAME}.d"
    mkdir -p "$DROPIN_DIR"
    cat <<EOF > "${DROPIN_DIR}/override.conf"
[Timer]
OnCalendar=
OnCalendar=*-*-* ${TIMER_UTC} UTC
RandomizedDelaySec=15m
EOF
    chmod 644 "${DROPIN_DIR}/override.conf"
    UPDATED_TIMERS+=("$TIMER_NAME")
  fi
done
if [ "${#UPDATED_TIMERS[@]}" -gt 0 ]; then
  systemctl daemon-reload
  for TIMER_NAME in "${UPDATED_TIMERS[@]}"; do
    if systemctl is-active --quiet "$TIMER_NAME" || systemctl is-enabled --quiet "$TIMER_NAME"; then
      systemctl restart "$TIMER_NAME"
    fi
  done
fi

echo "=== [5/5] Harden SSH (after verifying user ${SSH_USER} and authorized_keys) ==="
AUTH_KEYS="/home/${SSH_USER}/.ssh/authorized_keys"
if ! id "$SSH_USER" >/dev/null 2>&1 || [ ! -s "$AUTH_KEYS" ]; then
  echo "ERROR: user ${SSH_USER} or ${AUTH_KEYS} missing; refusing to disable password auth" >&2
  exit 1
fi
chown -R "${SSH_USER}:${SSH_USER}" "/home/${SSH_USER}/.ssh"
chmod 700 "/home/${SSH_USER}/.ssh"
chmod 600 "$AUTH_KEYS"

mkdir -p /etc/ssh/sshd_config.d
cat <<'EOF' > /etc/ssh/sshd_config.d/00-hardening.conf
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
EOF
chmod 644 /etc/ssh/sshd_config.d/00-hardening.conf
sshd -t
HOST_NAME="$(hostname)"
SSHD_EFFECTIVE="$(sshd -T -C "user=${SSH_USER},addr=127.0.0.1,host=${HOST_NAME}")"
printf '%s\n' "$SSHD_EFFECTIVE" | grep -E '^(permitrootlogin|passwordauthentication|kbdinteractiveauthentication|pubkeyauthentication) '
for EXPECTED_SSHD in 'passwordauthentication no' 'kbdinteractiveauthentication no'; do
  if ! printf '%s\n' "$SSHD_EFFECTIVE" | grep -qx "$EXPECTED_SSHD"; then
    echo "ERROR: sshd effective config must contain '$EXPECTED_SSHD'" >&2
    exit 1
  fi
done
systemctl reload ssh || systemctl reload sshd

echo "=== setup_vps.sh completed ==="
free -h
sysctl net.ipv4.tcp_congestion_control net.core.default_qdisc vm.swappiness net.ipv4.tcp_keepalive_time net.ipv4.tcp_mtu_probing net.ipv4.tcp_slow_start_after_idle

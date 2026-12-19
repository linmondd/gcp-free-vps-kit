#!/usr/bin/env bash
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "ERROR: must run as root" >&2
  exit 1
fi

SSH_USER="${SSH_USER:-vpsadmin}"

echo "=== [1/5] Configure 2GB Swap ==="
if ! swapon --show=NAME --noheadings | grep -qx '/swapfile'; then
  if [ ! -f /swapfile ]; then
    AVAIL_MB=$(df -BM --output=avail / | tail -n 1 | tr -dc '0-9')
    if [ "${AVAIL_MB:-0}" -lt 3072 ]; then
      echo "ERROR: insufficient disk space (${AVAIL_MB}MB) for 2GB swap" >&2
      exit 1
    fi
    fallocate -l 2G /swapfile || dd if=/dev/zero of=/swapfile bs=1M count=2048 status=none
    chmod 600 /swapfile
    mkswap /swapfile
  else
    chmod 600 /swapfile
  fi
  swapon /swapfile
fi
if ! grep -qE '^/swapfile[[:space:]]' /etc/fstab; then
  echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

echo "=== [2/5] Configure BBR + Swappiness ==="
cat <<'EOF' > /etc/sysctl.d/99-swap-bbr.conf
vm.swappiness=10
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
EOF
sysctl --system >/dev/null

echo "=== [3/5] Limit systemd-journald size ==="
mkdir -p /etc/systemd/journald.conf.d
cat <<'EOF' > /etc/systemd/journald.conf.d/99-size.conf
[Journal]
SystemMaxUse=100M
MaxRetentionSec=14day
EOF
systemctl restart systemd-journald

echo "=== [4/5] Install base tools, nftables & keep unattended-upgrades active ==="
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq curl tar jq util-linux openssl ca-certificates unattended-upgrades nftables
dpkg-reconfigure -f noninteractive unattended-upgrades >/dev/null 2>&1 || true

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
sshd -t
HOST_NAME="$(hostname)"
sshd -T -C "user=${SSH_USER},addr=127.0.0.1,host=${HOST_NAME}" | grep -E '^(permitrootlogin|passwordauthentication|kbdinteractiveauthentication|pubkeyauthentication) '
systemctl reload ssh || systemctl reload sshd

echo "=== setup_vps.sh completed ==="
free -h
sysctl net.ipv4.tcp_congestion_control net.core.default_qdisc vm.swappiness

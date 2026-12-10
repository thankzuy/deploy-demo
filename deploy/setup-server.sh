#!/usr/bin/env bash
# One-time setup of a fresh Ubuntu 22.04 or 24.04 server for the app.
# Safe to run again: each step skips what's already done.
#
# Usage, as root on the server (or with sudo), from the folder holding this script:
#   bash setup-server.sh <domain> <email> "<CI public key>"
#
#   domain          e.g. demo.example.com; its DNS A record must point to this server
#   email           Let's Encrypt sends certificate expiry warnings here
#   CI public key   the public half of the SSH key GitHub Actions deploys with
#
# What it does:
#   1. Installs updates and turns on automatic security updates
#   2. Turns on the firewall: only SSH, HTTP and HTTPS are open
#   3. Turns on fail2ban, which blocks IPs that keep failing SSH logins
#   4. Installs Docker from Docker's official repository
#   5. Creates a 'deploy' user for CI (SSH key login only) and /opt/app
#   6. Sets up Nginx and a free, auto-renewing SSL certificate (Let's Encrypt)
#   7. Schedules a daily database backup
#   8. Turns off SSH password logins, if you already log in with a key
set -euo pipefail

DOMAIN="${1:-}"
EMAIL="${2:-}"
CI_PUBLIC_KEY="${3:-}"
DEPLOY_USER=deploy
APP_DIR=/opt/app
HERE="$(cd "$(dirname "$0")" && pwd)"
export DEBIAN_FRONTEND=noninteractive

step() { printf '\n==> %s\n' "$*"; }
warn() { printf '\n!!! %s\n' "$*" >&2; }
fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }

[ -n "$DOMAIN" ] && [ -n "$EMAIL" ] && [ -n "$CI_PUBLIC_KEY" ] ||
  fail 'Usage: bash setup-server.sh <domain> <email> "<CI public key>"'
[[ "$DOMAIN" =~ ^[A-Za-z0-9.-]+$ ]] || fail "That doesn't look like a domain: $DOMAIN"
[[ "$CI_PUBLIC_KEY" =~ ^(ssh-|ecdsa-|sk-) ]] ||
  fail "The third argument must be a PUBLIC key (deploy_key.pub, starting with ssh-...)"
[ "$(id -u)" -eq 0 ] || fail "Run this as root (or with sudo)."
. /etc/os-release
[ "${ID:-}" = ubuntu ] || fail "This script supports Ubuntu only (found: ${PRETTY_NAME:-unknown})."
for f in deploy.sh backup.sh nginx-app.conf; do
  [ -f "$HERE/$f" ] || fail "$f must be next to this script. Copy the whole deploy folder."
done

step "1/8 Installing updates"
apt-get update
apt-get upgrade -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold
apt-get install -y ca-certificates curl openssl ufw fail2ban unattended-upgrades \
  nginx certbot python3-certbot-nginx
cat >/etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF

step "2/8 Firewall: allowing only SSH, HTTP and HTTPS"
# Allow whatever port SSH really listens on, so the firewall can't lock you out.
ssh_ports=$(sshd -T 2>/dev/null | awk '$1 == "port" {print $2}' || true)
if [ -n "$ssh_ports" ]; then
  for port in $ssh_ports; do ufw allow "$port/tcp"; done
else
  ufw allow OpenSSH
fi
ufw allow 'Nginx Full'
ufw --force enable

step "3/8 fail2ban"
systemctl enable --now fail2ban

step "4/8 Docker"
if ! command -v docker >/dev/null; then
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc]" \
    "https://download.docker.com/linux/ubuntu ${VERSION_CODENAME} stable" \
    >/etc/apt/sources.list.d/docker.list
  apt-get update
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi
systemctl enable --now docker

step "5/8 '$DEPLOY_USER' user and $APP_DIR"
id "$DEPLOY_USER" >/dev/null 2>&1 || adduser --disabled-password --gecos "" "$DEPLOY_USER"
# Lets CI run Docker. Note: that's root-level power, so guard the deploy key.
usermod -aG docker "$DEPLOY_USER"
deploy_home=$(getent passwd "$DEPLOY_USER" | cut -d: -f6)
install -d -m 700 -o "$DEPLOY_USER" -g "$DEPLOY_USER" "$deploy_home/.ssh"
keys="$deploy_home/.ssh/authorized_keys"
touch "$keys"
grep -qxF "$CI_PUBLIC_KEY" "$keys" || echo "$CI_PUBLIC_KEY" >>"$keys"
chown "$DEPLOY_USER:$DEPLOY_USER" "$keys"
chmod 600 "$keys"

install -d -m 750 -o "$DEPLOY_USER" -g "$DEPLOY_USER" "$APP_DIR" "$APP_DIR/backups"
install -m 755 -o "$DEPLOY_USER" -g "$DEPLOY_USER" "$HERE/deploy.sh" "$HERE/backup.sh" "$APP_DIR/"
if [ ! -f "$APP_DIR/.env" ]; then
  # A random database password that exists only on this server.
  # APP_IMAGE and APP_TAG are filled in by the first deploy.
  printf 'APP_IMAGE=\nAPP_TAG=\nPOSTGRES_PASSWORD=%s\n' "$(openssl rand -hex 24)" >"$APP_DIR/.env"
  chown "$DEPLOY_USER:$DEPLOY_USER" "$APP_DIR/.env"
  chmod 600 "$APP_DIR/.env"
fi

step "6/8 Nginx and SSL for $DOMAIN"
if [ ! -f /etc/nginx/sites-available/app ]; then
  sed "s/__DOMAIN__/$DOMAIN/g" "$HERE/nginx-app.conf" >/etc/nginx/sites-available/app
  ln -sf /etc/nginx/sites-available/app /etc/nginx/sites-enabled/app
  rm -f /etc/nginx/sites-enabled/default
  nginx -t
  systemctl reload nginx
fi
if [ -d "/etc/letsencrypt/live/$DOMAIN" ]; then
  echo "Certificate already present; certbot renews it automatically."
elif certbot --nginx -d "$DOMAIN" -m "$EMAIL" --agree-tos --non-interactive --redirect; then
  echo "HTTPS is on; certbot renews the certificate automatically."
else
  warn "Couldn't get a certificate. Check that $DOMAIN points to this server's IP, then run:
    certbot --nginx -d $DOMAIN -m $EMAIL --agree-tos --redirect"
fi

step "7/8 Daily database backup at 03:00"
cat >/etc/cron.d/app-backup <<EOF
# Created by setup-server.sh: daily database backup (see $APP_DIR/backup.sh)
0 3 * * * $DEPLOY_USER bash $APP_DIR/backup.sh >> $APP_DIR/backups/backup.log 2>&1
EOF
chmod 644 /etc/cron.d/app-backup

step "8/8 SSH: keys only"
admin_user="${SUDO_USER:-root}"
admin_home=$(getent passwd "$admin_user" | cut -d: -f6)
hardening=/etc/ssh/sshd_config.d/00-hardening.conf
if [ -s "$admin_home/.ssh/authorized_keys" ]; then
  # sshd uses the first value it reads, and reads this folder in name order,
  # so "00-" puts these settings ahead of cloud providers' defaults.
  cat >"$hardening" <<'EOF'
# Created by setup-server.sh: log in with SSH keys only, never passwords.
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin prohibit-password
EOF
  if sshd -t; then
    systemctl reload ssh 2>/dev/null || systemctl restart ssh
    echo "Password logins are off."
  else
    rm -f "$hardening"
    warn "sshd rejected the new settings, so nothing was changed."
  fi
else
  warn "$admin_user has no SSH key in $admin_home/.ssh/authorized_keys, so password login stays on.
    Add your key (ssh-copy-id from your computer), then run this script again."
fi

if [ -f /var/run/reboot-required ]; then
  warn "Updates installed a new kernel. Reboot when convenient: sudo reboot"
fi

cat <<EOF

Done. Next:
  1. In GitHub, add the secrets and the variable listed in the README
     (DEPLOY_USER is: $DEPLOY_USER).
  2. Push to main. GitHub Actions tests, builds and deploys the app.
  3. Open https://$DOMAIN
EOF

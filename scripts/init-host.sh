#!/usr/bin/env bash
# Automates steps 2 to 6 of the vpseal README (prepare a Debian host). Safe to re-run.
#
#   sudo /srv/vpseal/scripts/init-host.sh
#
# Does: packages, firewall, Docker networks, /var/vpseal tree, copies host/ (versioned Linux config) to /etc.
# Does NOT: users/passwords, SSH keys, .env files, data restore.
# Each website installs its own system part (e.g. website/vpseal-ephemera/host/install.sh).
set -euo pipefail

INFRA="$(cd "$(dirname "$0")/.." && pwd)"
HOST="$INFRA/host"
VAR=/var/vpseal

[[ $EUID -eq 0 ]] || { echo "Run with sudo." >&2; exit 1; }
command -v docker >/dev/null || { echo "Docker missing: curl -fsSL https://get.docker.com | sudo sh" >&2; exit 1; }

say() { printf '\n==> %s\n' "$*"; }

# Copy a file only if it changed; returns 0 when something was written
install_file() {  # src dest mode
    if [[ -f "$2" ]] && cmp -s "$1" "$2"; then return 1; fi
    install -D -m "$3" "$1" "$2"
    echo "   $2"
}

say "Packages"
apt-get update -qq
apt-get install -y -qq ufw fail2ban iptables logrotate unattended-upgrades gnupg rclone sqlite3 curl ca-certificates tree >/dev/null

say "Timezone (cron and reboot times are local time)"
timedatectl set-timezone Europe/Paris

say "UFW (host ports)"
ufw default deny incoming >/dev/null
ufw default allow outgoing >/dev/null
for rule in 22/tcp 80/tcp 443/tcp 443/udp; do ufw allow "$rule" >/dev/null; done
ufw --force enable >/dev/null

say "Docker firewall (UFW does not filter Docker ports: only 80/443 reach containers)"
install_file "$HOST/firewall/docker-firewall.sh" /usr/local/sbin/vpseal-docker-firewall 755 || true
install_file "$HOST/firewall/vpseal-docker-firewall.service" /etc/systemd/system/vpseal-docker-firewall.service 644 \
    && systemctl daemon-reload || true
systemctl enable -q vpseal-docker-firewall
systemctl restart vpseal-docker-firewall

say "Docker networks"
for net in proxy admin; do
    docker network inspect "$net" >/dev/null 2>&1 || docker network create "$net"
done
# Internal network for the socket proxy: no Internet access, websites are not on it
docker network inspect socket >/dev/null 2>&1 || docker network create --internal socket

say "Runtime tree $VAR"
install -d -m 755 -o root -g root "$VAR" "$VAR/data" "$VAR/log" "$VAR/sftp"
install -d -m 700 -o root -g root "$VAR/backups" "$VAR/data/traefik" "$VAR/data/portainer"
install -d -m 755 -o root -g root "$VAR/log/traefik"
install -d -m 755 -o 65534 -g 65534 "$VAR/data/prometheus"   # "nobody" user of the container
install -d -m 755 -o 472 -g 472 "$VAR/data/grafana"          # "grafana" user of the container
[[ -f "$VAR/data/traefik/acme.json" ]] || install -m 600 /dev/null "$VAR/data/traefik/acme.json"
chmod 600 "$VAR/data/traefik/acme.json"
touch "$VAR/log/traefik/access.log"   # the fail2ban traefik jail refuses to start without it

say "Log rotation"
install_file "$HOST/logrotate/vpseal" /etc/logrotate.d/vpseal 644 || true
install_file "$HOST/journald/vpseal.conf" /etc/systemd/journald.conf.d/vpseal.conf 644 \
    && systemctl restart systemd-journald || true
if [[ -f /etc/docker/daemon.json ]] && ! cmp -s "$HOST/docker/daemon.json" /etc/docker/daemon.json; then
    echo "   /etc/docker/daemon.json exists and differs: merge $HOST/docker/daemon.json by hand" >&2
else
    install_file "$HOST/docker/daemon.json" /etc/docker/daemon.json 644 \
        && echo "   Restart Docker (sudo systemctl restart docker) and recreate containers to apply it." || true
fi

say "sysctl"
install_file "$HOST/sysctl/99-vpseal.conf" /etc/sysctl.d/99-vpseal.conf 644 && sysctl -q --system || true

say "SSH hardening"
if install_file "$HOST/ssh/10-vpseal-hardening.conf" /etc/ssh/sshd_config.d/10-vpseal-hardening.conf 644; then
    sshd -t && systemctl reload ssh
fi

say "fail2ban"
f2b_changed=0
install_file "$HOST/fail2ban/after-docker.conf" /etc/systemd/system/fail2ban.service.d/after-docker.conf 644 \
    && systemctl daemon-reload && f2b_changed=1
for f in "$HOST"/fail2ban/filter.d/*.conf; do
    install_file "$f" "/etc/fail2ban/filter.d/$(basename "$f")" 644 && f2b_changed=1
done
for f in "$HOST"/fail2ban/jail.d/*.local; do
    install_file "$f" "/etc/fail2ban/jail.d/$(basename "$f")" 644 && f2b_changed=1
done
# Whitelist = ADMIN_IPS + FAIL2BAN_IGNORE_IPS from /srv/vpseal/.env
if [[ -f "$INFRA/.env" ]]; then
    chmod 600 "$INFRA/.env"
    env_list() { sed -n "s/^$1=//p" "$INFRA/.env" | tr -d "\"' " | tr ',' ' '; }
    ips="$(env_list ADMIN_IPS) $(env_list FAIL2BAN_IGNORE_IPS)"
    ips=$(echo $ips)   # collapse spaces
    tmp=$(mktemp)
    printf '[DEFAULT]\nignoreip = 127.0.0.1/8 ::1 %s\n' "$ips" > "$tmp"
    echo "   fail2ban never bans: ${ips:-(nothing besides localhost)}"
    install_file "$tmp" /etc/fail2ban/jail.d/01-vpseal-ignoreip.local 644 && f2b_changed=1
    rm -f "$tmp"
else
    echo "   $INFRA/.env missing: no fail2ban whitelist (re-run once it exists)" >&2
fi
systemctl enable -q fail2ban
(( f2b_changed )) && systemctl restart fail2ban || true

say "Weekly image update cron"
install_file "$HOST/cron/vpseal-update" /etc/cron.d/vpseal-update 644 || true

say "Weekly backup cron"
if [[ -f "$INFRA/scripts/backup.env" ]]; then
    chmod 600 "$INFRA/scripts/backup.env"
    install_file "$HOST/cron/vpseal-backup" /etc/cron.d/vpseal-backup 644 || true
else
    echo "   scripts/backup.env missing: backup cron not installed (see backup.env.example)"
fi

say "Automatic security updates + night reboot when required"
dpkg-reconfigure -f noninteractive unattended-upgrades >/dev/null
install_file "$HOST/apt/52vpseal-unattended-upgrades" /etc/apt/apt.conf.d/52vpseal-unattended-upgrades 644 || true

say "Done. Next: sudo $INFRA/host/wireguard/setup.sh, then $INFRA/scripts/up.sh"

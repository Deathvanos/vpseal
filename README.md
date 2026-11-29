<p align="center">
  <img src=".github/assets/vpseal.jpg" alt="vpseal mascot: a seal in a hard hat holding a network cable next to a server" width="280">
</p>

<h1 align="center">vpseal</h1>

<p align="center">
  <b>A sealed, self-maintaining home-made VPS.</b><br>
  Hardened by default, reachable by VPN for admin, updated and backed up while you sleep.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Debian-13-A81D33?logo=debian&logoColor=white" alt="Debian 13">
  <img src="https://img.shields.io/badge/Docker-Compose-2496ED?logo=docker&logoColor=white" alt="Docker Compose">
  <img src="https://img.shields.io/badge/Traefik-v3.8-24A1C1?logo=traefikproxy&logoColor=white" alt="Traefik v3.8">
  <img src="https://img.shields.io/badge/WireGuard-VPN-88171A?logo=wireguard&logoColor=white" alt="WireGuard">
  <img src="https://img.shields.io/badge/License-GPLv3-blue" alt="License GPLv3">
</p>

**vpseal** is the foundation of a small self-hosted server: a **Traefik** reverse proxy with automatic HTTPS and shared
security middlewares, custom error pages, optional admin tools reachable **only through a WireGuard VPN**,
and the whole Linux configuration of the host (firewall, SSH, fail2ban, log rotation, updates, backups),
versioned and reproducible.

Websites are separate repositories that plug into this foundation.

## Contents

- [Architecture](#architecture)
- [Related repositories](#related-repositories)
- [Repository structure](#repository-structure)
- [Requirements](#requirements)
- [Installation](#installation)
- [Configuration](#configuration)
- [Maintenance](#maintenance)
- [Security](#security)
- [License](#license)

## Architecture

```mermaid
flowchart LR
    internet((Internet)) -->|"80 / 443 (TCP + UDP)"| traefik
    vpn((WireGuard VPN<br/>10.8.0.0/24)) -->|admin pages| traefik

    subgraph server [Server]
        traefik[Traefik]
        traefik -->|proxy network| websites["Websites<br/>vpseal-shore · vpseal-island · …"]
        traefik -->|proxy network| errors[Error pages]
        traefik -->|admin network| admin["Admin tools<br/>dozzle · grafana · prometheus · portainer"]
        traefik -.->|"socket network (internal)"| socketproxy[Socket proxy<br/>read-only]
        socketproxy -.-> docker[(Docker API)]
    end
```

| Path on the server | Content | Backed up |
|---|---|---|
| `/srv/vpseal` | this repository + `.env` + `scripts/backup.env` | `.env` files only |
| `/srv/website/<name>` | one repository per website (+ its `.env`) | `.env` files only |
| `/var/vpseal/data` | persistent data (certificates, databases, dashboards) | **yes** |
| `/var/vpseal/log` | logs (rotated) | no |
| `/var/vpseal/sftp` | ephemeral SFTP uploads (photos in RAM) | no |
| `/var/vpseal/backups` | encrypted archives before upload | — |
| `/etc` | copies of `host/`: never edited by hand, edit the repo and re-install | in git |

**Rule:** `/srv` only contains what `git clone` gives + `.env` files. Everything generated at runtime lives in
`/var/vpseal`. A new server is `git clone` + `.env` + (optionally) a data restore.

## Related repositories

| Repository | Role | URL |
|---|---|---|
| **vpseal** | this repository: reverse proxy, admin tools, host configuration | — |
| [vpseal-shore](https://github.com/Deathvanos/vpseal-shore) | landing page (static website) | `cm-lab.online` |
| [vpseal-island](https://github.com/Deathvanos/vpseal-island) | demo website, template for a new site | `sub.cm-lab.online` |

Each website only depends on the `proxy` Docker network and on the shared middlewares defined here.

## Repository structure

```
.env.example        server settings: admin domain, admin IPs, BasicAuth, ACME email
.github/            Dependabot (monthly image upgrade pull requests), mascot
traefik/            REQUIRED  reverse proxy + shared middlewares + read-only Docker socket proxy
errors/             REQUIRED  error pages (errors@docker middleware used by the websites)
admin_website/      OPTIONAL  dozzle (logs), monitoring (prometheus + grafana), portainer (on demand)
host/               Linux config: apt, ssh, fail2ban, firewall, wireguard, logrotate, journald, docker, sysctl, cron
scripts/            init-host.sh, up.sh, update.sh, backup.sh
```

## Requirements

- A server running **Debian 13** with a public IPv4 (1 vCPU / 1 GB RAM / 10 GB disk is enough without
  the monitoring stack).
- A sudo user logged in **with an SSH key** (password login is disabled during the installation).
- A domain name with these DNS records pointing to the server:
  - one A record per website (`@`, `www`, `sub`, `photobooth`, `cercles`…);
  - **one wildcard A record `*.admin`** for every admin page (`traefik.admin.<domain>`, `dozzle.admin.<domain>`…).

## Installation

> [!NOTE]
> **Where to run the commands:** everything in this section runs **on the server**, in an SSH session
> (`ssh <user>@<server>`), as your sudo user. The only exceptions are marked **💻 on your PC**
> (exporting the backup GPG key, importing the VPN config in the WireGuard app).

Each step says what it does and why. [`scripts/init-host.sh`](scripts/init-host.sh) runs steps 2 to 6 for
you (same commands, safe to re-run); the details below let you do it, or check it, by hand.
From step 2 on, commands are run from `/srv/vpseal`.

### 1. Docker and the repository

```bash
curl -fsSL https://get.docker.com | sudo sh
sudo usermod -aG docker $USER            # log out / in afterwards (docker group = root equivalent)
sudo mkdir -p /srv/website && sudo chown -R $USER:$USER /srv
git clone https://github.com/Deathvanos/vpseal /srv/vpseal && cd /srv/vpseal
cp .env.example .env && chmod 600 .env
nano .env                                # see Configuration
```
**Why:** `/srv` only holds code and config from git; `.env` holds this server's secrets and is never committed.

### 2. Packages, host firewall, updates

```bash
sudo apt install -y ufw fail2ban iptables logrotate unattended-upgrades gnupg rclone sqlite3
sudo ufw default deny incoming && sudo ufw default allow outgoing
sudo ufw allow 22/tcp && sudo ufw allow 80/tcp && sudo ufw allow 443/tcp && sudo ufw allow 443/udp
sudo ufw --force enable
sudo dpkg-reconfigure -f noninteractive unattended-upgrades
sudo install -m 644 host/apt/52vpseal-unattended-upgrades /etc/apt/apt.conf.d/
sudo timedatectl set-timezone Europe/Paris   # cron and reboot times are local time
```
**Why:** only SSH and the web are open on the host. Security updates install themselves, and the server
reboots at 04:30 **only when an update requires it** (kernel, libc…), otherwise the fix would be installed
but not active. About 1 minute of downtime; every service comes back on its own.

### 3. Docker firewall

```bash
sudo install -m 755 host/firewall/docker-firewall.sh /usr/local/sbin/vpseal-docker-firewall
sudo install -m 644 host/firewall/vpseal-docker-firewall.service /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now vpseal-docker-firewall
```
**Why:** ports published by Docker bypass UFW. These rules (in Docker's `DOCKER-USER` chain) only let
80/tcp, 443/tcp and 443/udp reach containers from the Internet, so a port published by mistake stays
closed. They are re-applied every time Docker starts.

### 4. Docker networks and runtime folders

```bash
docker network create proxy                 # public: Traefik <-> websites
docker network create admin                 # private: Traefik <-> admin tools
docker network create --internal socket     # no Internet: Traefik/Dozzle <-> socket proxy
sudo install -d -m 755 /var/vpseal /var/vpseal/data /var/vpseal/log /var/vpseal/log/traefik /var/vpseal/sftp
sudo install -d -m 700 /var/vpseal/backups /var/vpseal/data/traefik /var/vpseal/data/portainer
sudo install -d -m 755 -o 65534 -g 65534 /var/vpseal/data/prometheus
sudo install -d -m 755 -o 472 -g 472 /var/vpseal/data/grafana
sudo install -m 600 /dev/null /var/vpseal/data/traefik/acme.json
sudo touch /var/vpseal/log/traefik/access.log
```
**Why:** separate networks mean a compromised website can reach neither the admin tools nor the Docker API.
Prometheus and Grafana run as fixed non-root UIDs.

### 5. Log rotation and system tuning

```bash
sudo install -m 644 host/logrotate/vpseal /etc/logrotate.d/vpseal
sudo install -D -m 644 host/journald/vpseal.conf /etc/systemd/journald.conf.d/vpseal.conf
sudo install -m 644 host/docker/daemon.json /etc/docker/daemon.json   # merge by hand if it exists
sudo install -m 644 host/sysctl/99-vpseal.conf /etc/sysctl.d/99-vpseal.conf
sudo install -m 644 host/cron/vpseal-update /etc/cron.d/vpseal-update       # weekly image patches
sudo systemctl restart systemd-journald docker && sudo sysctl --system
```
**Why:** the disk is small, nothing may grow forever.

| Log | Rotation |
|---|---|
| `docker logs` of every container | `daemon.json`: 3 × 10 MB per container |
| `/var/vpseal/log/traefik/access.log` | logrotate: daily, 14 days, compressed, USR1 sent to Traefik |
| `/var/vpseal/log/backup.log`, `update.log` | logrotate: weekly, 8 weeks |
| systemd journal | 200 MB max, 1 month |
| application logs (e.g. cercles) | rotated by the application itself |

`vm.swappiness=1` keeps RAM-only data (photobooth tmpfs) out of swap as much as possible.

### 6. SSH hardening and fail2ban

> [!WARNING]
> Check first that `ssh <server>` works **with your key**: password login is disabled by this step.

```bash
sudo install -m 644 host/ssh/10-vpseal-hardening.conf /etc/ssh/sshd_config.d/
sudo sshd -t && sudo systemctl reload ssh
sudo install -m 644 host/fail2ban/filter.d/*.conf /etc/fail2ban/filter.d/
sudo install -m 644 host/fail2ban/jail.d/*.local /etc/fail2ban/jail.d/
sudo install -D -m 644 host/fail2ban/after-docker.conf /etc/systemd/system/fail2ban.service.d/after-docker.conf
printf '[DEFAULT]\nignoreip = 127.0.0.1/8 ::1 <ADMIN_IPS and FAIL2BAN_IGNORE_IPS, space-separated>\n' \
  | sudo tee /etc/fail2ban/jail.d/01-vpseal-ignoreip.local
sudo systemctl daemon-reload && sudo systemctl enable --now fail2ban && sudo systemctl restart fail2ban
```
**Why:** key-only SSH, no root login. fail2ban bans brute force on SSH (24 h), on the websites (many
4xx in Traefik's log, 1 h) and scanners asking for secret files or CMS paths (2 requests, 1 week). The Traefik jails ban in `DOCKER-USER`, otherwise it would have no effect on
containers. Admin IPs are never banned.

### 7. VPN for the admin pages (WireGuard)

```bash
sudo host/wireguard/setup.sh             # wg0 = 10.8.0.1, UDP 51820, DNS for ADMIN_DOMAIN on the VPN only
sudo host/wireguard/add-peer.sh pc       # prints the config -> 💻 paste it in the WireGuard app on your PC
sudo host/wireguard/add-peer.sh phone    # prints a QR code  -> 📱 scan it with the WireGuard app on your phone
```
**Why:** admin pages only accept `10.8.0.0/24` (`ADMIN_IPS`). From the Internet they answer 403; with the
VPN on, they work from anywhere, whatever your IP. Only traffic to `10.8.0.0/24` goes through the VPN.
While connected, the VPN DNS answers `10.8.0.1` for every `*.ADMIN_DOMAIN` name and forwards the rest,
so a new admin tool needs no DNS change.

### 8. Start the services

```bash
scripts/up.sh                     # core only: socket proxy + traefik + errors (recommended on 1 GB RAM)
scripts/up.sh --admin dozzle       # core + only the admin tools you name
scripts/up.sh --admin              # core + every admin tool except portainer
```
Or by hand, in this order:
```bash
cd /srv/vpseal/traefik && docker compose --env-file /srv/vpseal/.env up -d
cd /srv/vpseal/errors  && docker compose up -d
cd /srv/vpseal/admin_website/dozzle     && docker compose --env-file /srv/vpseal/.env up -d   # optional
cd /srv/vpseal/admin_website/monitoring && docker compose --env-file /srv/vpseal/.env up -d   # optional
```
**Why this order:** Traefik first (it owns the shared middlewares and the certificates), then the error
pages (websites depend on `errors@docker`), then admin tools and websites in any order.

Admin tools are **optional and off by default**: on a 1 GB RAM server, Prometheus + Grafana alone take
250-450 MB. Start them only when you need them, and stop them afterwards (`docker compose down` in their
folder). Grafana: change the default `admin/admin` password on first login.

### 9. Backup

💻 **On your PC**: export the public key and copy it to the server (the private key stays in your password manager)
```bash
gpg --armor --export backup@example.com > backup-public.asc
scp backup-public.asc <user>@<server>:/tmp/
```
On the server:
```bash
sudo gpg --import /tmp/backup-public.asc && rm /tmp/backup-public.asc
sudo rclone config                                            # remote "gdrive", type drive, scope drive.file
cp scripts/backup.env.example scripts/backup.env && chmod 600 scripts/backup.env && nano scripts/backup.env
sudo install -m 644 host/cron/vpseal-backup /etc/cron.d/vpseal-backup     # every Sunday at 03:30
sudo scripts/backup.sh                                        # first run, then RESTORE it on your PC to check
```
**What is backed up:** the `.env` files of `/srv` and `/var/vpseal/data` (SQLite databases copied safely),
except Prometheus. Encrypted with your **public** GPG key: the server can write backups but never read
them. Uploaded with rclone, weekly, 90 days kept remotely (~13 backups), 15 days locally.

### 10. Websites

Clone each website into `/srv/website/<name>` and follow its README.

## Configuration

`/srv/vpseal/.env` (from [`.env.example`](.env.example)), shared by every compose file of this repository:

| Variable | Example | Role |
|---|---|---|
| `ADMIN_DOMAIN` | `admin.example.com` | admin pages are `<tool>.ADMIN_DOMAIN` |
| `ACME_EMAIL` | `you@example.com` | Let's Encrypt account (expiry notices) |
| `ADMIN_IPS` | `10.8.0.0/24` | sources allowed on admin pages (VPN; optionally a **fixed** home IP as fallback, never a mobile IP), never banned by fail2ban |
| `FAIL2BAN_IGNORE_IPS` | `203.0.113.10` | extra IPs fail2ban never bans (e.g. your home connection when testing `/.env`-like paths); **no** admin access. Optional. After a change: `sudo scripts/init-host.sh` |
| `BASICAUTH_USERS` | `'admin:$2y$12$…'` | `htpasswd -nbBC 12 admin 'password'`, **single quotes** required |

### Shared middlewares

| Name | Role | Used by |
|---|---|---|
| `secure-headers` | HSTS (preload), nosniff, frame deny, referrer, permissions policy | all |
| `blocked-paths` | answers 404 to scanner paths: hidden files (`/.env*`, `/.git`, `/.vscode`…), any `*.php`, secret/backup files (`*.env`, `*.sql`, `*.bak`, `*.key`…), CMS/admin tools (`wp-*`, `phpmyadmin`, `cgi-bin`, `vendor`…) | all |
| `rate-limit` | 10 req/s, burst 20 per IP | all |
| `compress` | gzip / brotli | websites |
| `static-cache` | `Cache-Control: public, max-age=3600` | static websites |
| `static-csp` | strict Content-Security-Policy: scripts only from the site's own files + the error pages' inline scripts (by hash), fonts self-hosted (no request to Google or any other site) | static websites (no inline scripts) |
| `errors@docker` | custom error pages | websites |
| `ip-whitelist`, `auth`, `no-robots`, `no-cache` | admin access | admin tools |

## Maintenance

### Automatic

| What | How | Your work |
|---|---|---|
| Debian security updates | `unattended-upgrades` (daily) + reboot at 04:30 when required | none |
| Docker image **patches** | minor tags (`traefik:v3.8`, `nginx:1.31-alpine`, `grafana:13.3`, `dozzle:v11.5`) pulled **every Monday at 04:00** by [`scripts/update.sh`](scripts/update.sh), running projects only, old images pruned | none |
| Docker image **upgrades** (new minor/major) | **Dependabot** opens one pull request per month ([`.github/dependabot.yml`](.github/dependabot.yml)) | read the release notes, merge, deploy |
| Pinned images (`socket-proxy`, `prometheus`, `node-exporter`, `portainer`) | no minor tag published: Dependabot only | same |

Read the [Traefik migration notes](https://doc.traefik.io/traefik/migrate/v3/) before merging a Traefik
minor upgrade.

### Night maintenance window (Europe/Paris)

| When | What | Impact |
|---|---|---|
| Sunday 03:30 | encrypted backup | none |
| Monday 04:00 | Docker image patches | a few seconds per restarted container |
| Every day 04:30, only if needed | Debian reboot after a kernel/system update | about 1 minute |

### Day-to-day tasks

| Task | Command |
|---|---|
| Deploy a change | `git push` from your PC, then on the server `git pull && scripts/up.sh` (add `--admin <tool>` for running admin tools) |
| Add an admin tool | new folder `admin_website/<tool>/docker-compose.yml` (router on `<tool>.${ADMIN_DOMAIN}`, middlewares `ip-whitelist,…`), then `scripts/up.sh --admin <tool>` |
| Remove an admin tool | `docker compose down` in its folder, delete the folder |
| Use Portainer | `scripts/up.sh --admin portainer`, then `docker compose down` in its folder when done |
| Add / remove a VPN device | `sudo host/wireguard/add-peer.sh <name>` / `--remove <name>` |
| Change admin IPs or password | edit `.env`, then `scripts/up.sh` and `sudo scripts/init-host.sh` (fail2ban whitelist) |
| Edit a `<script>` in `errors/html` | recompute the CSP hashes and update `static-csp` in `traefik/docker-compose.yml`: in `/srv/vpseal`, run `python3 -c "import re,hashlib,base64,glob;print(sorted({\"'sha256-\"+base64.b64encode(hashlib.sha256(m.encode()).digest()).decode()+\"'\" for f in glob.glob('errors/html/*.html') for m in re.findall(r'<script>(.*?)</script>',open(f,encoding='utf-8').read(),re.S)}))"` |
| Apply a change of `host/` | `sudo scripts/init-host.sh` (only changed files are rewritten) |
| Patch images now | `sudo scripts/update.sh` (log: `/var/vpseal/log/update.log`) |
| Back up now | `sudo scripts/backup.sh` (log: `/var/vpseal/log/backup.log`) |
| Restore a backup (on your PC) | `gpg --decrypt backup-YYYY-MM-DD.tar.gz.gpg \| tar -xzf - -C <folder>` |

### Checks

```bash
docker ps
sudo iptables -nL VPSEAL-DOCKER                    # Docker firewall
sudo fail2ban-client status traefik
sudo logrotate -d /etc/logrotate.d/vpseal
sudo wg show                                    # VPN peers
free -h && df -h / && docker system df          # resources
```

## Security

- HTTPS only, HSTS preload, HTTP/3, dangerous encoded characters rejected.
- Only Traefik publishes ports; the Docker firewall drops anything else, even if published by mistake.
- Admin pages: WireGuard VPN only + BasicAuth (bcrypt 12) or the tool's own login, no indexing, no cache.
- Traefik and Dozzle reach Docker through a **read-only socket proxy** on an internal network.
- Portainer is the only tool with full Docker access (root equivalent): started on demand only.
- `exposedByDefault=false`: a container is public only if it opts in.
- fail2ban on SSH and Traefik (general errors + a fast lane for scanners); key-only SSH, no root login; automatic security updates and reboots.
- Secrets only in `.env` files (never committed) and encrypted backups.

## License

Copyright © 2026 Deathvanos.

vpseal is free software, released under the **GNU General Public License v3.0**: you may use, study,
share and modify it, and any distributed modified version must be released under the same license,
with its source code. See [LICENSE](LICENSE).

Docker images used by the compose files (Traefik, nginx, Grafana…) keep their own licenses.

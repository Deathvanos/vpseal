#!/usr/bin/env bash
# Weekly automatic security updates of the Docker images (cron: host/cron/vpseal-update).
#
#   sudo /srv/vpseal/scripts/update.sh
#
# Images use "minor" tags (traefik:v3.8, nginx:1.30-alpine, grafana:13.3...): pulling them only brings
# PATCH releases (bug and security fixes), never a new minor/major version.
# Minor/major upgrades come as Dependabot pull requests on GitHub: merge, then deploy.
#
# Only projects that are currently running are updated (an admin service you stopped stays stopped).
set -euo pipefail

INFRA=/srv/vpseal
log() { echo "[$(date '+%F %T')] $*"; }

update() {  # dir [extra compose args...]
    local dir=$1; shift
    [[ -f "$dir/docker-compose.yml" ]] || return 0
    if [[ -z "$(cd "$dir" && docker compose "$@" ps -q 2>/dev/null)" ]]; then
        log "skip $dir (not running)"; return 0
    fi
    log "update $dir"
    (cd "$dir" && docker compose "$@" pull --quiet --ignore-buildable && docker compose "$@" up -d)
}

log "Start"
update "$INFRA/traefik" --env-file "$INFRA/.env"
update "$INFRA/errors"
for d in "$INFRA"/admin_website/*/; do update "${d%/}" --env-file "$INFRA/.env"; done
for d in /srv/website/*/; do update "${d%/}"; done

# Free the disk: remove old image layers no longer used by any container
docker image prune -f >/dev/null
log "Done"

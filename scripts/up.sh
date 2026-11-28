#!/usr/bin/env bash
# Starts / updates vpseal (README step 8). Uses /srv/vpseal/.env for every compose file.
#
#   up.sh                              required core: traefik (+ socket proxy) + errors
#   up.sh --admin                      core + every admin_website service except on-demand ones
#   up.sh --admin dozzle portainer     core + only those
set -euo pipefail
INFRA="$(cd "$(dirname "$0")/.." && pwd)"
ON_DEMAND=" portainer "   # full Docker access: only started when explicitly named

[[ -f "$INFRA/.env" ]] || { echo "$INFRA/.env missing (copy .env.example)" >&2; exit 1; }

up() {
    echo "==> $1"
    (cd "$INFRA/$1" && docker compose --env-file "$INFRA/.env" up -d --remove-orphans)
}

up traefik
up errors

if [[ "${1:-}" == "--admin" ]]; then
    shift
    if (( $# )); then
        for s in "$@"; do up "admin_website/$s"; done
    else
        for d in "$INFRA"/admin_website/*/; do
            s=$(basename "$d")
            [[ "$ON_DEMAND" == *" $s "* ]] && { echo "==> admin_website/$s skipped (on demand: up.sh --admin $s)"; continue; }
            up "admin_website/$s"
        done
    fi
fi

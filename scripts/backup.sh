#!/usr/bin/env bash
# Encrypted backup of what cannot be recreated: the .env files of /srv + /var/vpseal/data (except prometheus).
# Code is in git, logs and photos are ephemeral: not backed up.
#
#   sudo /srv/vpseal/scripts/backup.sh       (cron: host/cron/vpseal-backup)
#
# Restore (on your PC, with the private key from KeePass):
#   gpg --decrypt backup-YYYY-MM-DD.tar.gz.gpg | tar -xzf - -C <folder>
set -euo pipefail
umask 077

CONF="$(dirname "$0")/backup.env"
[[ -f "$CONF" ]] || { echo "$CONF missing (see backup.env.example)" >&2; exit 1; }
# shellcheck source=/dev/null
source "$CONF"
: "${GPG_RECIPIENT:?}" "${KEEP_LOCAL_DAYS:=15}" "${KEEP_REMOTE_DAYS:=90}" "${RCLONE_REMOTE:=}"

DEST=/var/vpseal/backups
STAMP=$(date +%Y-%m-%d)
OUT="$DEST/backup-$STAMP.tar.gz.gpg"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

log() { echo "[$(date '+%F %T')] $*"; }

# Consistent copy of SQLite databases (a raw copy of a database being written can be corrupt).
# Restore: rename <name>.db.sqlite-backup to <name>.db
mkdir -p "$STAGE/sqlite"
while IFS= read -r -d '' db; do
    mkdir -p "$STAGE/sqlite$(dirname "$db")"
    sqlite3 "$db" ".backup '$STAGE/sqlite$db.sqlite-backup'"
done < <(find /var/vpseal/data -name '*.db' -type f -print0)

# Files to back up (paths relative to /)
mapfile -t FILES < <(find /srv -type f \( -name '.env' -o -name 'backup.env' \) -not -path '*/.git/*' -printf 'srv/%P\n')
FILES+=("var/vpseal/data")

# Archive -> encrypted on the fly (no plaintext copy on disk)
tar -czf - \
    --exclude='var/vpseal/data/prometheus' \
    --exclude='*.db' --exclude='*.db-wal' --exclude='*.db-shm' \
    -C / "${FILES[@]}" \
    -C "$STAGE" sqlite \
| gpg --batch --yes --trust-model always --encrypt --recipient "$GPG_RECIPIENT" --output "$OUT"

log "Local backup: $OUT ($(du -h "$OUT" | cut -f1))"

if [[ -n "$RCLONE_REMOTE" ]]; then
    rclone copy "$OUT" "$RCLONE_REMOTE/"
    rclone delete --min-age "${KEEP_REMOTE_DAYS}d" --include 'backup-*.tar.gz.gpg' "$RCLONE_REMOTE/"
    log "Uploaded to $RCLONE_REMOTE"
fi

find "$DEST" -name 'backup-*.tar.gz.gpg' -mtime +"$KEEP_LOCAL_DAYS" -delete
log "Done"

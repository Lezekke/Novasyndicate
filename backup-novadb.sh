#!/bin/bash
# Sauvegarde quotidienne de la base novadb (pg_dump, format custom compresse).
# - Un fichier horodate par execution dans /var/backups/postgresql
# - Retention : les sauvegardes de plus de 7 jours sont supprimees
# - Journal : /var/backups/postgresql/backup.log
# A executer avec l'utilisateur postgres (planification dans /etc/cron.d/novadb).
set -euo pipefail

DB="novadb"
DEST="/var/backups/postgresql"
KEEP_DAYS=7
STAMP=$(date +%Y%m%d-%H%M%S)
FILE="$DEST/${DB}-${STAMP}.dump"
LOG="$DEST/backup.log"

mkdir -p "$DEST"
log() { echo "$(date '+%F %T') $*" >> "$LOG"; }

if pg_dump -Fc -f "$FILE" "$DB"; then
    log "OK    $FILE ($(du -h "$FILE" | cut -f1))"
else
    log "ERREUR sauvegarde de $DB"
    exit 1
fi

# Retention
find "$DEST" -name "${DB}-*.dump" -mtime +"$KEEP_DAYS" -delete
log "INFO  retention : fichiers de plus de $KEEP_DAYS jours supprimes"

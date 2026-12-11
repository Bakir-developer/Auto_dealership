#!/usr/bin/env bash
# Бэкап PostgreSQL из контейнера db в ./backups (формат custom, восстановление через pg_restore).
# Бэкапы старше KEEP_DAYS (по умолчанию 14) дней удаляются.
# cron (ежедневно в 03:00):
#   0 3 * * * cd /home/ubuntu/Auto_salon && bash scripts/backup_db.sh >> /home/ubuntu/backup_db.log 2>&1
set -euo pipefail

cd "$(dirname "$0")/.."

BACKUP_DIR="./backups"
KEEP_DAYS="${KEEP_DAYS:-14}"
FILE="$BACKUP_DIR/auto_salon_$(date +%Y%m%d_%H%M%S).dump"

mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"

# пользователь и БД берутся из окружения контейнера db — пароль в командную строку не попадает
if ! docker compose -f docker-compose.yml exec -T db sh -c 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc' > "$FILE.tmp"; then
    rm -f "$FILE.tmp"
    echo "$(date '+%F %T') ОШИБКА: pg_dump не выполнен" >&2
    exit 1
fi
mv "$FILE.tmp" "$FILE"
chmod 600 "$FILE"

find "$BACKUP_DIR" -maxdepth 1 -type f -name 'auto_salon_*.dump' -mtime +"$KEEP_DAYS" -delete

echo "$(date '+%F %T') бэкап готов: $FILE"

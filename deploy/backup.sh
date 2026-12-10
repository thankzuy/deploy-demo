#!/usr/bin/env bash
# Runs ON THE SERVER, daily via cron (set up by setup-server.sh).
# Saves a compressed dump of the database and deletes dumps older than a week.
#
# Restore one (run in /opt/app):
#   gunzip -c backups/db-YYYY-MM-DD_HHMM.sql.gz | docker compose exec -T db psql -U app -d app
#
# These backups sit on the same server as the database. For real safety,
# also copy them somewhere else (for example with rclone to S3 or Backblaze B2).
set -euo pipefail

KEEP_DAYS=7
cd "$(dirname "$0")"
mkdir -p backups

file="backups/db-$(date +%Y-%m-%d_%H%M).sql.gz"
trap 'rm -f "$file.partial"' EXIT # never leave a half-written backup behind

# --clean --if-exists: the dump replaces existing tables when restored
docker compose exec -T db pg_dump --username app --dbname app --clean --if-exists |
  gzip >"$file.partial"
mv "$file.partial" "$file"

find backups -name 'db-*.sql.gz' -mtime +"$KEEP_DAYS" -delete
echo "$(date '+%F %T') saved $file ($(du -h "$file" | cut -f1))"

#!/bin/sh
# Respaldo diario (cron del usuario deploy; el servidor está en UTC):
#   0 9 * * * /home/deploy/nutrilin/deploy/backup.sh >> /home/deploy/nutrilin-data/backups/backup.log 2>&1
# Conserva 30 copias en /home/deploy/nutrilin-data/backups.
set -e
docker exec nutrilin python manage.py backup /data/backups
ls -1t /home/deploy/nutrilin-data/backups/nutrilin-*.db | tail -n +31 | xargs -r rm --

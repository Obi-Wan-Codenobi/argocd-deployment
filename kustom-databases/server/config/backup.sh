#!/bin/sh
set -eu

: "${PGHOST:?}" "${PGUSER:?}" "${PGPASSWORD:?}"
export PGHOST PGUSER PGPASSWORD
keep=${KEEP:-7}
stamp=$(date -u +%Y%m%dT%H%M%SZ)

for db in portfolio trading_back_testing; do
  tmp="/backups/.$db-$stamp.partial"
  pg_dump -Fc -d "$db" -f "$tmp"
  mv "$tmp" "/backups/$db-$stamp.dump"
  ls -1t /backups/"$db"-*.dump | tail -n +$((keep + 1)) | xargs -r rm -f
  echo "backed up $db"
done

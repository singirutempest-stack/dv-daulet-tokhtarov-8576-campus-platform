#!/usr/bin/env bash
# Restores the app database from a dump in Cloud Storage (the latest one by default).
# Drops and recreates the dumped objects in one transaction, owners and grants included.
set -euo pipefail

usage() { echo "usage: $0 <namespace> <bucket> [gs://bucket/postgres/<file>.dump]" >&2; exit 2; }
[ $# -ge 2 ] && [ $# -le 3 ] || usage
NS="$1" BUCKET="$2"
POD="${PG_POD:-dv-daulet-tokhtarov-8576-postgres-0}"
DB="${PG_DB:-campus}"
# names carry a UTC timestamp, so the last one in sort order is the newest
OBJ="${3:-$(gcloud storage ls "gs://$BUCKET/postgres/" | sort | tail -n 1)}"
[ -n "$OBJ" ] || { echo "no backups in gs://$BUCKET/postgres/" >&2; exit 1; }

echo "restoring $OBJ into $NS/$POD database $DB"
gcloud storage cat "$OBJ" |
  kubectl -n "$NS" exec -i "$POD" -c postgres -- pg_restore -U postgres -d "$DB" --clean --if-exists --single-transaction
echo "restore ok"

#!/usr/bin/env bash
# Streams a pg_dump of the app database from the PostgreSQL pod to Cloud Storage.
# The backup CronJob runs this script (google-cloud-cli image: kubectl + gcloud, Workload Identity);
# you can also run it from a laptop or Cloud Shell. Old dumps expire by the bucket lifecycle rule.
set -euo pipefail

usage() { echo "usage: $0 <namespace> <bucket>   e.g. $0 dv-daulet-tokhtarov-8576-prod dv-daulet-tokhtarov-8576-backups" >&2; exit 2; }
[ $# -eq 2 ] || usage
NS="$1" BUCKET="$2"
POD="${PG_POD:-dv-daulet-tokhtarov-8576-postgres-0}"
DB="${PG_DB:-campus}"
OBJ="gs://$BUCKET/postgres/$DB-$(date -u +%Y%m%dT%H%M%SZ).dump"

# dump to a local file first: a failed or empty dump never reaches the bucket,
# so restore.sh (which takes the newest object) cannot pick a broken one
TMP=$(mktemp)
trap 'rm -f "$TMP"' EXIT
kubectl -n "$NS" exec "$POD" -c postgres -- pg_dump -U postgres -Fc "$DB" > "$TMP"
[ -s "$TMP" ] || { echo "pg_dump produced an empty file, nothing uploaded" >&2; exit 1; }
gcloud storage cp "$TMP" "$OBJ"
echo "backup ok: $OBJ ($(stat -c %s "$TMP") bytes)"

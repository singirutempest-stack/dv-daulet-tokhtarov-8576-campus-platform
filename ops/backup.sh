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

# pipefail makes a pg_dump error fail the whole pipeline
kubectl -n "$NS" exec "$POD" -c postgres -- pg_dump -U postgres -Fc "$DB" | gcloud storage cp - "$OBJ"
size=$(gcloud storage ls -l "$OBJ" | awk 'NR==1 {print $1}')
[ "${size:-0}" -gt 0 ] || { echo "backup is empty: $OBJ" >&2; exit 1; }
echo "backup ok: $OBJ ($size bytes)"

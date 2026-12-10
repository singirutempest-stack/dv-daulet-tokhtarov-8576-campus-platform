#!/usr/bin/env bash
# Puts a first random value into every Secret Manager secret that Terraform created empty.
# Secrets that already have a version are left alone, so it is safe to run twice.
set -euo pipefail

usage() { echo "usage: $0 <project-id>" >&2; exit 2; }
[ $# -eq 1 ] || usage
PROJECT="$1"
PREFIX="${PREFIX:-dv-daulet-tokhtarov-8576}"

for name in secret-key db-postgres-password db-admin-password db-app-rw-password db-app-ro-password grafana-admin-password; do
  id="$PREFIX-$name"
  if [ -n "$(gcloud secrets versions list "$id" --project "$PROJECT" --limit 1 --format='value(name)')" ]; then
    echo "skip $id (has a version)"; continue
  fi
  # 32+ chars of letters and digits: passes passwordcheck (min 15, letters + non-letters)
  python3 -c 'import secrets; print(secrets.token_hex(4) + "Aa" + secrets.token_urlsafe(32).replace("-", "x").replace("_", "y"), end="")' |
    gcloud secrets versions add "$id" --project "$PROJECT" --data-file=- >/dev/null
  echo "set  $id"
done

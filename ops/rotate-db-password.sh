#!/usr/bin/env bash
# Rotates the app_rw password: PostgreSQL -> Secret Manager -> External Secrets -> app pods.
# Pods that are already connected keep working; new pods start with the new password.
set -euo pipefail

usage() { echo "usage: $0 <namespace> <project-id>" >&2; exit 2; }
[ $# -eq 2 ] || usage
NS="$1" PROJECT="$2"
PREFIX="${PREFIX:-dv-daulet-tokhtarov-8576}"
SECRET_ID="$PREFIX-db-app-rw-password"
POD="$PREFIX-postgres-0"

NEW=$(python3 -c 'import secrets; print("Rw" + secrets.token_hex(20))')
OLD_VERSIONS=$(gcloud secrets versions list "$SECRET_ID" --project "$PROJECT" --filter=state:enabled --format='value(name)')

printf "\\\\set pw '%s'\nALTER ROLE app_rw PASSWORD :'pw';\n" "$NEW" |
  kubectl -n "$NS" exec -i "$POD" -c postgres -- psql -U postgres -v ON_ERROR_STOP=1 -q
printf '%s' "$NEW" | gcloud secrets versions add "$SECRET_ID" --project "$PROJECT" --data-file=- >/dev/null

kubectl -n "$NS" annotate externalsecret "$PREFIX-app" force-sync="$(date +%s)" --overwrite >/dev/null
want=$(printf '%s' "$NEW" | sha256sum)
for _ in $(seq 30); do
  got=$(kubectl -n "$NS" get secret "$PREFIX-app" -o jsonpath='{.data.db-password}' | base64 -d | sha256sum)
  [ "$got" = "$want" ] && break
  sleep 2
done
[ "$got" = "$want" ] || { echo "Kubernetes Secret did not pick up the new version in 60s" >&2; exit 1; }

kubectl -n "$NS" rollout restart deployment "$PREFIX-app"
kubectl -n "$NS" rollout status deployment "$PREFIX-app" --timeout=180s
# old versions count against the 6 free active versions
for v in $OLD_VERSIONS; do gcloud secrets versions disable "$v" --secret "$SECRET_ID" --project "$PROJECT" --quiet >/dev/null; done
echo "rotated $SECRET_ID; old versions disabled: ${OLD_VERSIONS:-none}"

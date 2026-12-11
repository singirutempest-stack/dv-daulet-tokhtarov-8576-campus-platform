#!/usr/bin/env bash
# Rotates the app_rw password: PostgreSQL -> Secret Manager -> External Secrets -> app pods.
# staging and prod read the same Secret Manager entry, so the new password goes into the
# PostgreSQL of every namespace that syncs it; rotating only one broke the other.
# Pods that are already connected keep working; new pods start with the new password.
set -euo pipefail

usage() { echo "usage: $0 <project-id> [namespace ...]   default: every namespace with the app ExternalSecret" >&2; exit 2; }
[ $# -ge 1 ] || usage
PROJECT="$1"; shift
PREFIX="${PREFIX:-dv-daulet-tokhtarov-8576}"
SECRET_ID="$PREFIX-db-app-rw-password"
POD="$PREFIX-postgres-0"
# shellcheck disable=SC2207 # namespace names have no spaces
NAMESPACES=("$@")
[ ${#NAMESPACES[@]} -gt 0 ] || NAMESPACES=($(kubectl get externalsecret -A --field-selector "metadata.name=$PREFIX-app" -o jsonpath='{.items[*].metadata.namespace}'))
[ ${#NAMESPACES[@]} -gt 0 ] || { echo "no namespace has ExternalSecret $PREFIX-app" >&2; exit 1; }
echo "namespaces: ${NAMESPACES[*]}"

NEW=$(python3 -c 'import secrets; print("Rw" + secrets.token_hex(20))')
OLD_VERSIONS=$(gcloud secrets versions list "$SECRET_ID" --project "$PROJECT" --filter=state:enabled --format='value(name)')

for ns in "${NAMESPACES[@]}"; do
  printf "\\\\set pw '%s'\nALTER ROLE app_rw PASSWORD :'pw';\n" "$NEW" |
    kubectl -n "$ns" exec -i "$POD" -c postgres -- psql -U postgres -v ON_ERROR_STOP=1 -q
done
printf '%s' "$NEW" | gcloud secrets versions add "$SECRET_ID" --project "$PROJECT" --data-file=- >/dev/null

want=$(printf '%s' "$NEW" | sha256sum)
for ns in "${NAMESPACES[@]}"; do
  kubectl -n "$ns" annotate externalsecret "$PREFIX-app" force-sync="$(date +%s)" --overwrite >/dev/null
  for _ in $(seq 30); do
    got=$(kubectl -n "$ns" get secret "$PREFIX-app" -o jsonpath='{.data.db-password}' | base64 -d | sha256sum)
    [ "$got" = "$want" ] && break
    sleep 2
  done
  [ "$got" = "$want" ] || { echo "$ns: Kubernetes Secret did not pick up the new version in 60s" >&2; exit 1; }
  kubectl -n "$ns" rollout restart deployment "$PREFIX-app"
  kubectl -n "$ns" rollout status deployment "$PREFIX-app" --timeout=180s
done
# old versions count against the 6 free active versions
for v in $OLD_VERSIONS; do gcloud secrets versions disable "$v" --secret "$SECRET_ID" --project "$PROJECT" --quiet >/dev/null; done
echo "rotated $SECRET_ID in ${NAMESPACES[*]}; old versions disabled: ${OLD_VERSIONS:-none}"

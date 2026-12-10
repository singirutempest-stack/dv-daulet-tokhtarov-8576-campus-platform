#!/usr/bin/env bash
# One-time cluster setup after "terraform apply" (and again after destroy + apply):
# namespaces, CI RBAC, External Secrets Operator and the store that points to Secret Manager.
# Needs: gcloud (logged in as project owner), kubectl, helm.
set -euo pipefail

usage() { echo "usage: $0 <project-id>   (run from the repo root)" >&2; exit 2; }
[ $# -eq 1 ] || usage
PROJECT="$1"
PREFIX=dv-daulet-tokhtarov-8576
ZONE="${ZONE:-us-central1-a}"
CI_SA="$PREFIX-ci@$PROJECT.iam.gserviceaccount.com"

gcloud container clusters get-credentials "$PREFIX-gke" --zone "$ZONE" --project "$PROJECT" --dns-endpoint

kubectl apply -f k8s/platform/namespaces.yaml -f k8s/platform/ci-rbac.yaml
for ns in "$PREFIX-prod" "$PREFIX-staging"; do
  kubectl -n "$ns" create rolebinding "$PREFIX-ci-admin" --clusterrole=admin --user="$CI_SA" --dry-run=client -o yaml | kubectl apply -f -
  kubectl -n "$ns" create rolebinding "$PREFIX-ci-crds" --clusterrole="$PREFIX-ci-crds" --user="$CI_SA" --dry-run=client -o yaml | kubectl apply -f -
done

helm repo add external-secrets https://charts.external-secrets.io >/dev/null
helm repo update >/dev/null
# shortcut: chart versions are not pinned; after the first install, pin them from `helm list -A`
helm upgrade --install "$PREFIX-eso" external-secrets/external-secrets -n "$PREFIX-eso" \
  -f k8s/platform/eso-values.yaml --wait --timeout 10m
sed "s/PROJECT_ID/$PROJECT/" k8s/platform/cluster-secret-store.yaml | kubectl apply -f -

kubectl wait clustersecretstore "$PREFIX-gcp" --for=condition=Ready --timeout=120s
echo "platform ready: namespaces, CI RBAC, External Secrets"

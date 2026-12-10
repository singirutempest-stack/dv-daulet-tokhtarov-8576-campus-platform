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

# --- monitoring: Prometheus, Alertmanager, Grafana (kube-prometheus-stack) ---
MON="$PREFIX-mon"
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts >/dev/null
helm repo update >/dev/null
kubectl apply -f monitoring/grafana-secret.yaml
kubectl -n "$MON" wait externalsecret "$PREFIX-grafana" --for=condition=Ready --timeout=120s
helm upgrade --install "$PREFIX-kps" prometheus-community/kube-prometheus-stack -n "$MON" \
  -f monitoring/kps-values.yaml --wait --timeout 15m
kubectl apply -f monitoring/alerts.yaml
kubectl -n "$MON" create configmap "$PREFIX-dashboards" --from-file=monitoring/dashboards/ --dry-run=client -o yaml |
  kubectl label --local -f - grafana_dashboard=1 -o yaml | kubectl apply -f -
echo "monitoring ready: kubectl -n $MON port-forward svc/$PREFIX-grafana 3000:80"

# --- logging: Loki (7 day retention) + Alloy ---
helm repo add grafana https://grafana.github.io/helm-charts >/dev/null
helm repo update >/dev/null
helm upgrade --install "$PREFIX-loki" grafana/loki -n "$MON" -f monitoring/loki-values.yaml --wait --timeout 10m
helm upgrade --install "$PREFIX-alloy" grafana/alloy -n "$MON" -f monitoring/alloy-values.yaml \
  --set-file alloy.configMap.content=monitoring/alloy-config.alloy --wait --timeout 5m
echo "logging ready: Grafana > Explore > Loki > {namespace=\"$PREFIX-prod\"} | json | request_id=\"<id>\""

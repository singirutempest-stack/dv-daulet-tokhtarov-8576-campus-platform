#!/usr/bin/env bash
# Stops everything that costs money between sessions: the GKE cluster (with the load balancer
# and disks that Kubernetes created), Cloud NAT and the ops VM. VPC, IAM, the Workload Identity
# pool, the registry, buckets and secrets stay (a deleted WIF pool ID is reserved for 30 days).
# Bring it back with ops/up.sh. Run from the repo root.
set -euo pipefail

usage() { echo "usage: $0 <project-id>" >&2; exit 2; }
[ $# -eq 1 ] || usage
export CLOUDSDK_CORE_PROJECT="$1"
PFX=dv-daulet-tokhtarov-8576

date -u +"teardown started %FT%TZ"
if kubectl get ns "$PFX-prod" >/dev/null 2>&1; then
  curl -s --max-time 5 "http://$(kubectl -n "$PFX-prod" get ingress "$PFX-app" -o jsonpath='{.status.loadBalancer.ingress[0].ip}')/info" || true; echo
  # namespaces first: GKE deletes the Ingress load balancer and the PVC disks it created outside Terraform.
  # External Secrets goes last: its controller removes the finalizers on the ExternalSecrets in the
  # other namespaces, and with the controller gone first those namespaces hang in Terminating.
  kubectl delete namespace "$PFX-prod" "$PFX-staging" "$PFX-mon" --ignore-not-found --timeout=10m
  kubectl delete namespace "$PFX-eso" --ignore-not-found --timeout=5m
fi
for _ in $(seq 30); do
  [ -z "$(gcloud compute forwarding-rules list --format='value(name)')" ] && break
  sleep 10
done

terraform -chdir=infra destroy -input=false -auto-approve -no-color \
  -target=google_container_cluster.main -target=google_compute_router_nat.nat -target=google_compute_instance.ops \
  -target=google_compute_global_address.ingress | tail -3

echo "--- left over (each list must be empty)"
gcloud container clusters list
gcloud compute instances list
gcloud compute forwarding-rules list
gcloud compute disks list
gcloud compute addresses list
gcloud compute routers nats list --router "$PFX-router" --region us-central1 2>/dev/null || true
date -u +"teardown finished %FT%TZ"

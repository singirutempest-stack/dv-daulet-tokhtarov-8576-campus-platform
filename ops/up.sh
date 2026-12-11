#!/usr/bin/env bash
# Whole platform from zero: GCP project, state bucket, budget, Terraform, secrets,
# cluster platform and GitHub repository variables. Run from the repo root in Cloud Shell
# (it has gcloud, terraform, kubectl, helm and gh). Safe to run again.
set -euo pipefail

usage() { echo "usage: $0 <project-id> <billing-account-id> <owner/repo>" >&2; exit 2; }
[ $# -eq 3 ] || usage

# Terraform must use the Cloud Shell credentials, which renew themselves. A token exported by hand
# expires after an hour, in the middle of the cluster build, and leaves the state unsaved.
if [ -n "${GOOGLE_OAUTH_ACCESS_TOKEN:-}" ]; then echo "unset GOOGLE_OAUTH_ACCESS_TOKEN first" >&2; exit 1; fi
gcloud auth print-access-token >/dev/null || { echo "gcloud has no valid credentials: reload Cloud Shell and click Authorize" >&2; exit 1; }
PROJECT="$1" BILLING="$2" REPO="$3"
export CLOUDSDK_CORE_PROJECT="$PROJECT"

if ! gcloud projects describe "$PROJECT" >/dev/null 2>&1; then
  gcloud projects create "$PROJECT" --name=dv-daulet-tokhtarov-8576
fi
gcloud billing projects link "$PROJECT" --billing-account="$BILLING" >/dev/null
gcloud services enable cloudresourcemanager.googleapis.com serviceusage.googleapis.com billingbudgets.googleapis.com storage.googleapis.com

if ! gcloud storage buckets describe "gs://$PROJECT-tfstate" >/dev/null 2>&1; then
  gcloud storage buckets create "gs://$PROJECT-tfstate" --location=us-central1 --uniform-bucket-level-access --public-access-prevention
  gcloud storage buckets update "gs://$PROJECT-tfstate" --versioning
fi
if [ -z "$(gcloud billing budgets list --billing-account="$BILLING" --filter="displayName=dv-daulet-tokhtarov-8576-budget" --format='value(name)' 2>/dev/null)" ]; then
  gcloud billing budgets create --billing-account="$BILLING" --billing-project="$PROJECT" \
    --display-name=dv-daulet-tokhtarov-8576-budget --budget-amount=30USD --filter-projects="projects/$PROJECT" \
    --threshold-rule=percent=0.5 --threshold-rule=percent=0.9 --threshold-rule=percent=1.0 ||
    echo "WARN: budget not created yet (new project permissions propagate in a few minutes); rerun later"
fi

cat > infra/terraform.tfvars <<EOF
project_id  = "$PROJECT"
admin_cidr  = "$(curl -fsS https://ifconfig.me)/32"
github_repo = "$REPO"
EOF
terraform -chdir=infra init -input=false -backend-config="bucket=$PROJECT-tfstate"
terraform -chdir=infra apply -input=false -auto-approve

# Enabling Compute creates a "default" network whose rules open SSH and RDP to 0.0.0.0/0.
# Nothing here uses it, so it goes.
if gcloud compute networks describe default >/dev/null 2>&1; then
  for rule in $(gcloud compute firewall-rules list --filter='network~networks/default$' --format='value(name)'); do
    gcloud compute firewall-rules delete "$rule" -q
  done
  gcloud compute networks delete default -q
fi

ops/init-secrets.sh "$PROJECT"
ops/install-platform.sh "$PROJECT"

gh variable set GCP_PROJECT_ID --repo "$REPO" --body "$PROJECT"
gh variable set GCP_WIF_PROVIDER --repo "$REPO" --body "$(terraform -chdir=infra output -raw wif_provider)"
gh variable set GCP_CI_SA --repo "$REPO" --body "$(terraform -chdir=infra output -raw ci_service_account)"
gh variable set APP_HOST --repo "$REPO" --body "$(terraform -chdir=infra output -raw app_host)"
echo "UP-OK: platform is ready, deploy with the cd workflow"

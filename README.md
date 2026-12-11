# Language courses platform (dv-daulet-tokhtarov-8576)

CSS4003 DevOps 2 final project by Tokhtarov Daulet. A small FastAPI catalogue of language courses (Spanish A1, German B2 and so on) running on GKE in Google Cloud, with everything a team needs to operate it: Terraform, a private network, a self-hosted PostgreSQL with roles and backups, secrets from Secret Manager, CI security gates, CD with approvals, Prometheus alerts and Loki logs.

The app comes from the course template (`campus-app`). I changed it only a little: the theme name, a `language` field on courses and a switch for the symbol rule of the password policy. The rest of the repo is the platform around it.

- Report: [REPORT.md](REPORT.md)
- Decisions: [docs/adr](docs/adr)
- Changes: [CHANGELOG.md](CHANGELOG.md)
- Demo: shown live at the defence (`ops/up.sh` rebuilds the whole platform in about 25 minutes)
- Live URL: `http://<ingress-ip>/` while the platform is up (`kubectl -n dv-daulet-tokhtarov-8576-prod get ingress`)

## Variant

| Field | Value | Where it is applied |
|---|---|---|
| theme | Language courses | `APP_NAME=language-courses` in [k8s/base/kustomization.yaml](k8s/base/kustomization.yaml), `language` field in [app/db.py](app/db.py) |
| resource_prefix | `dv-daulet-tokhtarov-8576` | `var.prefix` in [infra/variables.tf](infra/variables.tf), `namePrefix` in the overlays, namespaces, Helm releases |
| vpc_cidr | `10.197.0.0/16` | [infra/network.tf](infra/network.tf) (subnets, pod and service ranges are cut from it) |
| db_engine | postgresql | [k8s/base/postgres/statefulset.yaml](k8s/base/postgres/statefulset.yaml) (PostgreSQL 18, self-hosted) |
| clickhouse_required | no | ClickHouse is not deployed |
| cluster | managed-k8s-if-credits | GKE Standard, zonal, 3 e2-medium Spot nodes: [infra/gke.tf](infra/gke.tf) |
| logging_stack | loki-alloy | [monitoring/loki-values.yaml](monitoring/loki-values.yaml), [monitoring/alloy-config.alloy](monitoring/alloy-config.alloy) |
| password_min_length | 15 | `passwordcheck.min_password_length=15` in the StatefulSet, `PASSWORD_MIN_LENGTH=15` in the app and in CI |
| password_require_symbol | no | `PASSWORD_REQUIRE_SYMBOL=false`, [ops/check-password-policy.sh](ops/check-password-policy.sh) |
| hpa_cpu_target | 70 % | [k8s/overlays/prod/hpa.yaml](k8s/overlays/prod/hpa.yaml) |
| alert_error_rate_pct | 2 % | `LanguageCoursesHighErrorRate` in [monitoring/alerts.yaml](monitoring/alerts.yaml) |
| alert_p95_ms | 800 ms | `LanguageCoursesHighLatencyP95` in [monitoring/alerts.yaml](monitoring/alerts.yaml) |
| backup_cron_utc | `27 2 * * *` | [k8s/overlays/prod/backup-cronjob.yaml](k8s/overlays/prod/backup-cronjob.yaml) with `timeZone: Etc/UTC` |
| backup_retention_days | 14 | lifecycle rule on the backup bucket in [infra/registry-storage-secrets.tf](infra/registry-storage-secrets.tf) |

## Architecture

```mermaid
flowchart LR
  user([User]) -->|HTTP 80| lb[GKE Ingress<br/>external HTTP LB]
  subgraph gcp[GCP project, region us-central1]
    subgraph vpc[VPC dv-daulet-tokhtarov-8576-vpc 10.197.0.0/16]
      subgraph pub[public subnet 10.197.0.0/24]
        ops[ops VM e2-micro<br/>healthcheck timer]
      end
      subgraph priv[private subnet 10.197.16.0/20, nodes without public IPs]
        subgraph prod[ns -prod]
          app1[app pod] & app2[app pod] --> pg[(PostgreSQL 18<br/>StatefulSet + PVC)]
          cron[backup CronJob 27 2 * * *]
        end
        subgraph stg[ns -staging]
          sapp[app pod] --> spg[(PostgreSQL)]
        end
        subgraph mon[ns -mon]
          prom[Prometheus + Alertmanager] --- graf[Grafana]
          loki[Loki] --- alloy[Alloy]
        end
        eso[External Secrets]
      end
      nat[Cloud NAT] 
    end
    sm[(Secret Manager)] --> eso
    ar[(Artifact Registry)]
    gcsb[(bucket -backups<br/>14 day lifecycle)]
    gcsf[(bucket -files)]
  end
  lb --> app1 & app2
  cron -->|pg_dump| gcsb
  app1 -.attachments.-> gcsf
  gh[GitHub Actions] -->|WIF, no keys| ar
  gh -->|deploy via DNS endpoint, IAM| prod & stg
  priv --> nat
```

Only the load balancer is public. The GKE nodes have no public IPs and reach the internet through Cloud NAT. PostgreSQL has a ClusterIP Service and a NetworkPolicy, so it is not reachable from outside the cluster or even from other namespaces except monitoring. The control plane has an IP endpoint open only to my IP and a DNS endpoint that requires Google IAM. Pods get cloud access through Workload Identity and GitHub Actions through Workload Identity Federation, so there are no service account keys anywhere.

## Repository layout

```
app/                 FastAPI service from the template (small variant changes)
tests/               pytest, runs on SQLite
infra/               Terraform: VPC, NAT, firewall, GKE, Artifact Registry, buckets, secrets, IAM, WIF, ops VM
k8s/base/            app Deployment, Service, PostgreSQL StatefulSet + init roles, ExternalSecrets, NetworkPolicy, ServiceMonitors
k8s/overlays/        staging (CD on main) and prod (Ingress, HPA, PDB, backup CronJob)
k8s/platform/        namespaces, CI RBAC, External Secrets store
monitoring/          kube-prometheus-stack, Loki, Alloy values, alert rules, Grafana dashboard JSON
ops/                 backup, restore, healthcheck, secret init and rotation, platform install, password policy check
docs/adr/            architecture decisions
.github/workflows/   ci.yml (tests + security gates), cd.yml (deploy, release, rollback)
```

## Deploy from zero

You need `gcloud`, `terraform` 1.6+, `kubectl`, `helm` and a GCP project with billing (the $300 trial is enough).

All steps below are also one script: `ops/up.sh <project-id> <billing-account-id> <owner/repo>` (run in Cloud Shell).

1. Project, budget and state bucket (once):

   ```bash
   export PROJECT=dv-daulet-tokhtarov-8576-final
   gcloud projects create $PROJECT && gcloud config set project $PROJECT
   gcloud billing projects link $PROJECT --billing-account=<billing-account-id>
   # Billing > Budgets & alerts: budget with alerts at 50 / 90 / 100 %
   gcloud storage buckets create gs://$PROJECT-tfstate --location=us-central1 --uniform-bucket-level-access --public-access-prevention
   ```

2. Infrastructure (about 15 minutes, GKE takes most of it):

   ```bash
   cd infra
   cp terraform.tfvars.example terraform.tfvars   # project_id, admin_cidr (your IP/32), github_repo
   terraform init -backend-config="bucket=$PROJECT-tfstate"
   terraform apply
   terraform plan   # must say "No changes"
   cd ..
   ```

3. Secret values (never in git or in Terraform state):

   ```bash
   ops/init-secrets.sh $PROJECT
   ```

4. Cluster platform: namespaces, CI RBAC, External Secrets, Prometheus, Grafana, Loki, Alloy:

   ```bash
   ops/install-platform.sh $PROJECT
   ```

5. GitHub: repository variables `GCP_PROJECT_ID`, `GCP_WIF_PROVIDER`, `GCP_CI_SA` (from `terraform output`), environments `staging` and `production` (production with a required reviewer), branch protection on `main`.

6. Deploy: merge to `main` deploys to staging; push a tag `vX.Y.Z` and approve the `production` job to deploy to prod.

7. Point the ops VM at the app: `gcloud compute instances add-metadata dv-daulet-tokhtarov-8576-ops --zone us-central1-a --metadata app-url=http://<ingress-ip>`

## Rollback

One workflow run redeploys any earlier image:

```bash
gh workflow run cd.yml -f environment=production -f tag=v1.0.0
```

Fast path from a laptop, back to the previous ReplicaSet:

```bash
kubectl -n dv-daulet-tokhtarov-8576-prod rollout undo deployment/dv-daulet-tokhtarov-8576-app
kubectl -n dv-daulet-tokhtarov-8576-prod rollout status deployment/dv-daulet-tokhtarov-8576-app
```

## Operations

```bash
NS=dv-daulet-tokhtarov-8576-prod
ops/backup.sh  $NS dv-daulet-tokhtarov-8576-backups            # same script the CronJob runs
ops/restore.sh $NS dv-daulet-tokhtarov-8576-backups            # latest dump, or pass gs://... explicitly
ops/rotate-db-password.sh $PROJECT                             # app_rw: DB -> Secret Manager -> ESO -> pods
ops/healthcheck.sh http://<ingress-ip>
kubectl -n $NS create job --from=cronjob/dv-daulet-tokhtarov-8576-backup backup-now   # run the CronJob now
```

Grafana: `kubectl -n dv-daulet-tokhtarov-8576-mon port-forward svc/dv-daulet-tokhtarov-8576-grafana 3000:80`, then <http://localhost:3000> (user `admin`, password in Secret Manager `dv-daulet-tokhtarov-8576-grafana-admin-password`). Dashboard "Language courses (dv-daulet-tokhtarov-8576)".
Prometheus: `port-forward svc/dv-daulet-tokhtarov-8576-prometheus 9090`. Alertmanager: `port-forward svc/dv-daulet-tokhtarov-8576-alertmanager 9093`.

Follow one request through the logs (Grafana > Explore > Loki):

```
{namespace="dv-daulet-tokhtarov-8576-prod", app="app"} | json | request_id="<id from the x-request-id response header>"
```

## Troubleshooting: the app is down

```bash
ops/healthcheck.sh http://<ingress-ip>                       # which probe fails: /healthz or /readyz
kubectl -n $NS get pods -o wide                              # CrashLoopBackOff, Pending, not Ready?
kubectl -n $NS describe pod <pod>                            # events: image pull, probes, OOMKilled, scheduling
kubectl -n $NS logs deploy/dv-daulet-tokhtarov-8576-app --tail=50      # CONFIG ERROR, DB errors
kubectl -n $NS logs deploy/dv-daulet-tokhtarov-8576-app --previous     # logs of the crashed container
kubectl -n $NS get externalsecret                            # SecretSynced? if not, secret values are missing
kubectl -n $NS exec dv-daulet-tokhtarov-8576-postgres-0 -c postgres -- pg_isready -U postgres -d campus
kubectl -n $NS exec deploy/dv-daulet-tokhtarov-8576-app -- python -c "import socket; socket.create_connection(('dv-daulet-tokhtarov-8576-postgres', 5432), 3); print('db port open')"
kubectl -n $NS get ingress,endpointslices                    # does the load balancer have healthy backends?
kubectl get events -A --sort-by=.lastTimestamp | tail -20
# ops VM (no SSH keys, IAP only):
gcloud compute ssh dv-daulet-tokhtarov-8576-ops --zone us-central1-a --tunnel-through-iap -- \
  'journalctl -u healthcheck --since "1 hour ago"; ss -tnp; curl -sv http://<ingress-ip>/healthz'
```

## CI/CD

- `ci.yml` on every PR and on main: ruff + pytest, password policy against the running app, pip-audit, gitleaks over the whole history, Trivy config scan (Terraform, manifests, Dockerfile), Docker build + Trivy image scan. Each job is a required check, so a failing gate blocks the merge. Accepted findings are in [.trivyignore](.trivyignore) with reasons.
- `cd.yml`: main builds `language-courses:<sha>`, pushes it to Artifact Registry and deploys staging. A `v*` tag adds the semver tag to the same image and deploys prod after approval in the `production` environment. A manual run redeploys any existing tag (rollback). The image tag `latest` is never used.

## Local development

```bash
cp .env.example .env
docker compose up --build        # app + PostgreSQL on :8000
make venv && make test && make lint
```

## Cost and teardown

Estimate for us-central1 (confirm in the Google Cloud Pricing Calculator, the link goes into the report): 3 x e2-medium Spot nodes about $22/month, HTTP load balancer about $18, Cloud NAT about $3, disks about $5, the ops VM external IP about $4. The GKE management fee for one zonal cluster is covered by the free tier credit and the e2-micro ops VM is Always Free. Total about $52/month, about $1.70 a day. I keep the platform up only while I record evidence and destroy it afterwards.

Teardown between sessions (stops everything that costs money, keeps the free parts): `ops/teardown.sh <project-id>` does these steps.

```bash
# namespaces first: this deletes the Ingress (load balancer) and the PVCs (disks) that GKE created outside Terraform
kubectl delete namespace dv-daulet-tokhtarov-8576-prod dv-daulet-tokhtarov-8576-staging dv-daulet-tokhtarov-8576-mon
kubectl delete namespace dv-daulet-tokhtarov-8576-eso          # last, or the ExternalSecret finalizers hang the others
terraform -chdir=infra destroy -target=google_container_cluster.main -target=google_compute_router_nat.nat -target=google_compute_instance.ops
gcloud compute disks list --filter="name~pvc"                    # must be empty
gcloud compute forwarding-rules list                             # must be empty
```

The VPC, service accounts, the Workload Identity pool, the registry with its images, the buckets and the secrets stay; together they cost cents a month. A deleted Workload Identity pool keeps its ID reserved for 30 days, so a full `terraform destroy` would block the next `terraform apply` with the same names. For a full teardown run `terraform -chdir=infra destroy` and then delete the project.

Bring it back (about 25 minutes), then deploy the release:

```bash
ops/up.sh <project-id> <billing-account> singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform
gh workflow run cd.yml -f environment=staging -f tag=v1.0.2
gh workflow run cd.yml -f environment=production -f tag=v1.0.2     # approve it in the Actions tab
```

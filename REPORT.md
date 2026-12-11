# CSS4003 · Final Project Report

| | |
|---|---|
| Student | Tokhtarov Daulet, `<student ID>` |
| Repository | https://github.com/singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform |
| Final commit / tag | `final` → `<commit SHA>` |
| Track | GCP (free trial) |
| Demo | live at the defence; the platform is rebuilt from zero with `ops/up.sh` |
| Live URL (if still running) | `http://<ingress-ip>/` |

How to read this report: every section links to the file in the repo and has the command whose output is the evidence. Lines marked EVIDENCE are filled in from the running platform (screenshot or pasted output).

## 0. My variant

| Field | My value | Where it is applied (file / screenshot) |
|---|---|---|
| theme | Language courses | `APP_NAME=language-courses` in `k8s/base/kustomization.yaml`; `language` field in `app/db.py`; README title |
| resource_prefix | dv-daulet-tokhtarov-8576 | `var.prefix` in `infra/variables.tf`; `namePrefix` in `k8s/overlays/*/kustomization.yaml`; namespaces in `k8s/platform/namespaces.yaml`; Helm `fullnameOverride` in `monitoring/*-values.yaml` |
| vpc_cidr | 10.197.0.0/16 | `infra/variables.tf`, `infra/network.tf`; `terraform output subnets` |
| db_engine | postgresql | `k8s/base/postgres/statefulset.yaml` (PostgreSQL 18) |
| clickhouse_required | no | not deployed |
| cluster | managed-k8s-if-credits | GKE Standard zonal, 3 × e2-medium Spot nodes: `infra/gke.tf` |
| logging_stack | loki-alloy | `monitoring/loki-values.yaml`, `monitoring/alloy-config.alloy` |
| password_min_length | 15 | `passwordcheck.min_password_length=15` in the StatefulSet args; `PASSWORD_MIN_LENGTH=15` in base ConfigMap and in `ci.yml` |
| password_require_symbol | no | `PASSWORD_REQUIRE_SYMBOL=false` (`app/security.py`, base ConfigMap, `ci.yml`); passwordcheck needs letters + non-letters only |
| hpa_cpu_target | 70 | `k8s/overlays/prod/hpa.yaml` |
| alert_error_rate_pct | 2 | `monitoring/alerts.yaml` → `LanguageCoursesHighErrorRate` |
| alert_p95_ms | 800 | `monitoring/alerts.yaml` → `LanguageCoursesHighLatencyP95` |
| backup_cron_utc | 27 2 * * * | `k8s/overlays/prod/backup-cronjob.yaml` (`timeZone: Etc/UTC`) |
| backup_retention_days | 14 | lifecycle rule in `infra/registry-storage-secrets.tf` |

## 1. Architecture

Diagram: the Mermaid chart in [README.md#architecture](README.md#architecture) (export it as an image for the PDF).

Users reach the app only through the GKE Ingress, an external HTTP load balancer. The two app pods and PostgreSQL run on two GKE nodes in the private subnet `10.197.16.0/20`; the nodes have no public IPs and go out through Cloud NAT. The only VM with a public IP is the small ops VM in the public subnet `10.197.0.0/24`, and its firewall allows nothing in except SSH from Google IAP. Secrets come from Secret Manager through External Secrets, images from Artifact Registry, backups go to a Cloud Storage bucket with a 14 day lifecycle rule. Prometheus, Grafana, Loki and Alloy run in their own namespace; GitHub Actions deploys with Workload Identity Federation, so no cloud keys exist anywhere.

## 2. Linux operations

Scripts: [ops/backup.sh](ops/backup.sh), [ops/restore.sh](ops/restore.sh), [ops/healthcheck.sh](ops/healthcheck.sh) (all `set -euo pipefail`, usage message, exit 2 on bad arguments and 1 on failure; also `init-secrets.sh`, `rotate-db-password.sh`, `install-platform.sh`, `check-password-policy.sh`).

Schedule (`27 2 * * *`): [k8s/overlays/prod/backup-cronjob.yaml](k8s/overlays/prod/backup-cronjob.yaml)

```bash
kubectl -n dv-daulet-tokhtarov-8576-prod get cronjob,jobs
kubectl -n dv-daulet-tokhtarov-8576-prod logs job/<last job>
```
EVIDENCE: output above, showing SCHEDULE `27 2 * * *` and a completed job.

VM bootstrap: [infra/ops-vm-startup.sh.tftpl](infra/ops-vm-startup.sh.tftpl) (GCE startup script rendered by Terraform; installs `healthcheck.sh` and a systemd timer).

```bash
gcloud compute ssh dv-daulet-tokhtarov-8576-ops --zone us-central1-a --tunnel-through-iap -- \
  'systemctl list-timers healthcheck.timer; journalctl -u healthcheck -n 5 --no-pager'
```
EVIDENCE: timer listed, last runs say `healthy: http://...`.

Usage and failure:

```bash
ops/backup.sh; echo "exit=$?"                     # usage, exit=2
ops/healthcheck.sh http://127.0.0.1:9; echo "exit=$?"   # UNHEALTHY, exit=1
```

## 3. Git workflow

Branch protection: EVIDENCE screenshot of Settings → Branches → `main` (require a PR, require status checks `test`, `password-policy`, `dependencies`, `secrets`, `iac`, `image`, block force pushes).

PRs: https://github.com/singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform/pulls?q=is%3Apr+is%3Amerged (count: EVIDENCE). Each PR closes an Issue; commits follow Conventional Commits (`feat:`, `ci:`, `docs:`).

Releases: v0.1.0, v0.2.0, v1.0.0 (+ v1.0.1 for the rollback demo): https://github.com/singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform/releases and [CHANGELOG.md](CHANGELOG.md).

gitleaks on full history: the `secrets` job in every CI run (`gitleaks git --redact` with `fetch-depth: 0`). EVIDENCE: link to a run, "no leaks found".

## 4. Cloud & network

VPC / subnets with `10.197.0.0/16`:

```bash
terraform -chdir=infra output subnets
gcloud compute networks subnets list --filter="network~dv-daulet-tokhtarov-8576-vpc" --format="table(name,ipCidrRange,secondaryIpRanges[].ipCidrRange)"
```

Firewall rules:

| Rule | Source | Port | Why |
|---|---|---|---|
| dv-daulet-tokhtarov-8576-allow-iap-ssh | 35.235.240.0/20 (IAP) | tcp/22 to tag `-ops` | SSH to the ops VM only through Identity-Aware Proxy, no open SSH |
| dv-daulet-tokhtarov-8576-deny-all-ingress | 0.0.0.0/0 | all, priority 65000 | explicit default deny, logged |
| gke-…/k8s-fw-… (created by GKE) | control plane 10.197.48.0/28, LB health checks 130.211.0.0/22, 35.191.0.0/16 | node ports | control plane to nodes and load balancer health checks |

The nodes have no external IP (`enable_private_nodes = true`), so nothing on them is reachable from the internet except through the load balancer.

DB not public:

```bash
kubectl -n dv-daulet-tokhtarov-8576-prod get svc dv-daulet-tokhtarov-8576-postgres   # TYPE ClusterIP, no EXTERNAL-IP
nc -vz -w 5 <ingress-ip> 5432                     # from the laptop: timeout
nc -vz -w 5 <node internal IP> 5432               # from the laptop: timeout (private IP)
kubectl -n dv-daulet-tokhtarov-8576-staging run probe --rm -it --image=busybox:1.37 --restart=Never -- \
  nc -vz -w 3 dv-daulet-tokhtarov-8576-postgres.dv-daulet-tokhtarov-8576-prod 5432   # blocked by NetworkPolicy
```
EVIDENCE: the failed connections.

No keys on VMs:

```bash
gcloud compute instances describe <gke node> --zone us-central1-a --format="value(serviceAccounts[].email)"   # dv-daulet-tokhtarov-8576-nodes@...
gcloud iam service-accounts keys list --iam-account dv-daulet-tokhtarov-8576-nodes@$PROJECT.iam.gserviceaccount.com --managed-by=user   # empty
kubectl -n dv-daulet-tokhtarov-8576-prod exec deploy/dv-daulet-tokhtarov-8576-app -- python -c "import urllib.request as u; print(u.urlopen(u.Request('http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/email', headers={'Metadata-Flavor':'Google'})).read().decode())"
```

## 5. Docker & registry

Dockerfile: [Dockerfile](Dockerfile) (multi-stage, non-root uid 10001, `HEALTHCHECK`). Final image size: EVIDENCE from the CI `image` job step "image size" (expected about 200 MB). Runs as:

```bash
kubectl -n dv-daulet-tokhtarov-8576-prod exec deploy/dv-daulet-tokhtarov-8576-app -- id   # uid=10001(app)
```

Registry:

```bash
gcloud artifacts docker tags list us-central1-docker.pkg.dev/$PROJECT/dv-daulet-tokhtarov-8576/language-courses
```
EVIDENCE: tags `<sha>` and `v1.0.0` pointing to the same digest, no `latest`.

## 6. Orchestration (cluster)

Cluster (managed-k8s-if-credits → GKE): `kubectl get nodes -o wide` EVIDENCE (2 nodes, no EXTERNAL-IP).

Manifests: [k8s/](k8s/)

```bash
kubectl get deploy,svc,ingress,hpa,pvc,cronjob -n dv-daulet-tokhtarov-8576-prod
```

Probes and limits: [k8s/base/app.yaml](k8s/base/app.yaml): liveness `/healthz`, readiness `/readyz`, requests 100m / 128Mi, limits 500m / 256Mi, 2 replicas, `maxUnavailable: 0`, `preStop` sleep 10 s, PodDisruptionBudget `minAvailable: 1`.

HPA at 70 % under load:

```bash
kubectl -n dv-daulet-tokhtarov-8576-prod run load --rm -it --image=williamyeh/hey --restart=Never -- \
  -z 3m -c 50 http://dv-daulet-tokhtarov-8576-app/api/items
kubectl -n dv-daulet-tokhtarov-8576-prod get hpa -w
```
EVIDENCE: before (2 replicas, low %) and after (TARGETS above 70 %, REPLICAS 3+), then back to 2.

Node failure drill:

```bash
kubectl get pods -A -o wide | grep dv-daulet-tokhtarov-8576-prod
kubectl cordon <node without postgres> && kubectl drain <node> --ignore-daemonsets --delete-emptydir-data
while true; do curl -s -o /dev/null -w "%{http_code}\n" http://<ingress-ip>/readyz; sleep 1; done   # stays 200
kubectl get pods -n dv-daulet-tokhtarov-8576-prod -o wide   # all app pods on the other node
kubectl uncordon <node>
```

Rolling update with zero errors + rollback:

```bash
hey -z 120s -c 10 http://<ingress-ip>/api/items &        # from the laptop
# meanwhile: push tag v1.0.1 and approve the production deploy
# hey summary: "Status code distribution: [200] N responses", no other codes
gh workflow run cd.yml -f environment=production -f tag=v1.0.0     # rollback
kubectl -n dv-daulet-tokhtarov-8576-prod rollout history deployment/dv-daulet-tokhtarov-8576-app
curl http://<ingress-ip>/info                                       # version v1.0.0 again
```

## 7. Database: roles, policy, backups

Engine: PostgreSQL 18 (`postgres:18`), StatefulSet with a 10 GiB PVC in the prod namespace on the private nodes.

Roles and grants: [k8s/base/postgres/10-roles.sh](k8s/base/postgres/10-roles.sh). `admin` owns the schema and the `items` table (DDL); `app_rw` has only SELECT/INSERT/UPDATE/DELETE (no CREATE on the schema, not the owner); `app_ro` only SELECT; `metrics` (`pg_monitor`) for the exporter over the pod's unix socket. The app connects as `app_rw`, Grafana's PostgreSQL datasource as `app_ro`.

```bash
P="kubectl -n dv-daulet-tokhtarov-8576-prod exec -it dv-daulet-tokhtarov-8576-postgres-0 -c postgres -- psql -d campus"
$P -U app_ro -c "INSERT INTO items(title,description,language,created_at) VALUES ('x','','',now())"
# ERROR:  permission denied for table items
$P -U app_rw -c "DROP TABLE items"
# ERROR:  must be owner of table items
$P -U postgres -c "\dp items"
```
(These outputs were also checked on a local PostgreSQL during development.)

Password policy in DB: `shared_preload_libraries=passwordcheck`, `passwordcheck.min_password_length=15`, `password_encryption=scram-sha-256`.

```bash
$P -U postgres -c "SHOW passwordcheck.min_password_length"          # 15
$P -U postgres -c "ALTER ROLE app_ro PASSWORD 'Spanish2026ab'"       # ERROR: password is too short
$P -U postgres -c "ALTER ROLE app_ro PASSWORD 'onlylettershereplease'"   # ERROR: password must contain both letters and nonletters
```

Policy via `/api/admin/check-password`: the `password-policy` CI job ([ops/check-password-policy.sh](ops/check-password-policy.sh)) and live:

```bash
curl -s -X POST http://<ingress-ip>/api/admin/check-password -H 'content-type: application/json' -d '{"password":"Spanish2026A"}'         # ok:false (min_length)
curl -s -X POST http://<ingress-ip>/api/admin/check-password -H 'content-type: application/json' -d '{"password":"LanguageCourses2026"}'  # ok:true, no symbol needed
```

Backups in object storage:

```bash
gcloud storage ls -l gs://dv-daulet-tokhtarov-8576-backups/postgres/
gcloud storage buckets describe gs://dv-daulet-tokhtarov-8576-backups --format="json(lifecycle_config)"   # age 14 → Delete
```

Restore test:

```bash
curl -s http://<ingress-ip>/api/items | jq length                  # before, e.g. 5
ops/backup.sh dv-daulet-tokhtarov-8576-prod dv-daulet-tokhtarov-8576-backups
$P -U app_rw -c "DELETE FROM items"                                # drop data
curl -s http://<ingress-ip>/api/items | jq length                  # 0
ops/restore.sh dv-daulet-tokhtarov-8576-prod dv-daulet-tokhtarov-8576-backups
curl -s http://<ingress-ip>/api/items | jq length                  # 5 again
```

ClickHouse: not required by my variant.

## 8. Secret management

Where secrets live: GCP Secret Manager, 6 secrets `dv-daulet-tokhtarov-8576-{secret-key, db-postgres-password, db-admin-password, db-app-rw-password, db-app-ro-password, grafana-admin-password}`. EVIDENCE: `gcloud secrets list` (names only).

How they reach pods: External Secrets Operator with Workload Identity ([k8s/platform/cluster-secret-store.yaml](k8s/platform/cluster-secret-store.yaml), [k8s/base/external-secrets.yaml](k8s/base/external-secrets.yaml)), mounted as files, read by the app through `*_FILE`. ADR [0003](docs/adr/0003-secrets-external-secrets.md).

```bash
kubectl get externalsecret -A    # STATUS SecretSynced
```

Rotation: `ops/rotate-db-password.sh $PROJECT` changes the `app_rw` password in the PostgreSQL of staging and prod (they share the Secret Manager entry), adds a new version in Secret Manager, waits until ESO updates the Kubernetes Secret, restarts the app and disables the old version. EVIDENCE: script output, `gcloud secrets versions list dv-daulet-tokhtarov-8576-db-app-rw-password`, `/readyz` 200 afterwards.

Proof nothing is in git/images: gitleaks job (whole history); `docker history` of the image shows no secret values; Terraform creates secret containers only, so state has no values; CI never prints secrets.

## 9. Security checks (CI gates)

| Gate | Tool | Workflow file | Blocking? |
|---|---|---|---|
| Secrets | gitleaks 8.30.1 (whole history) | `.github/workflows/ci.yml` job `secrets` | yes, required check |
| Image | Trivy 0.69.3, HIGH/CRITICAL, `--ignore-unfixed` | job `image` | yes |
| Dependencies | pip-audit | job `dependencies` | yes |
| IaC | `trivy config` (Terraform, k8s YAML, Dockerfile) | job `iac` | yes |
| Password policy | `ops/check-password-policy.sh` against the running app | job `password-policy` | yes |

A PR blocked by a gate and its fix: EVIDENCE link to the PR (a dependency with a known CVE failed `dependencies`; the next commit bumped it and the check went green).

Accepted exceptions ([.trivyignore](.trivyignore)):
- `AVD-GCP-0031` public IP on the ops VM: it is the only machine in the public subnet, needs egress, and accepts only IAP SSH.
- `AVD-KSV-0053` `pods/exec` in the backup Role: needed for `kubectl exec pg_dump`, limited by `resourceNames` to the PostgreSQL pod.

## 10. Monitoring

Prometheus targets up: EVIDENCE screenshot of Status → Targets (`serviceMonitor/dv-daulet-tokhtarov-8576-prod/dv-daulet-tokhtarov-8576-app`, `-postgres`, node-exporter, kube-state-metrics).

Grafana dashboard: [monitoring/dashboards/language-courses.json](monitoring/dashboards/language-courses.json): request rate, 5xx %, p50/p95, ready pods vs HPA, restarts, node CPU/memory, `pg_up`, connections, a SQL panel as `app_ro`, app logs from Loki. EVIDENCE screenshot.

Alert rules ([monitoring/alerts.yaml](monitoring/alerts.yaml)): `LanguageCoursesHighErrorRate` (> 2 % for 2m), `LanguageCoursesHighLatencyP95` (> 800 ms for 5m), `LanguageCoursesDatabaseDown`, `LanguageCoursesPodRestarting`.

An alert fired on purpose:

```bash
kubectl -n dv-daulet-tokhtarov-8576-prod scale statefulset dv-daulet-tokhtarov-8576-postgres --replicas=0
for i in $(seq 300); do curl -s -o /dev/null http://<ingress-ip>/api/items; done   # 5xx while DB is gone
# Alertmanager: LanguageCoursesDatabaseDown and LanguageCoursesHighErrorRate firing
kubectl -n dv-daulet-tokhtarov-8576-prod scale statefulset dv-daulet-tokhtarov-8576-postgres --replicas=1
```
EVIDENCE: screenshot of the firing alerts.

## 11. Logging

Stack: Loki (single binary, filesystem on a 10 GiB PVC) + Grafana Alloy (`loki.source.kubernetes`, all pods). Retention 7 days, reason in ADR [0002](docs/adr/0002-logging-loki-alloy.md).

Query tracing one `request_id`:

```bash
curl -si http://<ingress-ip>/api/items | grep -i x-request-id     # e.g. 3f9c2a1b7d4e8f60
```
```
{namespace="dv-daulet-tokhtarov-8576-prod", app="app"} | json | request_id="3f9c2a1b7d4e8f60"
```
EVIDENCE: Grafana Explore screenshot with the matching line.

## 12. CI/CD

Workflows: [ci.yml](.github/workflows/ci.yml), [cd.yml](.github/workflows/cd.yml).

A PR run, a main deploy run, a tag release run with approval: EVIDENCE three links (the tag run shows "Waiting for review" then the approval by me).

Rollback: `gh workflow run cd.yml -f environment=production -f tag=v1.0.0` (or `kubectl rollout undo`). EVIDENCE run link and `/info` before/after.

Cloud auth from CI: Workload Identity Federation (`google-github-actions/auth` with `workload_identity_provider`); the provider accepts only `assertion.repository == 'singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform'`. No keys in GitHub secrets; only repository variables `GCP_PROJECT_ID`, `GCP_WIF_PROVIDER`, `GCP_CI_SA`.

## 13. Infrastructure as code

Terraform layout: [infra/](infra/): `versions.tf` (GCS backend), `variables.tf`, `network.tf` (VPC, subnets, NAT, firewall), `gke.tf`, `registry-storage-secrets.tf`, `iam.tf` (APIs, service accounts, Workload Identity, WIF), `ops-vm.tf`, `outputs.tf`.

Clean plan after apply: EVIDENCE `terraform plan` → "No changes. Your infrastructure matches the configuration."

Destroy + apply from zero: EVIDENCE recording or logs of `terraform destroy`, `terraform apply`, `ops/init-secrets.sh`, `ops/install-platform.sh`, a deploy, and `/readyz` 200.

Where state lives: bucket `gs://<project>-tfstate` (created once by hand, versioned by GCS), `*.tfstate` and `*.tfvars` are in `.gitignore`.

## 14. Decisions (ADRs)

| # | Decision | Alternatives considered | Why |
|---|---|---|---|
| [0001](docs/adr/0001-gke-standard-zonal.md) | GKE Standard, zonal, 2 private nodes | k3s on VMs, Autopilot, regional GKE | variant says managed if credits; free management fee for one zonal cluster; node drill possible |
| [0002](docs/adr/0002-logging-loki-alloy.md) | Loki single binary + Alloy via Kubernetes API, 7 days | Alloy DaemonSet, Loki on GCS | variant stack; smallest setup that collects every pod |
| [0003](docs/adr/0003-secrets-external-secrets.md) | Secret Manager → External Secrets with Workload Identity | CI sync job, CSI driver | no keys, automatic sync, easy rotation |
| [0004](docs/adr/0004-backups-pgdump-to-gcs.md) | nightly pg_dump CronJob to GCS, 14 day lifecycle | PD snapshots, custom image, WAL archiving | portable dumps, one script for cron and humans |
| [0005](docs/adr/0005-cicd-wif-and-environments.md) | WIF, staging on main, approved prod on tags | JSON key, self-hosted runner, Argo CD | no long-lived keys, prod runs the image CI scanned |

## 15. Cost and teardown

Monthly estimate: `<Pricing Calculator link>`. My estimate for us-central1: 3 × e2-medium Spot about $22, HTTP LB about $18, Cloud NAT about $3, disks about $5, ops VM IP about $4, GKE fee covered by the free tier credit, e2-micro free. About $52/month, about $1.70/day; the platform ran only for the evidence sessions.

What I destroyed and when: EVIDENCE `terraform destroy` output with date; `gcloud compute disks list`, `gcloud compute forwarding-rules list` empty afterwards.

## 16. Reflection

What was hardest and how I solved it: `<your words>`

What I would do next with more time: HTTPS with a managed certificate, Alloy as a DaemonSet, WAL archiving for point in time recovery, Argo CD.

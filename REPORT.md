# CSS4003 DevOps 2 · Final Project Report

| | |
|---|---|
| Student | Tokhtarov Daulet, `<student ID>` |
| Repository | https://github.com/singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform |
| Final release | `v1.0.3` (tags `v0.1.0`, `v0.2.0`, `v1.0.0`, `v1.0.1`, `v1.0.2`, `v1.0.3`) |
| Track | GCP, free trial credit |
| Demo | live at the defence: https://136-81-55-58.sslip.io (static IP `136.81.55.58`, Google-managed certificate). Between sessions `ops/teardown.sh` stops everything that costs money and `ops/up.sh` brings it back in about 25 minutes |
| Evidence | command output in [docs/evidence/](docs/evidence/) (`ops/evidence.sh` wrote it on 2026-12-11 against the running platform), screenshots in [docs/evidence/screenshots/](docs/evidence/screenshots/) |

Every section below names the files that implement it and shows a short part of the real output. The full output of each command is in the `docs/evidence/<section>.txt` file named next to it.

## 0. My variant

| Field | My value | Where it is applied |
|---|---|---|
| theme | Language courses | `APP_NAME=language-courses` in `k8s/base/kustomization.yaml`; `language` field in `app/db.py`, `app/main.py` |
| resource_prefix | dv-daulet-tokhtarov-8576 | `var.prefix` in `infra/variables.tf`; `namePrefix` in `k8s/overlays/*/kustomization.yaml`; namespaces `-prod`, `-staging`, `-mon`, `-eso`; Helm `fullnameOverride` |
| vpc_cidr | 10.197.0.0/16 | `infra/network.tf`; `terraform output subnets` (section 4) |
| db_engine | postgresql | `k8s/base/postgres/statefulset.yaml`, PostgreSQL 18.7 |
| clickhouse_required | no | not deployed, `/info` shows `"analytics": false` |
| cluster | managed-k8s-if-credits | GKE Standard, zonal, 3 × e2-medium Spot nodes: `infra/gke.tf` |
| logging_stack | loki-alloy | `monitoring/loki-values.yaml`, `monitoring/alloy-config.alloy` |
| password_min_length | 15 | `passwordcheck.min_password_length=15` in PostgreSQL; `PASSWORD_MIN_LENGTH=15` in the app ConfigMap and in `ci.yml` |
| password_require_symbol | no | `PASSWORD_REQUIRE_SYMBOL=false` (`app/security.py`, ConfigMap, `ci.yml`) |
| hpa_cpu_target | 70 | `k8s/overlays/prod/hpa.yaml` |
| alert_error_rate_pct | 2 | `monitoring/alerts.yaml`, `LanguageCoursesHighErrorRate` |
| alert_p95_ms | 800 | `monitoring/alerts.yaml`, `LanguageCoursesHighLatencyP95` |
| backup_cron_utc | 27 2 * * * | `k8s/overlays/prod/backup-cronjob.yaml` with `timeZone: Etc/UTC` |
| backup_retention_days | 14 | lifecycle rule on the backup bucket, `infra/registry-storage-secrets.tf` |

## 1. Architecture

![Architecture](docs/evidence/architecture.png)

The source of this diagram is the Mermaid chart in [README.md](README.md#architecture).

Users reach the app only through the GKE Ingress, an external HTTP(S) load balancer on the reserved global IP `136.81.55.58` with a Google-managed certificate for `136-81-55-58.sslip.io`. The app pods, PostgreSQL and the monitoring stack run on three GKE nodes in the private subnet `10.197.16.0/20`. The nodes have no public IPs and go out through Cloud NAT. The only VM with a public IP is the e2-micro ops VM in `10.197.0.0/24`; its firewall lets in nothing except SSH from Google IAP. Secrets come from Secret Manager through External Secrets, images from Artifact Registry, and backups go to a Cloud Storage bucket that deletes objects after 14 days. GitHub Actions builds and deploys with Workload Identity Federation, and pods use Workload Identity, so there is no service account key anywhere.

Staging and prod are two namespaces in the same cluster, built from one Kustomize base with two overlays. Only prod has the Ingress, the HPA, the PodDisruptionBudget and the backup CronJob.

## 2. Linux operations

Scripts in [ops/](ops/): `backup.sh`, `restore.sh`, `healthcheck.sh`, plus `init-secrets.sh`, `rotate-db-password.sh`, `install-platform.sh`, `check-password-policy.sh`, `up.sh`, `evidence.sh`. All of them use `set -euo pipefail`, print a usage line and exit 2 on wrong arguments, and exit 1 when the work fails. Evidence: `linux.txt`.

```text
$ ops/backup.sh
usage: ops/backup.sh <namespace> <bucket>   e.g. ops/backup.sh dv-daulet-tokhtarov-8576-prod dv-daulet-tokhtarov-8576-backups
(exit code 2)

$ ops/healthcheck.sh http://127.0.0.1:9
2026-12-11T03:04:26Z /healthz 000000
UNHEALTHY: http://127.0.0.1:9/healthz returned 000000
(exit code 1)

$ ops/healthcheck.sh http://136.81.55.58
2026-12-11T03:04:26Z /healthz 200 {"status":"ok"}
2026-12-11T03:04:27Z /readyz 200 {"ready":true,"checks":{"db":true,"storage":true}}
healthy: http://136.81.55.58
```

The `000000` above was a small bug: curl already prints `000` for a failed connection and the script added a second one. PR #32 fixed it.

The ops VM is set up by a startup script that Terraform renders ([infra/ops-vm-startup.sh.tftpl](infra/ops-vm-startup.sh.tftpl)). It installs `healthcheck.sh` and a systemd timer that checks the app every 5 minutes. I reached the VM only through IAP:

```text
$ gcloud compute ssh dv-daulet-tokhtarov-8576-ops --zone us-central1-a --tunnel-through-iap --command 'systemctl list-timers healthcheck.timer ...'
NEXT                        LEFT          LAST                        PASSED      UNIT              ACTIVATES
Fri 2026-12-11 03:07:27 UTC 2min 53s left Fri 2026-12-11 03:02:27 UTC 2min 6s ago healthcheck.timer healthcheck.service
```

The backup schedule is a Kubernetes CronJob, not a VM cron, because the database lives in the cluster. See section 7.

## 3. Git workflow

Branch protection on `main`: a pull request is required, the six CI checks (`test`, `password-policy`, `dependencies`, `secrets`, `iac`, `image`) must pass, force pushes and deletions are blocked, and the rules apply to administrators too.

![Branch protection: PR and required checks](docs/evidence/screenshots/03a-branch-protection-pr-and-checks.jpg)

![Branch protection: no bypass, no force push](docs/evidence/screenshots/03b-branch-protection-force-push.jpg)

All work went through pull requests: 21 PRs merged (#2 to #35), plus the one with this report, each one from its own branch and linked to an issue, with Conventional Commit titles (`feat`, `fix`, `ci`, `docs`, `chore`). Eight of them fix problems I hit while running the platform; they are listed in section 16.

![Merged pull requests](docs/evidence/screenshots/03c-merged-pull-requests.jpg)

Releases `v0.1.0`, `v0.2.0`, `v1.0.0`, `v1.0.1`, `v1.0.2`, with notes taken from [CHANGELOG.md](CHANGELOG.md):

![Release v1.0.2 with notes from the changelog](docs/evidence/screenshots/03e-release-v1.0.2.jpg)

gitleaks scans the whole history (`fetch-depth: 0`) in every CI run. In one run it did find something: the evidence branch had `terraform output secret_ids`, a list of secret names, and the generic-api-key rule read a name as a key. I checked that the value was a resource name, not a secret, and added an allowlist entry that only matches values starting with my prefix ([.gitleaks.toml](.gitleaks.toml), PR #31). The next run said `no leaks found`.

## 4. Cloud and network

VPC `dv-daulet-tokhtarov-8576-vpc` with my CIDR (evidence: `network.txt`, `terraform_plan.txt`):

```text
$ terraform -chdir=infra output subnets
subnets = {
  "master" = "10.197.48.0/28"     # GKE control plane
  "pods" = "10.197.64.0/18"       # secondary range of the private subnet
  "private" = "10.197.16.0/20"    # GKE nodes
  "public" = "10.197.0.0/24"      # ops VM
  "svc" = "10.197.32.0/20"        # secondary range for Services
}
```

![VPC subnets](docs/evidence/screenshots/04a-vpc-subnets.jpg)

Firewall rules:

| Rule | Source | Ports | Why |
|---|---|---|---|
| dv-daulet-tokhtarov-8576-allow-iap-ssh | 35.235.240.0/20 (IAP) | tcp/22, tag `dv-daulet-tokhtarov-8576-ops` | SSH to the ops VM only through Identity-Aware Proxy |
| dv-daulet-tokhtarov-8576-deny-all-ingress | 0.0.0.0/0 | all, priority 65000, logged | explicit default deny |
| gke-...-all, gke-...-vms (made by GKE) | pod range 10.197.64.0/18, node range 10.197.16.0/20 | all | traffic inside the cluster |
| k8s-fw-l7-... (made by the Ingress) | 130.211.0.0/22, 35.191.0.0/16 | tcp/8000 | Google load balancer and health checks to the pods |

![Firewall rules](docs/evidence/screenshots/04b-firewall-rules.jpg)

**HTTPS** (evidence: `https.txt`). A managed certificate needs a DNS name that points at the load balancer. I did not buy a domain: sslip.io answers `136-81-55-58.sslip.io` with `136.81.55.58`. Terraform reserves the IP ([infra/ingress-ip.tf](infra/ingress-ip.tf)) and exports the host, `ops/up.sh` stores it as the GitHub variable `APP_HOST`, and the deploy job writes it into the `ManagedCertificate` ([k8s/overlays/prod/managed-cert.yaml](k8s/overlays/prod/managed-cert.yaml)).

HTTPS_EVIDENCE

Plain HTTP stays open on purpose. After every rebuild Google needs 15 to 60 minutes to issue the certificate, and a redirect to HTTPS would make the app unreachable for that time.

GCP creates a `default` network with SSH and RDP open to 0.0.0.0/0 in every new project. Nothing of mine used it, but it was still an open door, so `ops/up.sh` deletes it (PR #24).

The database is not public:

```text
$ kubectl -n dv-daulet-tokhtarov-8576-prod get svc dv-daulet-tokhtarov-8576-postgres
NAME                                TYPE        CLUSTER-IP      EXTERNAL-IP   PORT(S)
dv-daulet-tokhtarov-8576-postgres   ClusterIP   10.197.43.213   <none>        5432/TCP,9187/TCP

$ timeout 6 bash -c '</dev/tcp/136.81.55.58/5432' && echo open || echo 'closed or filtered'
closed or filtered
$ timeout 6 bash -c '</dev/tcp/10.197.16.5/5432' && echo open || echo 'closed or filtered'
closed or filtered

# from the staging namespace to the prod database: blocked by the NetworkPolicy
$ kubectl -n dv-daulet-tokhtarov-8576-staging run np-probe --rm -i --image=busybox:1.37 -- nc -vz -w 3 dv-daulet-tokhtarov-8576-postgres.dv-daulet-tokhtarov-8576-prod 5432
nc: dv-daulet-tokhtarov-8576-postgres.dv-daulet-tokhtarov-8576-prod (10.197.43.213:5432): Connection timed out
```

No keys on machines (evidence: `identity.txt`). The nodes run as their own service account, which has no user-managed keys, and so does the CI account. Inside a pod the metadata server answers with the Workload Identity pool, not the node account, so a pod cannot borrow the node's permissions:

```text
$ gcloud compute instances describe gke-...-8qvk --format='value(serviceAccounts[].email)'
dv-daulet-tokhtarov-8576-nodes@dv-daulet-tokhtarov-8576-final.iam.gserviceaccount.com
$ gcloud iam service-accounts keys list --iam-account dv-daulet-tokhtarov-8576-nodes@... --managed-by=user
Listed 0 items.
$ gcloud iam service-accounts keys list --iam-account dv-daulet-tokhtarov-8576-ci@... --managed-by=user
Listed 0 items.
$ kubectl exec deployment/dv-daulet-tokhtarov-8576-app -- python -c "...service-accounts/default/email..."
dv-daulet-tokhtarov-8576-final.svc.id.goog
```

## 5. Docker and registry

[Dockerfile](Dockerfile): two stages (build a virtualenv, then copy it into a clean `python:3.12-slim`), runs as uid 10001, has a `HEALTHCHECK`. The CI `image` job prints the size and scans the image before anything is pushed: `image size 487MB` in run [48703102941](https://github.com/singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform/actions/runs/48703102941).

```text
$ kubectl -n dv-daulet-tokhtarov-8576-prod exec deployment/dv-daulet-tokhtarov-8576-app -- id
uid=10001(app) gid=10001(app) groups=10001(app)
```

Artifact Registry `us-central1-docker.pkg.dev/dv-daulet-tokhtarov-8576-final/dv-daulet-tokhtarov-8576/language-courses` (evidence: `image.txt`). Every image is tagged with the commit SHA; a release adds the version tag to the same digest. There is no `latest`.

```text
DIGEST: sha256:de22e76f...   TAGS: 58baf35f6890b287035c3122ae48acdae5b3dbd8, v1.0.0
DIGEST: sha256:a41a6cf2...   TAGS: 97bb05e87c069dea8fb1977feeac11c9cae2c100, v0.2.0
DIGEST: sha256:ca4d3054...   TAGS: 31dd868435896a68db8038ae32177ef76ab69bad, v0.1.0
```

## 6. Orchestration

Three nodes, all with only an internal IP (evidence: `cluster.txt`):

```text
NAME                                                  STATUS   VERSION               INTERNAL-IP   EXTERNAL-IP
gke-dv-daulet-tokhta-dv-daulet-tokhta-4ebabc9f-8qvk   Ready    v1.36.4-gke.2377003   10.197.16.5   <none>
gke-dv-daulet-tokhta-dv-daulet-tokhta-4ebabc9f-kjsp   Ready    v1.36.4-gke.2377003   10.197.16.4   <none>
gke-dv-daulet-tokhta-dv-daulet-tokhta-4ebabc9f-n10l   Ready    v1.36.4-gke.2377003   10.197.16.8   <none>
```

Prod namespace:

```text
deployment.apps/dv-daulet-tokhtarov-8576-app         2/2
statefulset.apps/dv-daulet-tokhtarov-8576-postgres   1/1
ingress.networking.k8s.io/dv-daulet-tokhtarov-8576-app   136.81.55.58   80
horizontalpodautoscaler.autoscaling/dv-daulet-tokhtarov-8576-app   cpu: 54%/70%   2   6   2
poddisruptionbudget.policy/dv-daulet-tokhtarov-8576-app   MIN AVAILABLE 1
persistentvolumeclaim/data-dv-daulet-tokhtarov-8576-postgres-0   Bound   10Gi   standard-rwo
cronjob.batch/dv-daulet-tokhtarov-8576-backup   27 2 * * *   Etc/UTC
networkpolicy.networking.k8s.io/dv-daulet-tokhtarov-8576-postgres
externalsecret.external-secrets.io/dv-daulet-tokhtarov-8576-app   SecretSynced   True
externalsecret.external-secrets.io/dv-daulet-tokhtarov-8576-db    SecretSynced   True
```

Probes and resources ([k8s/base/app.yaml](k8s/base/app.yaml)): liveness `/healthz`, readiness `/readyz` (checks the database and the bucket), requests 50m CPU / 128Mi, limits 500m / 256Mi, `maxUnavailable: 0`, `preStop` sleep 10 s so the load balancer stops sending traffic before the process exits.

**HPA at 70 %.** `hey` ran inside the cluster for 150 s with 60 connections against `/api/items` (evidence: `hpa.txt`). CPU went to 918 % of the request and the HPA went from 2 to 6 replicas, spread over two nodes. All 23 360 requests got 200, p95 was 566 ms, p99 715 ms.

```text
cpu: 17%/70%    REPLICAS 2     (before)
cpu: 467%/70%   REPLICAS 2
cpu: 918%/70%   REPLICAS 6
Status code distribution:
  [200] 23360 responses
```

![Grafana during the load test: request rate, latency, ready pods vs HPA desired](docs/evidence/screenshots/10a-grafana-dashboard-red-pods.jpg)

**Node failure drill** (evidence: `drain.txt`). I cordoned and drained node `...8qvk`, which had three of the six app pods, while a loop called `/readyz` once a second. The PDB kept at least one pod up, the evicted pods moved to the other nodes, and all 60 calls returned 200. Two new pods stayed Pending for a minute because the remaining nodes had no free CPU; the four running pods carried the traffic. Then I uncordoned the node.

```text
node/gke-dv-daulet-tokhta-dv-daulet-tokhta-4ebabc9f-8qvk drained
$ sort /tmp/drain-codes.txt | uniq -c
     60 200
```

**Rolling update and rollback.** The first test (evidence: `cd_release_rollback.txt`) was not clean: a `curl` every 0.3 s through a password rotation restart and the whole `v1.0.1` production deploy gave 1482 × `200` and 1 × `000`, a request that hit a pod the load balancer had not dropped yet. In `v1.0.3` the pod sleeps 25 s in `preStop` instead of 10 (grace period 45 s), and a `BackendConfig` gives the load balancer 30 s of connection draining and a fast `/readyz` health check ([k8s/overlays/prod/backend-config.yaml](k8s/overlays/prod/backend-config.yaml)). The same test after the change, through `rollout restart` and `rollout undo` (evidence: `rollout.txt`):

ROLLOUT_EVIDENCE

Rollback through the pipeline (section 12) put `v1.0.0` back:

```text
$ gh workflow run cd.yml -f environment=production -f tag=v1.0.0     # run 48704813327, approved
$ curl -s http://136.81.55.58/info
{"app":"language-courses","owner":"Tokhtarov Daulet","version":"v1.0.0","git_sha":"58baf35f...","db_engine":"postgresql","storage_backend":"gcs","analytics":false}
```

## 7. Database: roles, password policy, backups

PostgreSQL 18.7 as a StatefulSet with a 10 GiB PVC in the prod namespace (evidence: `database.txt`). Roles are created by [k8s/base/postgres/10-roles.sh](k8s/base/postgres/10-roles.sh):

| Role | Can do | Used by |
|---|---|---|
| admin | owns the schema and the `items` table, DDL | migrations |
| app_rw | SELECT, INSERT, UPDATE, DELETE; no CREATE, not the owner | the app |
| app_ro | SELECT only | Grafana PostgreSQL datasource |
| metrics | `pg_monitor` | postgres-exporter |

```text
$ \dp items
 public | items | table | admin=arwdDxtm/admin + app_rw=arwd/admin + app_ro=r/admin
$ psql -U app_ro -c "INSERT INTO items ..."
ERROR:  permission denied for table items
$ psql -U app_rw -c 'DROP TABLE items'
ERROR:  must be owner of table items
$ psql -U app_rw -c 'CREATE TABLE hack(x int)'
ERROR:  permission denied for schema public
```

Password policy inside the database: `shared_preload_libraries=passwordcheck`, `passwordcheck.min_password_length=15`. passwordcheck also wants letters and non-letters, which fits "symbol not required" (a digit is enough).

```text
$ SHOW passwordcheck.min_password_length
 15
$ ALTER ROLE app_ro PASSWORD 'Spanish2026ab'
ERROR:  password is too short
DETAIL:  password must be at least "passwordcheck.min_password_length" (15) bytes long
$ ALTER ROLE app_ro PASSWORD 'onlylettershereplease'
ERROR:  password must contain both letters and nonletters
```

The same policy in the app (`/api/admin/check-password`), and in CI as the `password-policy` gate:

```text
"Spanish2026A"        -> {"ok":false, "rules":{"min_length":false, ...}}
"languagecourses2026" -> {"ok":false, "rules":{"has_upper":false, ...}}
"LanguageCourses2026" -> {"ok":true, "min_length":15, "require_symbol":false}
```

**Backups.** The CronJob runs `ops/backup.sh` at `27 2 * * *` UTC: `pg_dump -Fc` through `kubectl exec`, written to a temporary file, uploaded to `gs://dv-daulet-tokhtarov-8576-backups/postgres/` only if the dump is not empty. The pod gets bucket access through Workload Identity, and its Role can exec only into the PostgreSQL pod. The bucket deletes objects after 14 days. Evidence: `backup.txt`. I could not wait for a night run at 02:27 UTC before the defence, so the proof below is a Job created from the same CronJob template, which runs exactly what the schedule would run.

```text
$ kubectl -n dv-daulet-tokhtarov-8576-prod get cronjob dv-daulet-tokhtarov-8576-backup -o jsonpath='{.spec.schedule} {.spec.timeZone}'
27 2 * * * Etc/UTC
$ kubectl -n dv-daulet-tokhtarov-8576-prod create job --from=cronjob/dv-daulet-tokhtarov-8576-backup backup-evidence
$ kubectl -n dv-daulet-tokhtarov-8576-prod wait --for=condition=complete job/backup-evidence
job.batch/backup-evidence condition met
$ kubectl -n dv-daulet-tokhtarov-8576-prod logs job/backup-evidence
/tmp/kubectl: OK
backup ok: gs://dv-daulet-tokhtarov-8576-backups/postgres/campus-20261211T033323Z.dump (5081 bytes)
$ gcloud storage ls -l gs://dv-daulet-tokhtarov-8576-backups/postgres/
      5062  2026-12-11T02:45:05Z  gs://dv-daulet-tokhtarov-8576-backups/postgres/campus-20261211T024500Z.dump
      5081  2026-12-11T03:22:54Z  gs://dv-daulet-tokhtarov-8576-backups/postgres/campus-20261211T032247Z.dump
      5081  2026-12-11T03:33:30Z  gs://dv-daulet-tokhtarov-8576-backups/postgres/campus-20261211T033323Z.dump
$ gcloud storage buckets describe gs://dv-daulet-tokhtarov-8576-backups --format='json(lifecycle_config)'
"rule": [ { "action": { "type": "Delete" }, "condition": { "age": 14 } } ]
```

This job is the one from release `v1.0.2`. It took three tries to get here: the first scheduled run at 02:27 UTC failed because the gcloud image has no kubectl (fixed in #29 by downloading a checksummed kubectl), and the run after `v1.0.1` failed because that image has no curl either (fixed in #34 by moving to the alpine gcloud image). Since #29 the script writes the dump to a temporary file and uploads only a non-empty file, so a failed run can no longer leave an empty object for `restore.sh` to pick up.

**Restore test** (evidence: `restore.txt`): back up, delete all rows, restore, check.

```text
$ curl -s http://136.81.55.58/api/items | ... -> 3 courses
$ ops/backup.sh dv-daulet-tokhtarov-8576-prod dv-daulet-tokhtarov-8576-backups
backup ok: gs://dv-daulet-tokhtarov-8576-backups/postgres/campus-20261211T024500Z.dump (5062 bytes)
$ psql -U app_rw -c 'DELETE FROM items'
DELETE 3
$ curl ... -> 0 courses
$ ops/restore.sh dv-daulet-tokhtarov-8576-prod dv-daulet-tokhtarov-8576-backups
restoring gs://.../campus-20261211T024500Z.dump into dv-daulet-tokhtarov-8576-prod/dv-daulet-tokhtarov-8576-postgres-0 database campus
restore ok
$ curl ... -> 3 courses
```

ClickHouse: not required by my variant.

## 8. Secret management

All secrets live in GCP Secret Manager: `dv-daulet-tokhtarov-8576-{secret-key, db-postgres-password, db-admin-password, db-app-rw-password, db-app-ro-password, grafana-admin-password}`. `ops/init-secrets.sh` generates the values once; Terraform creates only the empty containers, so the state file holds no values.

![Secret Manager](docs/evidence/screenshots/08a-secret-manager.jpg)

External Secrets Operator reads them with Workload Identity ([k8s/platform/cluster-secret-store.yaml](k8s/platform/cluster-secret-store.yaml), [k8s/base/external-secrets.yaml](k8s/base/external-secrets.yaml)) and writes Kubernetes Secrets, which the app mounts as files (`*_FILE` variables). Evidence: `secrets.txt`.

```text
$ kubectl get clustersecretstore
dv-daulet-tokhtarov-8576-gcp   Valid   ReadWrite   True
$ kubectl get externalsecret -A
dv-daulet-tokhtarov-8576-mon       dv-daulet-tokhtarov-8576-grafana   SecretSynced   True
dv-daulet-tokhtarov-8576-prod      dv-daulet-tokhtarov-8576-app       SecretSynced   True
dv-daulet-tokhtarov-8576-prod      dv-daulet-tokhtarov-8576-db        SecretSynced   True
dv-daulet-tokhtarov-8576-staging   dv-daulet-tokhtarov-8576-app       SecretSynced   True
dv-daulet-tokhtarov-8576-staging   dv-daulet-tokhtarov-8576-db        SecretSynced   True
```

**Rotation.** `ops/rotate-db-password.sh <project>` makes a new `app_rw` password, sets it in PostgreSQL, adds a version in Secret Manager, forces ESO to sync, waits until the Kubernetes Secret has the new value, restarts the app and disables the old version.

```text
$ ops/rotate-db-password.sh dv-daulet-tokhtarov-8576-final
namespaces: dv-daulet-tokhtarov-8576-prod dv-daulet-tokhtarov-8576-staging
Created version [3] of the secret [dv-daulet-tokhtarov-8576-db-app-rw-password].
deployment "dv-daulet-tokhtarov-8576-app" successfully rolled out
deployment "dv-daulet-tokhtarov-8576-app" successfully rolled out
Disabled version [2] of the secret [dv-daulet-tokhtarov-8576-db-app-rw-password].
$ curl -s http://136.81.55.58/readyz
{"ready":true,"checks":{"db":true,"storage":true}}
```

The first version of the script rotated only the namespace you passed (that run is in `secrets.txt`). Staging and prod read the same Secret Manager entry, so after I rotated prod, staging got the new password from ESO while its own database still had the old one, and the staging app went into CrashLoopBackOff. I found it because the next two staging deploys timed out. PR #33 changed the script to update every namespace that syncs the secret; the output above is from the fixed script.

Nothing secret is in git or in the image: gitleaks checks the full history on every run, the image gets secrets only at runtime as mounted files, and CI uses no keys at all (section 12).

## 9. Security gates in CI

| Gate | Tool | Job in [ci.yml](.github/workflows/ci.yml) | Blocks merge |
|---|---|---|---|
| Secrets | gitleaks 8.30.1, full history | `secrets` | yes |
| Image | Trivy 0.69.3, HIGH and CRITICAL, `--ignore-unfixed` | `image` | yes |
| Dependencies | pip-audit | `dependencies` | yes |
| IaC | `trivy config` on Terraform, Kubernetes YAML and the Dockerfile | `iac` | yes |
| Password policy | `ops/check-password-policy.sh` against the running app | `password-policy` | yes |
| Tests | pytest | `test` | yes |

Tool binaries are downloaded with a pinned version and checked against a sha256; actions are pinned to a commit SHA.

A PR blocked by a gate: in #25 pip-audit failed on `requests 2.31.0` (known CVEs), the merge button was disabled, I pinned `requests==2.33.0` and the check went green.

![PR #25 blocked by the dependencies gate](docs/evidence/screenshots/09a-pr-blocked-by-pip-audit.jpg)

![All gates green on main](docs/evidence/screenshots/09b-ci-all-gates-green.jpg)

Accepted exceptions in [.trivyignore](.trivyignore), each with a reason:

- `AVD-GCP-0031`, public IP on the ops VM: it is the only machine in the public subnet, needs egress, and accepts only IAP SSH.
- `AVD-KSV-0053`, `pods/exec` in the backup Role: needed for `kubectl exec pg_dump`, limited by `resourceNames` to the PostgreSQL pod.

## 10. Monitoring

kube-prometheus-stack in `dv-daulet-tokhtarov-8576-mon`. ServiceMonitors scrape the app `/metrics` and postgres-exporter; node-exporter, kube-state-metrics, kubelet and the API server come with the chart. All 27 targets were `up` (evidence: `monitoring.txt`):

![Prometheus targets](docs/evidence/screenshots/10d-prometheus-targets-up.jpg)

Grafana dashboard [monitoring/dashboards/language-courses.json](monitoring/dashboards/language-courses.json): request rate by route, 5xx % with the 2 % line, p50 and p95 with the 800 ms line, ready pods against HPA desired, restarts, pod CPU, `pg_up`, connections, a SQL table read as `app_ro`, and app logs from Loki filtered by `request_id`. The screenshot in section 6 was taken during the load test.

Alert rules ([monitoring/alerts.yaml](monitoring/alerts.yaml)):

```text
LanguageCoursesHighErrorRate  | 100 * sum(rate(http_requests_total{status=~"5.."}[5m])) / sum(rate(http_requests_total[5m])) > 2   for 2m
LanguageCoursesHighLatencyP95 | 1000 * histogram_quantile(0.95, ...http_request_duration_seconds_bucket...) > 800                  for 5m
LanguageCoursesDatabaseDown   | pg_up{namespace="dv-daulet-tokhtarov-8576-prod"} == 0 or absent(...)
LanguageCoursesPodRestarting  | increase(kube_pod_container_status_restarts_total[15m]) > 2
```

**An alert fired on purpose** (evidence: `alert.txt`). I scaled PostgreSQL to 0 and sent traffic. Within three minutes Alertmanager had `LanguageCoursesDatabaseDown` and then `LanguageCoursesHighErrorRate` firing for prod; after scaling back to 1 both resolved.

```text
active LanguageCoursesDatabaseDown dv-daulet-tokhtarov-8576-prod 2026-12-11T02:55:18.301Z
active LanguageCoursesHighErrorRate dv-daulet-tokhtarov-8576-prod 2026-12-11T02:55:48.301Z
```

![Alertmanager with the two prod alerts firing](docs/evidence/screenshots/10c-alertmanager-alerts-firing.jpg)

The third alert in that list was `LanguageCoursesPodRestarting` for staging. It was real: the staging app had started crash looping after the password rotation at 02:45, which section 8 explains.

## 11. Logging

Loki (single binary, filesystem on a PVC, retention 7 days, `retention_enabled: true`) and Grafana Alloy, which reads the logs of every pod through the Kubernetes API (`loki.source.kubernetes`). The app writes JSON logs with a `request_id` and returns the same value in the `x-request-id` header. Why this setup: [ADR 0002](docs/adr/0002-logging-loki-alloy.md). Evidence: `logs.txt`.

```text
request_id from the x-request-id response header: 96694ea2684e4089
{namespace="dv-daulet-tokhtarov-8576-prod", app="app"} | json | request_id="96694ea2684e4089"
dv-daulet-tokhtarov-8576-app-77cfc7b4c6-926vb {"ts": "2026-12-11T02:46:09.026+00:00", "level": "INFO", "logger": "campus", "msg": "request", "request_id": "96694ea2684e4089", "method": "GET", "path": "/api/items", "status": 200, "duration_ms": 9.4}
```

The same search in Grafana for another request, next to the database panels (the dip in `pg_up` is the alert drill from section 10, and the table is read as `app_ro`):

![Loki logs by request_id and the database panels](docs/evidence/screenshots/11a-loki-request-id-and-db-panels.jpg)

## 12. CI/CD

Workflows: [ci.yml](.github/workflows/ci.yml) runs the gates on every PR and push. [cd.yml](.github/workflows/cd.yml) builds and pushes the image on `main` and deploys it to staging; a `v*` tag adds the version tag to the image that CI already scanned and deploys it to production after approval; `workflow_dispatch` with an environment and a tag redeploys any earlier version (rollback).

The `production` environment needs my review:

![production environment with a required reviewer](docs/evidence/screenshots/12a-environment-production-reviewer.jpg)

![Release run waiting for approval](docs/evidence/screenshots/12b-release-waiting-for-approval.jpg)

![v1.0.0 approved and deployed](docs/evidence/screenshots/12c-release-v1.0.0-approved-deployed.jpg)

Runs to look at:

| What | Run |
|---|---|
| PR blocked by a gate (#25, pip-audit) | [48694894151](https://github.com/singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform/actions/runs/48694894151) |
| CI on main, all gates green | [48703102941](https://github.com/singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform/actions/runs/48703102941) |
| main deployed to staging | [48700067484](https://github.com/singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform/actions/runs/48700067484) |
| tag v1.0.0, approved, deployed to prod | [48698835698](https://github.com/singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform/actions/runs/48698835698) |
| tag v1.0.1, approved, deployed to prod | [48703252052](https://github.com/singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform/actions/runs/48703252052) |
| rollback to v1.0.0 with `workflow_dispatch` | [48704813327](https://github.com/singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform/actions/runs/48704813327) |
| tag v1.0.3 (HTTPS), approved, deployed to prod; the first try failed on RBAC, see section 16 | [48726564350](https://github.com/singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform/actions/runs/48726564350) |
| tag v1.0.2, approved, deployed to prod | [48706268761](https://github.com/singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform/actions/runs/48706268761) |

Cloud access from CI is Workload Identity Federation (`google-github-actions/auth` with `workload_identity_provider`). The provider accepts only tokens where `assertion.repository == 'singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform'`. GitHub has no cloud keys, only three repository variables: `GCP_PROJECT_ID`, `GCP_WIF_PROVIDER`, `GCP_CI_SA`. CI reaches the private cluster through the GKE DNS endpoint, which checks Google IAM.

## 13. Infrastructure as code

[infra/](infra/): `versions.tf` (GCS backend), `variables.tf`, `network.tf` (VPC, subnets, Cloud NAT, firewall), `gke.tf`, `registry-storage-secrets.tf`, `iam.tf` (APIs, service accounts, Workload Identity, WIF), `ops-vm.tf`, `outputs.tf`. State is in `gs://dv-daulet-tokhtarov-8576-final-tfstate` (versioned); `*.tfstate` and `*.tfvars` are in `.gitignore`.

Clean plan after apply (evidence: `terraform_plan.txt`):

```text
$ terraform -chdir=infra plan -input=false -no-color
No changes. Your infrastructure matches the configuration.
```

From zero: [ops/up.sh](ops/up.sh) takes a project ID, a billing account and the GitHub repo. It creates the project, links billing, makes the state bucket, sets a $30 budget with alerts, writes `terraform.tfvars`, runs `terraform apply`, deletes the default network, generates the secrets, installs ESO, kube-prometheus-stack, Loki and Alloy (`ops/install-platform.sh`) and sets the GitHub variables. After that a push to `main` or a tag deploys the app. I built the platform this way for this report, and `terraform apply` from zero found the Workload Identity ordering bug fixed in #20.

**Teardown** (evidence: `teardown.txt`). [ops/teardown.sh](ops/teardown.sh) removes everything that costs money: the app, monitoring and ESO namespaces (so GKE deletes the load balancer and the PVC disks it created), then `terraform destroy` on the cluster, Cloud NAT and the ops VM. Prod was serving `v1.0.2` when the teardown started. The second run (after the fix below) printed:

```text
teardown started 2026-12-11T03:50:33Z
namespace "dv-daulet-tokhtarov-8576-prod" deleted
namespace "dv-daulet-tokhtarov-8576-staging" deleted
namespace "dv-daulet-tokhtarov-8576-mon" deleted
Destroy complete! Resources: 4 destroyed.
--- left over (each list must be empty)
Listed 0 items.
Listed 0 items.
Listed 0 items.
teardown finished 2026-12-11T03:59:47Z

$ gcloud compute disks list
Listed 0 items.
$ gcloud compute addresses list
Listed 0 items.
```

The first attempt deleted all four namespaces at once. The External Secrets controller disappeared first, so nobody removed the finalizers on the ExternalSecrets and the other namespaces hung in `Terminating`. I deleted the stale ESO webhook, cleared the finalizers by hand, and changed the script to delete the ESO namespace last.

The VPC, service accounts, the Workload Identity pool, the registry with its images, the buckets and the secrets stay. They cost cents a month, and a deleted Workload Identity pool keeps its ID reserved for 30 days, so destroying it would block the next `terraform apply` with the same names. **Rebuild after the teardown.** I ran `ops/up.sh` on the same project to check that the platform comes back. The first run failed: I had exported an access token by hand, it expired while the cluster was being created, Terraform got `401` and could not save its state, and the cluster came back tainted. I pushed the saved `errored.tfstate`, released my own stale lock, and the second run replaced the cluster and finished with `UP-OK`. `up.sh` now refuses a hand-exported token and checks the Cloud Shell credentials first. Then `main` deployed to staging and `v1.0.3` to prod.

## 14. Decisions (ADRs)

| # | Decision | Alternatives | Why |
|---|---|---|---|
| [0001](docs/adr/0001-gke-standard-zonal.md) | GKE Standard, zonal, 3 private Spot e2-medium nodes | k3s on VMs, Autopilot, regional GKE, on-demand nodes | variant says managed if credits; the free tier covers one zonal cluster fee; node drill is possible; Spot is about a sixth of the price |
| [0002](docs/adr/0002-logging-loki-alloy.md) | Loki single binary + Alloy via the Kubernetes API, 7 days | Alloy DaemonSet, Loki on GCS | the variant's stack in the smallest setup that still collects every pod |
| [0003](docs/adr/0003-secrets-external-secrets.md) | Secret Manager to External Secrets with Workload Identity | sync job in CI, Secrets Store CSI driver | no keys, automatic sync, rotation is one script |
| [0004](docs/adr/0004-backups-pgdump-to-gcs.md) | nightly `pg_dump` CronJob to GCS, 14 day lifecycle | disk snapshots, WAL archiving | portable dumps, one script for cron and for people |
| [0005](docs/adr/0005-cicd-wif-and-environments.md) | WIF, staging on `main`, approved prod on tags | JSON key, self-hosted runner, Argo CD | no long-lived keys; prod runs exactly the image CI scanned |

## 15. Cost and teardown

Estimate for us-central1 if it ran all month: 3 × e2-medium Spot about $22, HTTP load balancer about $18, Cloud NAT about $3, disks about $5, ops VM public IP about $4. The management fee of one zonal cluster and the e2-micro VM are covered by the free tier. That is about $52 a month, or $1.70 a day. The platform ran only while I built it and collected evidence (about 5 hours), and the budget alert was set at $30. After the teardown in section 13 nothing billable was left running; I brought the platform back for the defence and keep it up only until then.

## 16. Problems I hit and what I changed

Most of the fix PRs came from running the real platform, not from the first design:

| Problem | How it showed up | Fix |
|---|---|---|
| Workload Identity IAM bindings created before the cluster | first `terraform apply` failed with 400: the `svc.id.goog` pool did not exist yet | `depends_on` on the cluster (#20) |
| Not enough CPU | staging PostgreSQL Pending with "Insufficient cpu" on 2 nodes, later prod too | 3 nodes (#22), requests lowered to measured use (#27) |
| Default VPC with SSH/RDP open to the world | found while listing firewall rules | `up.sh` deletes it (#24) |
| `requests` with known CVEs | pip-audit blocked PR #25 | pinned 2.33.0 (#25) |
| Backup job had no kubectl | the 02:27 UTC run failed and left empty dumps | download a pinned, checksummed kubectl; upload only non-empty dumps (#29) |
| Backup image had no curl either | the manual run after v1.0.1 failed | alpine gcloud image, tested with a throwaway pod first (#34) |
| Rotation broke staging | staging CrashLoopBackOff, two staging deploys timed out | rotate every namespace that shares the secret (#33) |
| gitleaks false positive on secret names | CI `secrets` failed on the evidence branch | allowlist for prefixed names only (#31) |
| One request lost during a rollout | 1 × `000` in 1483 calls | `preStop` 25 s, BackendConfig draining (#37) |
| No HTTPS | plain HTTP only | static IP, managed certificate for `<ip>.sslip.io` (#37) |
| Rebuild with a hand-exported token | `401` in the middle of `terraform apply`, state not saved, tainted cluster | `up.sh` checks credentials and refuses the token (#37) |
| CI could not create the new GKE objects | `v1.0.3` prod deploy: Forbidden on `managedcertificates`, `backendconfigs` | CI role extended (#38) |
| Empty registry after a rebuild | a manual deploy of an old tag would find no image | manual deploys rebuild a missing image from the tag (#35) |
| Teardown hung | namespaces stuck in Terminating after ESO was deleted first | delete the ESO namespace last (`ops/teardown.sh`) |

What I would do next: a real domain and an HTTP to HTTPS redirect once the certificate is active, a slimmer base image (the current one is 487 MB), WAL archiving for point in time recovery, and separate Secret Manager entries per environment so a staging rotation can never touch prod.

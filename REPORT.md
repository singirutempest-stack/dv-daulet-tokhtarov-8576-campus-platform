# CSS4003 DevOps 2 · Final project report

| | |
|---|---|
| Student | Tokhtarov Daulet, `<student ID>` |
| Repository | https://github.com/singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform |
| Final release | `v1.0.3` (earlier tags: `v0.1.0`, `v0.2.0`, `v1.0.0`, `v1.0.1`, `v1.0.2`) |
| Cloud | GCP, free trial credit |
| Live demo | https://136-81-55-58.sslip.io, shown live at the defence |
| Evidence | command output in [docs/evidence/](docs/evidence/), screenshots in [docs/evidence/screenshots/](docs/evidence/screenshots/) |

I built a small platform for a language courses app: GKE, PostgreSQL in the cluster, secrets from Secret Manager, Prometheus, Grafana and Loki, and GitHub Actions that deploy to staging on every merge and to prod after my approval. Most of the output in this report comes from `ops/evidence.sh`, which runs the checks against the live platform and saves each one as `docs/evidence/<name>.txt`. The code blocks below are short cuts from those files.

Where to look for each part of the brief:

| Area | Section | Evidence files |
|---|---|---|
| Linux scripts, ops VM | 2 | `linux.txt` |
| Git flow, releases | 3 | screenshots 03a to 03e |
| Network, HTTPS, no keys | 4 | `network.txt`, `https.txt`, `identity.txt` |
| Image and registry | 5 | `image.txt` |
| Kubernetes, HPA, node drain, rollout | 6 | `cluster.txt`, `hpa.txt`, `drain.txt`, `rollout.txt` |
| Database, backups, restore | 7 | `database.txt`, `backup.txt`, `restore.txt` |
| Secrets and rotation | 8 | `secrets.txt` |
| CI security gates | 9 | screenshots 09a, 09b |
| Monitoring and alerts | 10 | `monitoring.txt`, `alert.txt` |
| Logs | 11 | `logs.txt` |
| CI/CD, approval, rollback | 12 | `cd_release_rollback.txt`, screenshots 12a to 12c |
| Terraform, teardown, rebuild | 13 | `terraform_plan.txt`, `teardown.txt` |

## 0. My variant

| Field | Value | Where it is set |
|---|---|---|
| theme | Language courses | `APP_NAME=language-courses` in `k8s/base/kustomization.yaml`; `language` field in `app/db.py`, `app/main.py` |
| resource_prefix | dv-daulet-tokhtarov-8576 | `var.prefix` in `infra/variables.tf`; `namePrefix` in `k8s/overlays/*/kustomization.yaml`; namespaces `-prod`, `-staging`, `-mon`, `-eso`; Helm `fullnameOverride` |
| vpc_cidr | 10.197.0.0/16 | `infra/network.tf`; `terraform output subnets` in section 4 |
| db_engine | postgresql | `k8s/base/postgres/statefulset.yaml`, PostgreSQL 18.7 |
| clickhouse_required | no | not deployed; `/info` returns `"analytics": false` |
| cluster | managed-k8s-if-credits | GKE Standard, zonal, 3 × e2-medium Spot nodes in `infra/gke.tf` |
| logging_stack | loki-alloy | `monitoring/loki-values.yaml`, `monitoring/alloy-config.alloy` |
| password_min_length | 15 | `passwordcheck.min_password_length=15` in PostgreSQL; `PASSWORD_MIN_LENGTH=15` in the app ConfigMap and in `ci.yml` |
| password_require_symbol | no | `PASSWORD_REQUIRE_SYMBOL=false` in `app/security.py`, the ConfigMap and `ci.yml` |
| hpa_cpu_target | 70 | `k8s/overlays/prod/hpa.yaml` |
| alert_error_rate_pct | 2 | `LanguageCoursesHighErrorRate` in `monitoring/alerts.yaml` |
| alert_p95_ms | 800 | `LanguageCoursesHighLatencyP95` in `monitoring/alerts.yaml` |
| backup_cron_utc | 27 2 * * * | `k8s/overlays/prod/backup-cronjob.yaml`, `timeZone: Etc/UTC` |
| backup_retention_days | 14 | lifecycle rule on the backup bucket in `infra/registry-storage-secrets.tf` |

## 1. Architecture

![Architecture](docs/evidence/architecture.png)

The diagram is drawn from the Mermaid chart in [README.md](README.md#architecture).

Traffic comes in one way: the GKE Ingress, an external HTTP(S) load balancer on the reserved IP `136.81.55.58` with a Google-managed certificate for `136-81-55-58.sslip.io`. Behind it, the app, PostgreSQL and the monitoring stack run on three GKE nodes in the private subnet `10.197.16.0/20`. The nodes have no public IPs; they reach the internet through Cloud NAT. The one VM with a public IP is the small ops VM in `10.197.0.0/24`, and its firewall only lets in SSH from Google IAP.

Secrets live in Secret Manager and reach the pods through External Secrets. Images sit in Artifact Registry. Backups go to a Cloud Storage bucket that deletes anything older than 14 days. GitHub Actions talks to GCP through Workload Identity Federation and the pods use Workload Identity, so I never created a service account key.

Staging and prod are two namespaces in the same cluster, built from one Kustomize base with two overlays. Prod has a few extra pieces: the Ingress, the HPA, the PodDisruptionBudget and the backup CronJob.

## 2. Linux operations

The scripts are in [ops/](ops/): `backup.sh`, `restore.sh` and `healthcheck.sh`, plus helpers for secrets, rotation, platform install, the password check, rebuild (`up.sh`), teardown and evidence. Each one runs with `set -euo pipefail`, prints a usage line and exits with 2 when the arguments are wrong, and exits with 1 when the work itself fails.

```text
$ ops/backup.sh
usage: ops/backup.sh <namespace> <bucket>   e.g. ops/backup.sh dv-daulet-tokhtarov-8576-prod dv-daulet-tokhtarov-8576-backups
(exit code 2)

$ ops/healthcheck.sh http://127.0.0.1:9
2026-12-11T06:54:29Z /healthz 000
UNHEALTHY: http://127.0.0.1:9/healthz returned 000
(exit code 1)

$ ops/healthcheck.sh http://136.81.55.58
2026-12-11T06:54:29Z /healthz 200 {"status":"ok"}
2026-12-11T06:54:29Z /readyz 200 {"ready":true,"checks":{"db":true,"storage":true}}
healthy: http://136.81.55.58
```

In the first evidence run the unreachable case printed `000000`, because curl already writes `000` and the script added its own. PR #32 fixed that.

Terraform builds the ops VM with a startup script ([infra/ops-vm-startup.sh.tftpl](infra/ops-vm-startup.sh.tftpl)) that installs `healthcheck.sh` and a systemd timer running it every 5 minutes. The URL to check comes from Terraform too, so nothing has to be set by hand after a rebuild. I only get into the VM through IAP:

```text
$ gcloud compute ssh dv-daulet-tokhtarov-8576-ops --zone us-central1-a --tunnel-through-iap --command '...'
NEXT                        LEFT          LAST                        PASSED  UNIT              ACTIVATES
Fri 2026-12-11 06:59:12 UTC 4min 36s left Fri 2026-12-11 06:54:12 UTC 23s ago healthcheck.timer healthcheck.service
healthcheck-from-metadata.sh[3042]: 2026-12-11T06:54:12Z /healthz 200 {"status":"ok"}
healthcheck-from-metadata.sh[3042]: 2026-12-11T06:54:12Z /readyz 200 {"ready":true,"checks":{"db":true,"storage":true}}
healthcheck-from-metadata.sh[3042]: healthy: https://136-81-55-58.sslip.io
```

The database backup is a Kubernetes CronJob rather than a cron entry on the VM, since the database runs in the cluster (section 7).

## 3. Git workflow

`main` is protected. Every change needs a pull request, the six CI checks (`test`, `password-policy`, `dependencies`, `secrets`, `iac`, `image`) have to pass, force pushes and deletions are blocked, and admins follow the same rules.

![Branch protection: PR and required checks](docs/evidence/screenshots/03a-branch-protection-pr-and-checks.jpg)

![Branch protection: no bypass, no force push](docs/evidence/screenshots/03b-branch-protection-force-push.jpg)

I merged 24 pull requests (#2 to #38) and this report is the 25th. Each came from its own branch with an issue and a Conventional Commit title (`feat`, `fix`, `ci`, `docs`, `chore`). About half of them fix things that broke while the platform was running; section 16 lists them.

![Merged pull requests](docs/evidence/screenshots/03c-merged-pull-requests.jpg)

Release notes come from [CHANGELOG.md](CHANGELOG.md). This is `v1.0.2`; `v1.0.3` looks the same with the HTTPS changes:

![Release v1.0.2 with notes from the changelog](docs/evidence/screenshots/03e-release-v1.0.2.jpg)

gitleaks scans the whole history (`fetch-depth: 0`) on every run, and once it did stop a PR. The evidence branch had the output of `terraform output secret_ids`, which is a list of secret names, and the generic-api-key rule took one of the names for a key. I checked that it really was only a name and added an allowlist entry that matches values starting with my prefix and nothing else ([.gitleaks.toml](.gitleaks.toml), PR #31). The next run passed.

## 4. Cloud and network

The VPC is `dv-daulet-tokhtarov-8576-vpc`, cut from my CIDR:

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

### Firewall

| Rule | Source | Ports | Why |
|---|---|---|---|
| dv-daulet-tokhtarov-8576-allow-iap-ssh | 35.235.240.0/20 (IAP) | tcp/22, tag `dv-daulet-tokhtarov-8576-ops` | SSH to the ops VM, only through Identity-Aware Proxy |
| dv-daulet-tokhtarov-8576-deny-all-ingress | 0.0.0.0/0 | all, priority 65000, logged | explicit default deny |
| gke-...-all, gke-...-vms (GKE) | pods 10.197.64.0/18, nodes 10.197.16.0/20 | all | traffic inside the cluster |
| k8s-fw-l7-... (Ingress) | 130.211.0.0/22, 35.191.0.0/16 | tcp/8000 | load balancer and its health checks to the pods |

![Firewall rules](docs/evidence/screenshots/04b-firewall-rules.jpg)

Every new GCP project gets a `default` network with SSH and RDP open to 0.0.0.0/0. I did not use it, but those rules were live anyway, so `ops/up.sh` deletes it (PR #24).

### HTTPS

A managed certificate needs a DNS name pointing at the load balancer, and I did not want to buy a domain for a course project. sslip.io solves this: `136-81-55-58.sslip.io` resolves to `136.81.55.58`. Terraform reserves the IP ([infra/ingress-ip.tf](infra/ingress-ip.tf)) and exports the host name, `ops/up.sh` saves it as the GitHub variable `APP_HOST`, and the deploy job puts it into the `ManagedCertificate` ([k8s/overlays/prod/managed-cert.yaml](k8s/overlays/prod/managed-cert.yaml)).

```text
$ kubectl -n dv-daulet-tokhtarov-8576-prod get managedcertificate dv-daulet-tokhtarov-8576-app
NAME                           AGE   STATUS
dv-daulet-tokhtarov-8576-app   38m   Active

$ curl -sS -o /dev/null -w 'https %{http_code} verify=%{ssl_verify_result}\n' https://136-81-55-58.sslip.io/healthz
https 200 verify=0

$ openssl s_client -connect 136-81-55-58.sslip.io:443 ... | openssl x509 -noout -subject -issuer -dates
subject=CN = 136-81-55-58.sslip.io
issuer=C = US, O = Google Trust Services, CN = WR3
notBefore=Dec 11 05:22:31 2026 GMT
notAfter=Jan 25 06:16:05 2027 GMT
```

I left plain HTTP open on purpose. After a rebuild Google takes 15 to 60 minutes to issue the certificate (this time it showed `Active` within 40 minutes), and a forced redirect would make the app unreachable for all that time.

### The database is not reachable from outside

```text
$ kubectl -n dv-daulet-tokhtarov-8576-prod get svc dv-daulet-tokhtarov-8576-postgres
NAME                                TYPE        CLUSTER-IP      EXTERNAL-IP   PORT(S)
dv-daulet-tokhtarov-8576-postgres   ClusterIP   10.197.43.213   <none>        5432/TCP,9187/TCP

$ timeout 6 bash -c '</dev/tcp/136.81.55.58/5432' && echo open || echo 'closed or filtered'
closed or filtered
$ timeout 6 bash -c '</dev/tcp/10.197.16.5/5432' && echo open || echo 'closed or filtered'
closed or filtered

# staging trying to reach the prod database: the NetworkPolicy drops it
$ kubectl -n dv-daulet-tokhtarov-8576-staging run np-probe --rm -i --image=busybox:1.37 -- nc -vz -w 3 dv-daulet-tokhtarov-8576-postgres.dv-daulet-tokhtarov-8576-prod 5432
nc: dv-daulet-tokhtarov-8576-postgres.dv-daulet-tokhtarov-8576-prod (10.197.43.213:5432): Connection timed out
```

### No keys on machines

The nodes run as their own service account, and neither it nor the CI account has a user-managed key. A pod that asks the metadata server who it is gets the Workload Identity pool back, not the node account, so it cannot borrow the node's rights:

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

The [Dockerfile](Dockerfile) has two stages: the first builds a virtualenv, the second copies it into a clean `python:3.12-slim`. The app runs as uid 10001 and the image has a `HEALTHCHECK`. CI prints the size and scans the image before anything gets pushed; run [48703102941](https://github.com/singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform/actions/runs/48703102941) shows `image size 487MB`.

```text
$ kubectl -n dv-daulet-tokhtarov-8576-prod exec deployment/dv-daulet-tokhtarov-8576-app -- id
uid=10001(app) gid=10001(app) groups=10001(app)
```

Images go to `us-central1-docker.pkg.dev/dv-daulet-tokhtarov-8576-final/dv-daulet-tokhtarov-8576/language-courses`, tagged with the commit SHA. A release adds the version tag to the same digest, and nothing is ever tagged `latest`:

```text
DIGEST: sha256:de22e76f...   TAGS: 58baf35f6890b287035c3122ae48acdae5b3dbd8, v1.0.0
DIGEST: sha256:a41a6cf2...   TAGS: 97bb05e87c069dea8fb1977feeac11c9cae2c100, v0.2.0
DIGEST: sha256:ca4d3054...   TAGS: 31dd868435896a68db8038ae32177ef76ab69bad, v0.1.0
```

## 6. Orchestration

Three nodes, internal IPs only (this listing is from the first build; the rebuild in section 13 gave new node names):

```text
NAME                                                  STATUS   VERSION               INTERNAL-IP   EXTERNAL-IP
gke-dv-daulet-tokhta-dv-daulet-tokhta-4ebabc9f-8qvk   Ready    v1.36.4-gke.2377003   10.197.16.5   <none>
gke-dv-daulet-tokhta-dv-daulet-tokhta-4ebabc9f-kjsp   Ready    v1.36.4-gke.2377003   10.197.16.4   <none>
gke-dv-daulet-tokhta-dv-daulet-tokhta-4ebabc9f-n10l   Ready    v1.36.4-gke.2377003   10.197.16.8   <none>
```

What runs in prod:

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

The app ([k8s/base/app.yaml](k8s/base/app.yaml)) has a liveness probe on `/healthz` and a readiness probe on `/readyz`, which checks the database and the bucket. Requests are 50m CPU and 128Mi, limits 500m and 256Mi. Rollouts use `maxUnavailable: 0`, and each pod sleeps 25 s in `preStop` so the load balancer stops sending it traffic before the process exits.

### HPA at 70 %

I ran `hey` inside the cluster for 150 s with 60 connections against `/api/items`. CPU climbed to 918 % of the request, and the HPA went from 2 to 6 replicas spread over two nodes. All 23 360 requests returned 200; p95 was 566 ms and p99 715 ms.

```text
cpu: 17%/70%    REPLICAS 2     (before)
cpu: 467%/70%   REPLICAS 2
cpu: 918%/70%   REPLICAS 6
Status code distribution:
  [200] 23360 responses
```

![Grafana during the load test: request rate, latency, ready pods vs HPA desired](docs/evidence/screenshots/10a-grafana-dashboard-red-pods.jpg)

### Losing a node

I cordoned and drained `...8qvk`, which held three of the six app pods, with a loop calling `/readyz` every second. The PDB kept at least one pod up and the evicted ones moved to the other nodes. All 60 calls returned 200. Two of the new pods sat in Pending for about a minute because the remaining nodes were out of CPU, and the four running pods handled the traffic meanwhile. Then I uncordoned the node.

```text
node/gke-dv-daulet-tokhta-dv-daulet-tokhta-4ebabc9f-8qvk drained
$ sort /tmp/drain-codes.txt | uniq -c
     60 200
```

### Rolling update and rollback

This one took two rounds. In the first, a `curl` every 0.3 s through a password rotation restart and the whole `v1.0.1` prod deploy gave 1482 × `200` and 1 × `000`: one request waited more than 3 s and gave up (evidence: `cd_release_rollback.txt`). With the old 10 s `preStop` a pod could stop before the load balancer had dropped it.

In `v1.0.3` the `preStop` is 25 s (grace period 45 s), and a `BackendConfig` gives the load balancer 30 s of connection draining and a faster `/readyz` health check ([k8s/overlays/prod/backend-config.yaml](k8s/overlays/prod/backend-config.yaml)). Then I ran the same kind of test through `rollout restart` and `rollout undo`:

```text
$ kubectl -n dv-daulet-tokhtarov-8576-prod rollout restart deployment/dv-daulet-tokhtarov-8576-app
deployment "dv-daulet-tokhtarov-8576-app" successfully rolled out
$ kubectl -n dv-daulet-tokhtarov-8576-prod rollout undo deployment/dv-daulet-tokhtarov-8576-app
deployment "dv-daulet-tokhtarov-8576-app" successfully rolled out

$ awk '{print $1}' /tmp/rollout-codes.txt | sort | uniq -c
      1 000
    172 200
$ sort -k2 -n /tmp/rollout-codes.txt | tail -3      # code, seconds, time
200 0.855462 06:31:00
200 1.246337 06:30:52
000 3.002881 06:31:12
```

So it is still not perfect: one call in 173 timed out, and one more took 1.2 s. There were no 5xx at all. For comparison, 300 calls with no rollout going on were all 200 and the slowest took 0.43 s. My guess is a slow first request on a freshly started pod, but I ran out of time to prove it. A warm-up request before the pod reports ready would be my next try.

While writing the evidence script I also found that its traffic loop stopped at the first timeout (`set -e` plus curl's exit code). That is why an earlier version of this report quoted "1 of 14 calls". The loop now keeps going and logs the latency of each call.

Rollback through the pipeline (section 12) brought `v1.0.0` back:

```text
$ gh workflow run cd.yml -f environment=production -f tag=v1.0.0     # run 48704813327, approved
$ curl -s http://136.81.55.58/info
{"app":"language-courses","owner":"Tokhtarov Daulet","version":"v1.0.0","git_sha":"58baf35f...","db_engine":"postgresql","storage_backend":"gcs","analytics":false}
```

## 7. Database: roles, password policy, backups

PostgreSQL 18.7 runs as a StatefulSet with a 10 GiB volume in the prod namespace. [k8s/base/postgres/10-roles.sh](k8s/base/postgres/10-roles.sh) creates four roles:

| Role | Can do | Used by |
|---|---|---|
| admin | owns the schema and the `items` table, DDL | migrations |
| app_rw | SELECT, INSERT, UPDATE, DELETE; no CREATE, not the owner | the app |
| app_ro | SELECT only | Grafana's PostgreSQL datasource |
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

### Password policy

The database enforces it itself: `shared_preload_libraries=passwordcheck` with `passwordcheck.min_password_length=15`. passwordcheck also wants at least one non-letter, which fits "symbol not required" since a digit is enough.

```text
$ SHOW passwordcheck.min_password_length
 15
$ ALTER ROLE app_ro PASSWORD 'Spanish2026ab'
ERROR:  password is too short
DETAIL:  password must be at least "passwordcheck.min_password_length" (15) bytes long
$ ALTER ROLE app_ro PASSWORD 'onlylettershereplease'
ERROR:  password must contain both letters and nonletters
```

The app checks the same rules at `/api/admin/check-password`, and CI calls that endpoint in the `password-policy` gate:

```text
"Spanish2026A"        -> {"ok":false, "rules":{"min_length":false, ...}}
"languagecourses2026" -> {"ok":false, "rules":{"has_upper":false, ...}}
"LanguageCourses2026" -> {"ok":true, "min_length":15, "require_symbol":false}
```

### Backups

At `27 2 * * *` UTC the CronJob runs `ops/backup.sh`. It takes a `pg_dump -Fc` through `kubectl exec`, writes it to a temporary file and uploads it to `gs://dv-daulet-tokhtarov-8576-backups/postgres/`, but only if the file is not empty. The pod reaches the bucket through Workload Identity, and its Role may exec into the PostgreSQL pod and nothing else. The bucket deletes objects after 14 days.

The defence is the same day, so a night run at 02:27 UTC was not going to happen in time. I created a Job from the CronJob instead; it runs exactly the same template:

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

It took three tries to get this green. The real 02:27 run failed because the gcloud image has no kubectl, so I made the job download a pinned kubectl and check its sha256 (#29). The next run failed because that image has no curl either, and I moved the job to the alpine gcloud image after testing it in a throwaway pod (#34). Since #29 a failed run can no longer leave an empty dump for `restore.sh` to pick up.

### Restore test

Back up, delete every row, restore, check:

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

My variant does not need ClickHouse, so there is none.

## 8. Secret management

Six secrets live in GCP Secret Manager: `dv-daulet-tokhtarov-8576-{secret-key, db-postgres-password, db-admin-password, db-app-rw-password, db-app-ro-password, grafana-admin-password}`. `ops/init-secrets.sh` generates the values once. Terraform only creates the empty containers, so no value ever lands in the state file.

![Secret Manager](docs/evidence/screenshots/08a-secret-manager.jpg)

External Secrets Operator reads them with Workload Identity ([k8s/platform/cluster-secret-store.yaml](k8s/platform/cluster-secret-store.yaml), [k8s/base/external-secrets.yaml](k8s/base/external-secrets.yaml)) and writes Kubernetes Secrets, which the app mounts as files through `*_FILE` variables.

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

### Rotation

`ops/rotate-db-password.sh <project>` generates a new `app_rw` password, sets it in PostgreSQL, adds a new version in Secret Manager, makes ESO sync right away, waits until the Kubernetes Secret holds the new value, restarts the app and disables the old version.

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

My first version of the script rotated only the namespace I gave it (that run is in `secrets.txt`). Staging and prod read the same Secret Manager entry, though. After I rotated prod, ESO handed the new password to staging, while the staging database still had the old one, and the staging app went into CrashLoopBackOff. I noticed only because the next two staging deploys timed out. PR #33 made the script update every namespace that syncs the secret, and the output above is from that version.

Git and the image contain no secrets. gitleaks checks the whole history on every run, the container gets its secrets at runtime as files, and CI has no keys at all (section 12).

## 9. Security gates in CI

| Gate | Tool | Job in [ci.yml](.github/workflows/ci.yml) | Blocks merge |
|---|---|---|---|
| Secrets | gitleaks 8.30.1, full history | `secrets` | yes |
| Image | Trivy 0.69.3, HIGH and CRITICAL, `--ignore-unfixed` | `image` | yes |
| Dependencies | pip-audit | `dependencies` | yes |
| IaC | `trivy config` on Terraform, Kubernetes YAML and the Dockerfile | `iac` | yes |
| Password policy | `ops/check-password-policy.sh` against the running app | `password-policy` | yes |
| Tests | pytest | `test` | yes |

Tool versions are pinned and each download is checked against a sha256. Actions are pinned to commit SHAs.

The gates did block real work. In #25 pip-audit failed on `requests 2.31.0`, which has known CVEs, and GitHub greyed out the merge button. I pinned `requests==2.33.0` and the check went green.

![PR #25 blocked by the dependencies gate](docs/evidence/screenshots/09a-pr-blocked-by-pip-audit.jpg)

![All gates green on main](docs/evidence/screenshots/09b-ci-all-gates-green.jpg)

Two findings are accepted in [.trivyignore](.trivyignore), each with its reason. `AVD-GCP-0031` is the public IP of the ops VM, which is the only machine in the public subnet, needs egress, and accepts nothing but IAP SSH. `AVD-KSV-0053` is `pods/exec` in the backup Role, which `kubectl exec pg_dump` needs; `resourceNames` limits it to the PostgreSQL pod.

## 10. Monitoring

kube-prometheus-stack runs in `dv-daulet-tokhtarov-8576-mon`. My ServiceMonitors scrape the app's `/metrics` and postgres-exporter; node-exporter, kube-state-metrics, the kubelet and the API server come with the chart. All 27 targets were up:

![Prometheus targets](docs/evidence/screenshots/10d-prometheus-targets-up.jpg)

The Grafana dashboard ([monitoring/dashboards/language-courses.json](monitoring/dashboards/language-courses.json)) shows request rate by route, 5xx % with a line at 2 %, p50 and p95 with a line at 800 ms, ready pods against what the HPA wants, restarts, pod CPU, `pg_up`, connections, a table read through the `app_ro` role, and app logs from Loki filtered by `request_id`. The screenshot in section 6 is from the load test.

Alert rules ([monitoring/alerts.yaml](monitoring/alerts.yaml)):

```text
LanguageCoursesHighErrorRate  | 100 * sum(rate(http_requests_total{status=~"5.."}[5m])) / sum(rate(http_requests_total[5m])) > 2   for 2m
LanguageCoursesHighLatencyP95 | 1000 * histogram_quantile(0.95, ...http_request_duration_seconds_bucket...) > 800                  for 5m
LanguageCoursesDatabaseDown   | pg_up{namespace="dv-daulet-tokhtarov-8576-prod"} == 0 or absent(...)
LanguageCoursesPodRestarting  | increase(kube_pod_container_status_restarts_total[15m]) > 2
```

### Making an alert fire

I scaled PostgreSQL to 0 and kept sending traffic. Within three minutes Alertmanager showed `LanguageCoursesDatabaseDown`, then `LanguageCoursesHighErrorRate`, both for prod. When I scaled back to 1 they resolved.

```text
active LanguageCoursesDatabaseDown dv-daulet-tokhtarov-8576-prod 2026-12-11T02:55:18.301Z
active LanguageCoursesHighErrorRate dv-daulet-tokhtarov-8576-prod 2026-12-11T02:55:48.301Z
```

![Alertmanager with the two prod alerts firing](docs/evidence/screenshots/10c-alertmanager-alerts-firing.jpg)

There is a third alert in the screenshot, `LanguageCoursesPodRestarting` for staging, and I did not stage that one. The staging app really was crash looping after the password rotation at 02:45 (section 8), and this alert is what pointed at it.

## 11. Logging

Loki runs as a single binary with its data on a PVC, 7 days of retention and `retention_enabled: true`. Grafana Alloy reads the logs of every pod through the Kubernetes API (`loki.source.kubernetes`). The app writes JSON logs with a `request_id` and sends the same id back in the `x-request-id` header, so one request can be followed from the response to the log line. [ADR 0002](docs/adr/0002-logging-loki-alloy.md) explains the choice.

```text
request_id from the x-request-id response header: 96694ea2684e4089
{namespace="dv-daulet-tokhtarov-8576-prod", app="app"} | json | request_id="96694ea2684e4089"
dv-daulet-tokhtarov-8576-app-77cfc7b4c6-926vb {"ts": "2026-12-11T02:46:09.026+00:00", "level": "INFO", "logger": "campus", "msg": "request", "request_id": "96694ea2684e4089", "method": "GET", "path": "/api/items", "status": 200, "duration_ms": 9.4}
```

Here is the same kind of search in Grafana for another request. The dip in `pg_up` next to it is the alert drill from section 10, and the table is read as `app_ro`:

![Loki logs by request_id and the database panels](docs/evidence/screenshots/11a-loki-request-id-and-db-panels.jpg)

## 12. CI/CD

There are two workflows. [ci.yml](.github/workflows/ci.yml) runs the gates on every PR and push. [cd.yml](.github/workflows/cd.yml) builds the image on `main`, pushes it and deploys it to staging. A `v*` tag adds the version tag to the image CI already scanned and deploys it to production after approval. `workflow_dispatch` with an environment and a tag redeploys any older version, which is how I roll back. If the registry is empty after a rebuild, the manual path builds the image from the tag first (#35).

Production needs my approval:

![production environment with a required reviewer](docs/evidence/screenshots/12a-environment-production-reviewer.jpg)

![Release run waiting for approval](docs/evidence/screenshots/12b-release-waiting-for-approval.jpg)

![v1.0.0 approved and deployed](docs/evidence/screenshots/12c-release-v1.0.0-approved-deployed.jpg)

Runs worth opening:

| What happened | Run |
|---|---|
| PR blocked by a gate (#25, pip-audit) | [48694894151](https://github.com/singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform/actions/runs/48694894151) |
| CI on main, all gates green | [48703102941](https://github.com/singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform/actions/runs/48703102941) |
| main deployed to staging | [48700067484](https://github.com/singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform/actions/runs/48700067484) |
| v1.0.0 approved and deployed to prod | [48698835698](https://github.com/singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform/actions/runs/48698835698) |
| v1.0.1 approved and deployed to prod | [48703252052](https://github.com/singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform/actions/runs/48703252052) |
| rollback to v1.0.0 through `workflow_dispatch` | [48704813327](https://github.com/singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform/actions/runs/48704813327) |
| v1.0.2 approved and deployed to prod | [48706268761](https://github.com/singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform/actions/runs/48706268761) |
| v1.0.3 (HTTPS) approved and deployed; the first attempt failed on RBAC (section 16) | [48726564350](https://github.com/singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform/actions/runs/48726564350) |

CI reaches GCP through Workload Identity Federation (`google-github-actions/auth` with `workload_identity_provider`). The provider only accepts tokens where `assertion.repository == 'singirutempest-stack/dv-daulet-tokhtarov-8576-campus-platform'`. GitHub stores no cloud keys, just four variables: `GCP_PROJECT_ID`, `GCP_WIF_PROVIDER`, `GCP_CI_SA` and `APP_HOST`. The private cluster is reached through the GKE DNS endpoint, which checks Google IAM.

## 13. Infrastructure as code

Everything is in [infra/](infra/): `versions.tf` (GCS backend), `variables.tf`, `network.tf` (VPC, subnets, Cloud NAT, firewall), `gke.tf`, `ingress-ip.tf`, `registry-storage-secrets.tf`, `iam.tf` (APIs, service accounts, Workload Identity, WIF), `ops-vm.tf` and `outputs.tf`. State sits in the versioned bucket `gs://dv-daulet-tokhtarov-8576-final-tfstate`, and `*.tfstate` and `*.tfvars` are in `.gitignore`. After apply the plan is clean:

```text
$ terraform -chdir=infra plan -input=false -no-color
No changes. Your infrastructure matches the configuration.
```

### From zero

[ops/up.sh](ops/up.sh) takes a project ID, a billing account and the GitHub repo. It creates the project, links billing, makes the state bucket, sets a $30 budget with alerts, writes `terraform.tfvars`, runs `terraform apply`, deletes the default network, generates the secrets, installs ESO, kube-prometheus-stack, Loki and Alloy (`ops/install-platform.sh`) and sets the GitHub variables. After that, a merge to `main` or a new tag deploys the app. The very first `terraform apply` from an empty project found a Workload Identity ordering bug, fixed in #20.

### Teardown

[ops/teardown.sh](ops/teardown.sh) removes everything that costs money. It deletes the app and monitoring namespaces first, so GKE removes the load balancer and the disks it made, then the ESO namespace, then runs `terraform destroy` on the cluster, Cloud NAT, the ops VM and the static IP. Prod was on `v1.0.2` when I ran it:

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

That was the second try. The first one deleted all four namespaces at once, the External Secrets controller went away first, nobody was left to remove the finalizers on the ExternalSecrets, and the other namespaces hung in `Terminating`. I deleted the stale ESO webhook, cleared the finalizers by hand, and changed the script so ESO goes last.

The VPC, service accounts, Workload Identity pool, registry, buckets and secrets stay. They cost cents a month, and a deleted Workload Identity pool keeps its ID for 30 days, so destroying it would break the next `terraform apply` with the same names.

### Bringing it back

For the defence I ran `ops/up.sh` again on the same project, and it did not go smoothly. I had exported an access token by hand; it expired while the cluster was being created, Terraform got a `401` and could not save its state, and the cluster came back tainted. I pushed the saved `errored.tfstate`, released my own stale lock and ran `up.sh` again. That run replaced the cluster and finished with `UP-OK`. `up.sh` now refuses a hand-exported token and checks the Cloud Shell credentials before it starts. After that `main` went to staging and `v1.0.3` to prod.

## 14. Decisions (ADRs)

| # | Decision | Alternatives | Why |
|---|---|---|---|
| [0001](docs/adr/0001-gke-standard-zonal.md) | GKE Standard, zonal, 3 private Spot e2-medium nodes | k3s on VMs, Autopilot, regional GKE, on-demand nodes | my variant says managed Kubernetes if credits allow; the free tier covers one zonal cluster fee; a node drill is possible; Spot costs about a sixth of on-demand |
| [0002](docs/adr/0002-logging-loki-alloy.md) | Loki single binary and Alloy through the Kubernetes API, 7 days | Alloy DaemonSet, Loki on GCS | the variant's stack in the smallest setup that still collects every pod |
| [0003](docs/adr/0003-secrets-external-secrets.md) | Secret Manager to External Secrets with Workload Identity | sync job in CI, Secrets Store CSI driver | no keys, sync happens on its own, rotation is one script |
| [0004](docs/adr/0004-backups-pgdump-to-gcs.md) | nightly `pg_dump` CronJob to GCS, 14 day lifecycle | disk snapshots, WAL archiving | portable dumps, and the same script works from cron and by hand |
| [0005](docs/adr/0005-cicd-wif-and-environments.md) | WIF, staging on `main`, approved prod on tags | JSON key, self-hosted runner, Argo CD | no long-lived keys; prod runs exactly the image CI scanned |

## 15. Cost

If it ran for a whole month in us-central1: 3 × e2-medium Spot about $22, the load balancer about $18, Cloud NAT about $3, disks about $5, the ops VM's public IP about $4. The free tier covers the management fee of one zonal cluster and the e2-micro VM. That adds up to about $52 a month, or $1.70 a day. In practice the platform ran only while I built it and collected evidence, then I tore it down and brought it back for the defence. The budget alert is at $30.

## 16. What broke and what I changed

Most of the fixes came from running the real thing. Very few were in the first design:

| Problem | How it showed up | Fix |
|---|---|---|
| Workload Identity IAM bindings created before the cluster | first `terraform apply` failed with 400, the `svc.id.goog` pool did not exist yet | `depends_on` on the cluster (#20) |
| Not enough CPU | staging PostgreSQL Pending with "Insufficient cpu" on 2 nodes, later prod too | 3 nodes (#22), requests lowered to measured use (#27) |
| Default VPC open to the world on SSH and RDP | spotted while listing firewall rules | `up.sh` deletes it (#24) |
| `requests` with known CVEs | pip-audit blocked PR #25 | pinned 2.33.0 (#25) |
| No kubectl in the backup image | the 02:27 UTC run failed and left empty dumps | pinned, checksummed kubectl; upload only non-empty dumps (#29) |
| No curl in the backup image either | the manual run after v1.0.1 failed | alpine gcloud image, tested in a throwaway pod first (#34) |
| Rotation broke staging | staging CrashLoopBackOff, two staging deploys timed out | rotate every namespace that shares the secret (#33) |
| gitleaks flagged secret names | CI `secrets` failed on the evidence branch | allowlist for prefixed names only (#31) |
| A request lost during a rollout | 1 × `000` in 1483 calls | `preStop` 25 s, BackendConfig draining (#37); 1 in 173 still slow, see section 6 |
| No HTTPS | HTTP only | static IP and a managed certificate for `<ip>.sslip.io` (#37) |
| Rebuild with a hand-exported token | `401` in the middle of `terraform apply`, state not saved, tainted cluster | `up.sh` checks credentials and refuses the token (#37) |
| CI could not create the new GKE objects | `v1.0.3` prod deploy: Forbidden on `managedcertificates` and `backendconfigs` | CI role extended (#38) |
| Empty registry after a rebuild | a manual deploy of an old tag would find no image | manual deploys rebuild a missing image from the tag (#35) |
| Teardown hung | namespaces stuck in Terminating after ESO went first | ESO namespace is deleted last (`ops/teardown.sh`) |
| Evidence loop stopped early | the rollout test logged 14 calls and quit at the first timeout | loop ignores curl's exit code and logs latency |

If I had another week, I would put the app on a real domain with an HTTP to HTTPS redirect, warm up new pods before they take traffic, shrink the image (487 MB is too much for this app), add WAL archiving for point in time recovery, and give staging and prod separate Secret Manager entries so a staging rotation can never touch prod.

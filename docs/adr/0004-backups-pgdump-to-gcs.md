# 0004. Backups: nightly pg_dump to Cloud Storage with a lifecycle rule

Status: accepted

## Context

Variant: backups at `27 2 * * *` UTC, kept for 14 days. The restore must be tested.

## Decision

- A CronJob in prod (`schedule: "27 2 * * *"`, `timeZone: Etc/UTC`, `concurrencyPolicy: Forbid`) runs `ops/backup.sh`, the same script I run by hand. It streams `pg_dump -Fc` from the PostgreSQL pod (`kubectl exec`) straight into `gcloud storage cp - gs://dv-daulet-tokhtarov-8576-backups/postgres/campus-<UTC time>.dump`, then checks the object is not empty.
- The job's Kubernetes service account may only create and read objects in that bucket (Workload Identity). Its Role allows `pods/exec` only on the pod `dv-daulet-tokhtarov-8576-postgres-0`.
- The bucket has a lifecycle rule `age = 14 -> Delete`, public access prevention and uniform access.
- `ops/restore.sh` takes the newest dump (names sort by time) and runs `pg_restore --clean --if-exists --single-transaction`, which keeps owners and grants.

## Alternatives

- PD volume snapshots: fast and whole-disk, but restoring means a new PVC and a pod restart, and the dump is easier to inspect and to restore into another database.
- An image with both `pg_dump` and `gcloud`: no `pods/exec` needed, but one more image to build, scan and update. Trivy flags `pods/exec` (KSV053); the exception is in `.trivyignore`.
- WAL archiving (pgBackRest, wal-g): point in time recovery, too much for this project.

## Consequences

Up to 24 hours of data can be lost (RPO 1 day). The `google-cloud-cli` image is large, but it is pulled once per node.

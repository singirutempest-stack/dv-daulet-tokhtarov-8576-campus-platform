# 0003. Secrets: GCP Secret Manager to pods through External Secrets Operator

Status: accepted

## Context

DB passwords, `SECRET_KEY` and the Grafana admin password must live in a cloud secret manager, reach pods without being in git, images, Terraform state or CI logs, and be rotatable.

## Decision

- Terraform creates only the 6 secret containers in Secret Manager. Values are added by `ops/init-secrets.sh` with `gcloud secrets versions add` (random, 40+ characters), so Terraform state holds no secret values.
- External Secrets Operator runs in `dv-daulet-tokhtarov-8576-eso`. Its Kubernetes service account is granted `secretmanager.secretAccessor` on exactly these 6 secrets as a Workload Identity principal (`principal://.../ns/dv-daulet-tokhtarov-8576-eso/sa/external-secrets`). No Google service account and no key file.
- `ExternalSecret` objects refresh every minute and create Kubernetes Secrets. Pods mount them as files, the app reads `SECRET_KEY_FILE` and `DB_PASSWORD_FILE`.
- Rotation (`ops/rotate-db-password.sh`): new password in PostgreSQL, new version in Secret Manager, force sync, check the Kubernetes Secret changed, rolling restart, disable old versions (6 active versions are free).

## Alternatives

- A CI job that runs `kubectl create secret`: simpler, but then CI needs Secret Manager access and secrets pass through the runner.
- Secrets Store CSI driver with the GCP provider: mounts secrets directly, but has no Kubernetes Secret to use with `envFrom` and sync is less obvious to show.

## Consequences

ESO is one more component to install and keep updated. The app reads secret files only at startup, so rotation needs a restart (done by the script with zero downtime thanks to `maxUnavailable: 0`).

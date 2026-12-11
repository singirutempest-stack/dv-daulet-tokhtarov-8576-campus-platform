# Changelog

All notable changes to this project. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), versions follow [SemVer](https://semver.org/).

## [1.0.4]

### Changed
- Container image shrunk from 487 MB to 337 MB: pip and bytecode removed from the venv, apt leftovers cleaned, and the backends this variant does not use (MySQL, ClickHouse, S3) moved to `requirements-optional.txt` (`--build-arg WITH_OPTIONAL=1` brings them back) (#43).
- `iac` CI job also runs `terraform fmt -check` and `terraform validate` (#41).

## [1.0.3]

### Added
- HTTPS for prod: static global IP, Google-managed certificate for `<ip>.sslip.io`, `APP_HOST` set by `ops/up.sh` (#37).
- `BackendConfig` with 30 s connection draining and a `/readyz` health check (#37).
- Manual deploys rebuild a missing image from the tag (#35); `ops/teardown.sh` (#36).

### Changed
- `preStop` 25 s and grace period 45 s, so the load balancer drops a pod before it stops (#37).
- The ops VM gets its `app-url` from Terraform (#37).

## [1.0.2]

### Fixed
- Backup job: the `google-cloud-cli:stable` image has no curl, so the kubectl download from 1.0.1 failed. The job runs on `google-cloud-cli:595.0.0-alpine` (#34).
- `ops/rotate-db-password.sh` sets the new `app_rw` password in every namespace that syncs the shared secret; rotating prod alone had left staging in CrashLoopBackOff (#33).
- `ops/healthcheck.sh` printed `000000` for an unreachable URL (#32).
- gitleaks allowlist covers values that are prefixed resource names, such as the `terraform output secret_ids` list (#31).

## [1.0.1]

### Fixed
- Nightly backup job failed with `kubectl: command not found` and left an empty object in the bucket. The job now downloads a checksummed kubectl and uploads only a complete dump (#29).

### Changed
- Grafana gives anonymous users the Viewer role, so the dashboards open over `kubectl port-forward` without a shared admin password (#30).

## [1.0.0]

### Added
- README with the variant table, architecture diagram, deploy from zero, rollback and troubleshooting.
- ADRs 0001-0005 (GKE, logging, secrets, backups, CI/CD) and the project report.

### Fixed
- `terraform apply` from zero: Workload Identity IAM bindings now wait for the GKE cluster (the `svc.id.goog` pool exists only after it) (#20).
- Staging PostgreSQL stayed Pending with "Insufficient cpu": the node pool runs 3 e2-medium Spot nodes (#22).
- `ops/up.sh` deletes the auto-created `default` VPC, whose rules opened SSH and RDP to 0.0.0.0/0 (#24).
- CPU requests lowered to measured usage so both environments and monitoring fit the nodes (#27).
- `requests` pinned to 2.33.0 after pip-audit blocked 2.31.0 (#25).

## [0.2.0]

### Added
- Monitoring: kube-prometheus-stack scrapes the app `/metrics`, node-exporter and postgres-exporter; Grafana dashboard in `monitoring/dashboards/`.
- Alert rules: 5xx error rate above 2 %, p95 latency above 800 ms, PostgreSQL down, pod restarts.
- Logging: Loki (single binary, 7 day retention) and Grafana Alloy ship logs from every pod; Grafana panel filters app logs by `request_id`.
- Grafana reads the database through the read-only `app_ro` role.

## [0.1.0]

### Added
- Language courses theme: `APP_NAME=language-courses`, courses have a `language` field.
- Password policy from the variant: at least 15 characters, symbol not required (`PASSWORD_REQUIRE_SYMBOL=false`).
- CI gates on every PR: ruff + pytest, gitleaks, pip-audit, Trivy image scan, Trivy config scan, password policy check.
- Ops scripts: `backup.sh`, `restore.sh`, `healthcheck.sh`, `init-secrets.sh`, `rotate-db-password.sh`, `install-platform.sh`.
- Terraform for GCP: VPC `10.197.0.0/16` with public and private subnets, GKE with 2 private nodes, Artifact Registry, backup bucket with a 14 day lifecycle rule, Secret Manager placeholders, Workload Identity Federation for GitHub Actions, ops VM with a startup script.
- Kubernetes manifests (Kustomize): app Deployment, PostgreSQL 18 StatefulSet with `passwordcheck`, roles `admin` / `app_rw` / `app_ro`, External Secrets, Ingress, HPA at 70% CPU, nightly backup CronJob at `27 2 * * *` UTC.
- CD: build and push `<sha>` images on main and deploy to staging; `v*` tags deploy to production after approval; manual run redeploys any tag (rollback).

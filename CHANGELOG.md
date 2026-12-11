# Changelog

All notable changes to this project. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), versions follow [SemVer](https://semver.org/).

## [1.0.0]

### Added
- README with the variant table, architecture diagram, deploy from zero, rollback and troubleshooting.
- ADRs 0001-0005 (GKE, logging, secrets, backups, CI/CD) and the project report.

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

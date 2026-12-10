# 0005. CI/CD: Workload Identity Federation, staging on main, approved prod on tags

Status: accepted

## Context

Requirements: CD on merge to main, releases on `v*` tags behind an approval, one-command rollback, no long-lived cloud keys in GitHub.

## Decision

- GitHub Actions authenticates with Workload Identity Federation. The pool provider only accepts tokens whose `repository` claim is this repo. The deployer service account can push to the Artifact Registry repo and view the cluster; what it may change inside the cluster is set by Kubernetes RBAC: namespace `admin` plus ExternalSecrets and ServiceMonitors, only in the prod and staging namespaces.
- main: build `language-courses:<sha>`, push, deploy `k8s/overlays/staging`.
- tag `vX.Y.Z`: add the semver tag to the existing `<sha>` image (no rebuild, so prod runs exactly what CI scanned), then the `deploy` job waits for approval in the `production` environment and applies `k8s/overlays/prod`.
- Rollback: `gh workflow run cd.yml -f environment=production -f tag=<older tag>`, or `kubectl rollout undo` for the fast path.
- Third-party actions are pinned by commit SHA, Trivy and gitleaks binaries by version and sha256.

## Alternatives

- A JSON key in GitHub secrets: simplest, but a long-lived key that can leak; not allowed by the assignment.
- A self-hosted runner on a VM with the VM's service account: no keys either, but a public repo with a self-hosted runner lets fork PRs run code on my VM.
- Argo CD (GitOps pull): nicer drift detection, but one more system for a single app.

## Consequences

Staging and prod share one cluster, so a bad staging deploy that eats CPU can affect prod; resource requests and limits keep this in check. Each environment has its own PostgreSQL.

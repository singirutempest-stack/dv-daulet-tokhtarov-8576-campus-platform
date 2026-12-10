#!/usr/bin/env bash
# GitHub side of the platform: protected main with the CI gates as required checks,
# a "staging" environment and a "production" environment that needs my approval.
set -euo pipefail

usage() { echo "usage: $0 <owner/repo>" >&2; exit 2; }
[ $# -eq 1 ] || usage
REPO="$1"

gh api -X PATCH "repos/$REPO" -F delete_branch_on_merge=true -F allow_squash_merge=false -F allow_rebase_merge=false >/dev/null
gh api -X PUT "repos/$REPO/branches/main/protection" --input - >/dev/null <<'JSON'
{
  "required_status_checks": {"strict": false, "contexts": ["test", "password-policy", "dependencies", "secrets", "iac", "image"]},
  "enforce_admins": true,
  "required_pull_request_reviews": {"required_approving_review_count": 0},
  "restrictions": null,
  "allow_force_pushes": false,
  "allow_deletions": false
}
JSON
gh api -X PUT "repos/$REPO/environments/staging" >/dev/null
me=$(gh api user -q .id)
gh api -X PUT "repos/$REPO/environments/production" --input - >/dev/null <<JSON
{"reviewers": [{"type": "User", "id": $me}], "prevent_self_review": false}
JSON
echo "main protected; environments: staging, production (approval by user id $me)"

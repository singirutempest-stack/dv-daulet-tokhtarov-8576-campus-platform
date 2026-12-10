#!/usr/bin/env bash
# Checks liveness (/healthz) and readiness (/readyz) of the app. Exit 1 if either fails.
# Used by hand, by the ops VM systemd timer and in the README troubleshooting section.
set -euo pipefail

usage() { echo "usage: $0 <base-url>   e.g. $0 http://34.0.0.1" >&2; exit 2; }
[ $# -eq 1 ] || usage
BASE="${1%/}"

for path in /healthz /readyz; do
  code=$(curl -s -o /tmp/healthcheck.body -w '%{http_code}' --max-time 5 "$BASE$path" || echo 000)
  echo "$(date -u +%FT%TZ) $path $code $(head -c 200 /tmp/healthcheck.body 2>/dev/null)"
  [ "$code" = 200 ] || { echo "UNHEALTHY: $BASE$path returned $code" >&2; exit 1; }
done
echo "healthy: $BASE"

#!/usr/bin/env bash
# Calls /api/admin/check-password with weak and strong passwords for our variant
# (min length 15, symbol not required). Fails if a weak one passes or a strong one fails.
set -euo pipefail

usage() { echo "usage: $0 <base-url>   e.g. $0 http://127.0.0.1:8000" >&2; exit 2; }
[ $# -eq 1 ] || usage
URL="$1/api/admin/check-password"

WEAK=("Spanish2026A" "languagecourses2026" "LANGUAGECOURSES2026" "LanguageCoursesAbc" "password123")
STRONG=("LanguageCourses2026" "KazakhGrammar4Beginners" "German-B2-Evening-Group-7")

check() { curl -fsS -X POST "$URL" -H 'content-type: application/json' -d "{\"password\": \"$1\"}" | jq -r .ok; }

fail=0
for p in "${WEAK[@]}"; do
  if [ "$(check "$p")" != "false" ]; then echo "FAIL weak password accepted: $p"; fail=1; else echo "ok   rejected: $p"; fi
done
for p in "${STRONG[@]}"; do
  if [ "$(check "$p")" != "true" ]; then echo "FAIL strong password rejected: $p"; fail=1; else echo "ok   accepted: $p"; fi
done
exit "$fail"

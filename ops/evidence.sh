#!/usr/bin/env bash
# Collects command output for the report into docs/evidence/<section>.txt.
# Run from the repo root in Cloud Shell after the platform is up and prod is deployed.
#   ops/evidence.sh <project-id> [section ...]     sections: see the case below; default all
set -euo pipefail

usage() { echo "usage: $0 <project-id> [section ...]" >&2; exit 2; }
[ $# -ge 1 ] || usage
PROJECT="$1"; shift
export CLOUDSDK_CORE_PROJECT="$PROJECT"
PFX=dv-daulet-tokhtarov-8576
NS=$PFX-prod
PG=$PFX-postgres-0
APP=deployment/$PFX-app
OUT=docs/evidence
mkdir -p "$OUT"
IP=$(kubectl -n "$NS" get ingress "$PFX-app" -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
URL="http://$IP"

# prints the command, then its output; failures are part of the evidence, not script errors
run() { printf '\n$ %s\n' "$*"; bash -c "$*" 2>&1 || echo "(exit code $?)"; }
psql_as() { kubectl -n "$NS" exec "$PG" -c postgres -- psql -X -U "$1" -d campus -c "$2"; }
export -f psql_as; export NS PG

section() {
  local name="$1"; shift
  echo "== $name"
  { echo "# $name  ($(date -u +%FT%TZ))"; "$@"; } > "$OUT/$name.txt"
}

cluster() {
  run kubectl get nodes -o wide
  run kubectl get deploy,sts,svc,ingress,hpa,pdb,pvc,cronjob,networkpolicy,externalsecret -n "$NS"
  run kubectl get pods -A -o wide --field-selector=metadata.namespace!=kube-system
  run "kubectl -n $NS get deploy $PFX-app -o jsonpath='{.spec.template.spec.containers[0].resources}{\"\n\"}{.spec.template.spec.containers[0].livenessProbe.httpGet}{\"\n\"}{.spec.template.spec.containers[0].readinessProbe.httpGet}{\"\n\"}'"
  run curl -s "$URL/info"
}

network() {
  run "gcloud compute networks subnets list --filter='network~$PFX-vpc' --format='table(name,region,ipCidrRange,secondaryIpRanges[].ipCidrRange)'"
  run "gcloud compute firewall-rules list --filter='network~$PFX-vpc' --format='table(name,direction,priority,sourceRanges.list(),allowed[].map().firewall_rule().list(),denied[].map().firewall_rule().list(),targetTags.list())'"
  run "gcloud compute instances list --format='table(name,zone.basename(),networkInterfaces[0].networkIP,networkInterfaces[0].accessConfigs[0].natIP)'"
  run kubectl -n "$NS" get svc "$PFX-postgres"
  # Cloud Shell has no nc; bash /dev/tcp does the same TCP connect
  run "timeout 6 bash -c '</dev/tcp/$IP/5432' && echo open || echo 'closed or filtered'"
  local node_ip; node_ip=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
  run "timeout 6 bash -c '</dev/tcp/$node_ip/5432' && echo open || echo 'closed or filtered'"
  run kubectl -n "$PFX-staging" run np-probe --rm -i --restart=Never --image=busybox:1.37 -- nc -vz -w 3 "$PFX-postgres.$NS" 5432
}

identity() {
  local node; node=$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')
  run "gcloud compute instances describe $node --zone us-central1-a --format='value(serviceAccounts[].email)'"
  run gcloud iam service-accounts keys list --iam-account "$PFX-nodes@$PROJECT.iam.gserviceaccount.com" --managed-by=user
  run gcloud iam service-accounts keys list --iam-account "$PFX-ci@$PROJECT.iam.gserviceaccount.com" --managed-by=user
  run "kubectl -n $NS exec $APP -- python -c \"import urllib.request as u; print(u.urlopen(u.Request('http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/email', headers={'Metadata-Flavor':'Google'})).read().decode())\""
}

image() {
  run kubectl -n "$NS" exec "$APP" -- id
  run "gcloud artifacts docker images list us-central1-docker.pkg.dev/$PROJECT/$PFX/language-courses --include-tags --format='table(version.basename(),tags,createTime.date(),sizeBytes)'"
}

database() {
  run psql_as postgres "'SELECT version()'"
  run psql_as postgres "'SHOW shared_preload_libraries'"
  run psql_as postgres "'SHOW passwordcheck.min_password_length'"
  run psql_as postgres "'\\du'"
  run psql_as postgres "'\\dp items'"
  run psql_as app_ro "\"INSERT INTO items(title,description,language,created_at) VALUES ('x','','',now())\""
  run psql_as app_rw "'DROP TABLE items'"
  run psql_as app_rw "'CREATE TABLE hack(x int)'"
  run psql_as app_rw "'SELECT count(*) FROM items'"
  run psql_as postgres "\"ALTER ROLE app_ro PASSWORD 'Spanish2026ab'\""
  run psql_as postgres "\"ALTER ROLE app_ro PASSWORD 'onlylettershereplease'\""
  for p in Spanish2026A languagecourses2026 LanguageCourses2026; do
    run curl -s -X POST "$URL/api/admin/check-password" -H "'content-type: application/json'" -d "'{\"password\": \"$p\"}'"
  done
}

backup() {
  run kubectl -n "$NS" get cronjob "$PFX-backup" -o "jsonpath='{.spec.schedule} {.spec.timeZone}{\"\n\"}'"
  kubectl -n "$NS" delete job backup-evidence --ignore-not-found >/dev/null
  run kubectl -n "$NS" create job --from=cronjob/"$PFX-backup" backup-evidence
  run kubectl -n "$NS" wait --for=condition=complete job/backup-evidence --timeout=600s
  run kubectl -n "$NS" logs job/backup-evidence
  run gcloud storage ls -l "gs://$PFX-backups/postgres/"
  run gcloud storage buckets describe "gs://$PFX-backups" --format="'json(lifecycle_config)'"
}

restore() {
  for t in "Spanish A1|es" "German B2|de" "Kazakh A2|kk"; do
    curl -s -o /dev/null -X POST "$URL/api/items" -H 'content-type: application/json' -d "{\"title\":\"${t%|*}\",\"language\":\"${t#*|}\"}"
  done
  run "curl -s $URL/api/items | python3 -c 'import json,sys; print(len(json.load(sys.stdin)), \"courses\")'"
  run ops/backup.sh "$NS" "$PFX-backups"
  run psql_as app_rw "'DELETE FROM items'"
  run "curl -s $URL/api/items | python3 -c 'import json,sys; print(len(json.load(sys.stdin)), \"courses\")'"
  run ops/restore.sh "$NS" "$PFX-backups"
  run "curl -s $URL/api/items | python3 -c 'import json,sys; print(len(json.load(sys.stdin)), \"courses\")'"
}

secrets() {
  run gcloud secrets list --format="'table(name,createTime.date())'"
  run kubectl get externalsecret -A
  run kubectl get clustersecretstore
  run gcloud secrets versions list "$PFX-db-app-rw-password" --format="'table(name,state,createTime)'"
  run ops/rotate-db-password.sh "$PROJECT"
  run gcloud secrets versions list "$PFX-db-app-rw-password" --format="'table(name,state,createTime)'"
  run curl -s "$URL/readyz"
  run "curl -s -X POST $URL/api/items -H 'content-type: application/json' -d '{\"title\":\"After rotation\",\"language\":\"en\"}'"
}

hpa() {
  run kubectl -n "$NS" get hpa
  kubectl -n "$NS" delete pod hey --ignore-not-found >/dev/null
  kubectl -n "$NS" run hey --restart=Never --image=williamyeh/hey -- -z 150s -c 60 "http://$PFX-app/api/items" >/dev/null
  for _ in 1 2 3 4 5 6; do sleep 25; run kubectl -n "$NS" get hpa; done
  run kubectl -n "$NS" get pods -l app.kubernetes.io/name=app -o wide
  kubectl -n "$NS" wait --for=jsonpath='{.status.phase}'=Succeeded pod/hey --timeout=120s >/dev/null || true
  run "kubectl -n $NS logs hey | sed -n '/Summary/,/Status code/p;/Status code distribution/,\$p'"
  kubectl -n "$NS" delete pod hey --ignore-not-found >/dev/null
}

drain() {
  local pgnode node
  pgnode=$(kubectl -n "$NS" get pod "$PG" -o jsonpath='{.spec.nodeName}')
  node=$(kubectl get nodes -o name | grep -v "$pgnode" | head -1 | cut -d/ -f2)
  run kubectl -n "$NS" get pods -o wide
  ( for _ in $(seq 60); do curl -s -o /dev/null -w '%{http_code}\n' --max-time 3 "$URL/readyz"; sleep 1; done ) > /tmp/drain-codes.txt &
  run kubectl cordon "$node"
  run kubectl drain "$node" --ignore-daemonsets --delete-emptydir-data --timeout=180s
  wait
  run kubectl -n "$NS" get pods -o wide
  run "sort /tmp/drain-codes.txt | uniq -c"
  run kubectl uncordon "$node"
}

rollout() {
  run kubectl -n "$NS" rollout history "$APP"
  # traffic through the load balancer for the whole restart and undo, plus the 25 s preStop of the last old pods
  rm -f /tmp/rollout-stop
  # curl exits non-zero on a timeout; without "|| true" set -e ended the loop at the first one
  ( while [ ! -f /tmp/rollout-stop ]; do
      curl -s -o /dev/null -w "%{http_code} %{time_total} $(date -u +%T)\n" --max-time 3 "$URL/api/items" || true
      sleep 0.3
    done ) > /tmp/rollout-codes.txt &
  local loop=$!
  run kubectl -n "$NS" rollout restart "$APP"
  run kubectl -n "$NS" rollout status "$APP" --timeout=300s
  run kubectl -n "$NS" rollout undo "$APP"
  run kubectl -n "$NS" rollout status "$APP" --timeout=300s
  sleep 40
  touch /tmp/rollout-stop; wait "$loop"
  run "awk '{print \$1}' /tmp/rollout-codes.txt | sort | uniq -c"
  run "sort -k2 -n /tmp/rollout-codes.txt | tail -3"
  run kubectl -n "$NS" rollout history "$APP"
  run curl -s "$URL/info"
}

monitoring() {
  local mon=$PFX-mon
  kubectl -n "$mon" port-forward "svc/$PFX-prometheus" 19090:9090 >/dev/null 2>&1 &
  local pf=$!; sleep 4
  run "curl -s localhost:19090/api/v1/targets | python3 -c 'import json,sys; [print(t[\"health\"], t[\"labels\"].get(\"job\"), t[\"scrapeUrl\"]) for t in json.load(sys.stdin)[\"data\"][\"activeTargets\"]]' | sort | uniq"
  run "curl -s localhost:19090/api/v1/rules | python3 -c 'import json,sys; [print(r[\"name\"], \"|\", r[\"query\"][:160]) for g in json.load(sys.stdin)[\"data\"][\"groups\"] if g[\"name\"]==\"language-courses\" for r in g[\"rules\"]]'"
  kill "$pf"
}

alert() {
  local mon=$PFX-mon
  run kubectl -n "$NS" scale statefulset "$PFX-postgres" --replicas=0
  for _ in $(seq 120); do curl -s -o /dev/null "$URL/api/items" || true; sleep 1; done
  sleep 60
  kubectl -n "$mon" port-forward "svc/$PFX-alertmanager" 19093:9093 >/dev/null 2>&1 &
  local pf=$!; sleep 4
  run "curl -s localhost:19093/api/v2/alerts | python3 -c 'import json,sys; [print(a[\"status\"][\"state\"], a[\"labels\"][\"alertname\"], a[\"labels\"].get(\"namespace\",\"\"), a[\"startsAt\"]) for a in json.load(sys.stdin) if a[\"labels\"][\"alertname\"].startswith(\"LanguageCourses\")]'"
  kill "$pf"
  run kubectl -n "$NS" scale statefulset "$PFX-postgres" --replicas=1
  run kubectl -n "$NS" rollout status statefulset "$PFX-postgres" --timeout=300s
}

logs() {
  local rid mon=$PFX-mon
  rid=$(curl -s -D - -o /dev/null "$URL/api/items" | tr -d '\r' | awk -F': ' 'tolower($1)=="x-request-id"{print $2}')
  echo "request_id from the x-request-id response header: $rid"
  sleep 20
  kubectl -n "$mon" port-forward "svc/$PFX-loki" 13100:3100 >/dev/null 2>&1 &
  local pf=$!; sleep 4
  run "curl -s -G localhost:13100/loki/api/v1/query_range --data-urlencode 'query={namespace=\"$NS\", app=\"app\"} | json | request_id=\"$rid\"' --data-urlencode 'limit=20' | python3 -c 'import json,sys; [print(s[\"stream\"].get(\"pod\"), v[1]) for s in json.load(sys.stdin)[\"data\"][\"result\"] for v in s[\"values\"]]'"
  run "curl -s localhost:13100/config | grep -E 'retention_period|retention_enabled'"
  kill "$pf"
}

https() {
  local host; host=$(kubectl -n "$NS" get managedcertificate "$PFX-app" -o jsonpath='{.spec.domains[0]}')
  run kubectl -n "$NS" get managedcertificate "$PFX-app"
  run "curl -sS -o /dev/null -w 'https %{http_code} verify=%{ssl_verify_result}\n' https://$host/healthz"
  run "echo | openssl s_client -connect $host:443 -servername $host 2>/dev/null | openssl x509 -noout -subject -issuer -dates"
  run "curl -s https://$host/info"
}

linux() {
  run ops/backup.sh
  run ops/restore.sh
  run ops/healthcheck.sh
  run ops/healthcheck.sh http://127.0.0.1:9
  run ops/healthcheck.sh "$URL"
  run "gcloud compute ssh $PFX-ops --zone us-central1-a --tunnel-through-iap --quiet --command 'systemctl list-timers healthcheck.timer --no-pager; sudo journalctl -u healthcheck -n 6 --no-pager -o short-iso'"
}

terraform_plan() {
  run "terraform -chdir=infra plan -input=false -no-color | tail -5"
  run terraform -chdir=infra output
}

ALL="cluster network identity image database backup restore secrets monitoring logs hpa drain rollout https alert linux terraform_plan"
# shellcheck disable=SC2086 # split the default list into words on purpose
[ $# -gt 0 ] || set -- $ALL
for s in "$@"; do
  case " $ALL " in *" $s "*) section "$s" "$s" ;; *) echo "unknown section $s" >&2; exit 2 ;; esac
done
echo "evidence written to $OUT/"

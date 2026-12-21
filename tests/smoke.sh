#!/usr/bin/env bash
# Smoke tests for the platform stack: real reads/writes against each service, not just "port is open".
#
# By default it tests whatever is currently running and skips the rest.
#
# Usage: tests/smoke.sh [--wait [SECONDS]] [--require "svc svc ..."] [--host HOST] [test_name ...]
#   --wait      wait (default 300 s) for the required services to be healthy before testing
#   --require   services that MUST be running; their tests fail instead of being skipped (used by CI)
#   --host      where published ports are reached (default 127.0.0.1; PLATFORM_HOST also works)
#   test_name   run only these tests, e.g. t_postgres t_redis
#
# Each test is a function named t_* with a "# covers: <services>" comment right above it.
# tests/coverage.sh reads those annotations to report which compose services are tested.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

HOST="${PLATFORM_HOST:-127.0.0.1}"
WAIT=0
REQUIRED=""
ONLY=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --wait) WAIT=300; if [[ "${2:-}" =~ ^[0-9]+$ ]]; then WAIT="$2"; shift; fi ;;
    --require) REQUIRED="${2//,/ }"; shift ;;
    --host) HOST="$2"; shift ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    *) ONLY+=("$1") ;;
  esac
  shift
done

if [[ ! -f .env ]]; then
  echo ".env not found; run scripts/init-env.sh first" >&2
  exit 2
fi
# Load .env the way Docker Compose does: variables already set in the environment win.
while IFS='=' read -r key value; do
  [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
  [[ -n "${!key+x}" ]] || export "$key=$value"
done < .env

# ── helpers ──────────────────────────────────────────────────────────────────────

curl_s() { curl -fsS -m 15 "$@"; }

# jget a.b.0.c  : print a value from JSON on stdin
jget() {
  python3 -c '
import sys, json
d = json.load(sys.stdin)
for k in sys.argv[1].split("."):
    d = d[int(k)] if k.isdigit() else d[k]
print(d)' "$1"
}

assert_eq() { # actual expected description
  [[ "$1" == "$2" ]] || { echo "$3: expected '$2' but got '$1'" >&2; return 1; }
}

retry() { # attempts command...   (2 s between attempts)
  local n=$1 i
  shift
  for ((i = 0; i < n; i++)); do
    if "$@"; then return 0; fi
    sleep 2
  done
  return 1
}

port_open() { timeout 3 bash -c "exec 3<>/dev/tcp/$1/$2" 2>/dev/null; }

psql_q() { docker exec postgres psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 -tA "$@"; }

image_of() { docker inspect -f '{{.Config.Image}}' "$1"; }

# Run a shell snippet in an rclone container on the platform network, talking S3 to RustFS.
s3_run() {
  docker run --rm --network platform --entrypoint /bin/sh \
    -e RCLONE_CONFIG_S3_TYPE=s3 -e RCLONE_CONFIG_S3_PROVIDER=Other \
    -e RCLONE_CONFIG_S3_ENDPOINT=http://rustfs:9000 \
    -e RCLONE_CONFIG_S3_ACCESS_KEY_ID="$STORAGE_ACCESS_KEY" \
    -e RCLONE_CONFIG_S3_SECRET_ACCESS_KEY="$STORAGE_SECRET_KEY" \
    -e BUCKETS="${STORAGE_BUCKETS:-}" \
    "$(image_of rustfs-init)" -ec "$1" 2>/dev/null
}

# ── tests ────────────────────────────────────────────────────────────────────────

# covers: postgres
t_postgres() {
  port_open "$HOST" 5432
  assert_eq "$(psql_q -c 'SHOW wal_level')" logical "wal_level (needed by Debezium)"
  assert_eq "$(psql_q -c "SELECT count(*) FROM pg_extension WHERE extname IN ('vector','pg_trgm','pgcrypto')")" 3 "extensions"
  assert_eq "$(psql_q -c "SELECT id FROM (VALUES (1,'[1,0,0]'::vector),(2,'[0,1,0]'::vector)) t(id,v) ORDER BY v <=> '[1,0.1,0]' LIMIT 1")" 1 "pgvector nearest neighbour"
}

# covers: pgadmin
t_pgadmin() {
  assert_eq "$(curl_s "http://$HOST:5050/misc/ping")" PING "pgAdmin ping"
  assert_eq "$(curl -s -o /dev/null -w '%{http_code}' -m 15 -L "http://$HOST:5050/login")" 200 "login page"
}

# covers: redis
t_redis() {
  port_open "$HOST" 6379
  local noauth
  noauth=$(docker exec redis sh -c 'unset REDISCLI_AUTH; redis-cli ping' 2>&1 || true)
  [[ "$noauth" == NOAUTH* ]] || { echo "unauthenticated PING was not rejected: $noauth" >&2; return 1; }
  docker exec redis redis-cli set _smoke ok >/dev/null
  assert_eq "$(docker exec redis redis-cli get _smoke)" ok "authenticated read-back"
  docker exec redis redis-cli del _smoke >/dev/null
}

# covers: mailpit
t_mailpit() {
  HOST="$HOST" python3 - <<'PY'
import json, os, secrets, smtplib, time, urllib.request
from email.message import EmailMessage

host = os.environ["HOST"]
subject = "smoke-" + secrets.token_hex(4)
msg = EmailMessage()
msg["Subject"], msg["From"], msg["To"] = subject, "smoke@platform.test", "dev@platform.test"
msg.set_content("hello")
with smtplib.SMTP(host, 1025, timeout=10) as s:
    s.send_message(msg)

found = None
for _ in range(10):
    data = json.load(urllib.request.urlopen(f"http://{host}:8025/api/v1/messages", timeout=10))
    found = next((m for m in data.get("messages", []) if m.get("Subject") == subject), None)
    if found:
        break
    time.sleep(1)
assert found, "sent email never showed up in the Mailpit API"
req = urllib.request.Request(f"http://{host}:8025/api/v1/messages", method="DELETE",
                             data=json.dumps({"IDs": [found["ID"]]}).encode(),
                             headers={"Content-Type": "application/json"})
urllib.request.urlopen(req, timeout=10)
PY
}

# covers: rustfs rustfs-init
t_storage() {
  assert_eq "$(curl -s -o /dev/null -w '%{http_code}' -m 15 "http://$HOST:9000/health")" 200 "S3 health"
  assert_eq "$(curl -s -o /dev/null -w '%{http_code}' -m 15 "http://$HOST:9001/rustfs/console/health")" 200 "console health"
  # shellcheck disable=SC2016  # the snippet is expanded by the shell inside the container, on purpose
  s3_run '
    # buckets requested through STORAGE_BUCKETS must exist (created by rustfs-init)
    for b in $(echo "$BUCKETS" | tr "," " "); do
      rclone lsd s3: | grep -qw "$b" || { echo "bucket missing: $b" >&2; exit 1; }
    done
    b="smoke-$$"
    rclone mkdir "s3:$b"
    printf "payload-ok" | rclone rcat "s3:$b/hello.txt"
    [ "$(rclone cat "s3:$b/hello.txt")" = "payload-ok" ]
    rclone purge "s3:$b"'
}

# covers: litellm
t_litellm() {
  local url="http://$TAILNET_IP:4000"
  assert_eq "$(curl -s -o /dev/null -w '%{http_code}' -m 15 "$url/v1/models")" 401 "request without key"
  curl_s "$url/health/liveliness" >/dev/null
  local models
  models=$(curl_s -H "Authorization: Bearer $LITELLM_MASTER_KEY" "$url/v1/models" | python3 -c 'import sys,json; print(len(json.load(sys.stdin)["data"]))')
  (( models >= 1 )) || { echo "no models configured" >&2; return 1; }
  # Opt-in: needs the host Ollama running with the model pulled.  SMOKE_LLM=1 tests/smoke.sh t_litellm
  if [[ "${SMOKE_LLM:-0}" == 1 ]]; then
    curl_s -m 180 -H "Authorization: Bearer $LITELLM_MASTER_KEY" -H 'Content-Type: application/json' "$url/v1/chat/completions" \
      -d "{\"model\":\"${SMOKE_LLM_MODEL:-qwen-fast}\",\"messages\":[{\"role\":\"user\",\"content\":\"Say PONG\"}],\"max_tokens\":20}" \
      | jget choices.0.message.content >/dev/null
  fi
}

# covers: prometheus
t_prometheus() {
  retry 20 curl_s "http://$HOST:9090/-/ready" >/dev/null
  # Every scrape job is named after its compose service: the ones that are running must be "up".
  # shellcheck disable=SC2317,SC2329  # invoked through retry
  check_targets() {
    local bad=0 job health
    while read -r job health; do
      if [[ "${STATE[$job]:-down}" == up && "$health" != up ]]; then bad=1; fi
    done < <(curl_s "http://$HOST:9090/api/v1/targets" | python3 -c '
import sys, json
for t in json.load(sys.stdin)["data"]["activeTargets"]:
    print(t["labels"]["job"], t["health"])')
    return "$bad"
  }
  retry 20 check_targets || { echo "a scrape target of a running service is down" >&2; return 1; }
}

# covers: otel-collector tempo loki prometheus
t_otlp_pipeline() {
  HOST="$HOST" python3 - <<'PY'
import json, os, secrets, time, urllib.parse, urllib.request

host = os.environ["HOST"]
now = str(time.time_ns())
trace_id, span_id = secrets.token_hex(16), secrets.token_hex(8)
svc = {"attributes": [{"key": "service.name", "value": {"stringValue": "platform-smoke"}}]}

def post(path, payload):
    req = urllib.request.Request(f"http://{host}:4318{path}", data=json.dumps(payload).encode(),
                                 headers={"Content-Type": "application/json"})
    assert urllib.request.urlopen(req, timeout=10).status == 200, path

post("/v1/traces", {"resourceSpans": [{"resource": svc, "scopeSpans": [{"spans": [{
    "traceId": trace_id, "spanId": span_id, "name": "smoke", "kind": 1,
    "startTimeUnixNano": now, "endTimeUnixNano": str(int(now) + 50_000_000)}]}]}]})
post("/v1/metrics", {"resourceMetrics": [{"resource": svc, "scopeMetrics": [{"metrics": [{
    "name": "platform_smoke_gauge", "gauge": {"dataPoints": [{"timeUnixNano": now, "asDouble": 42.0}]}}]}]}]})
post("/v1/logs", {"resourceLogs": [{"resource": svc, "scopeLogs": [{"logRecords": [{
    "timeUnixNano": now, "severityText": "INFO", "body": {"stringValue": "smoke-" + trace_id},
    "traceId": trace_id, "spanId": span_id}]}]}]})

def wait_for(name, probe, tries=30):
    for _ in range(tries):
        try:
            if probe():
                return
        except Exception:
            pass
        time.sleep(2)
    raise SystemExit(f"{name}: ingested data never became queryable")

def get(url):
    return json.load(urllib.request.urlopen(url, timeout=10))

wait_for("tempo", lambda: get(f"http://{host}:3200/api/traces/{trace_id}").get("batches"))
wait_for("prometheus", lambda: get(f"http://{host}:9090/api/v1/query?query=platform_smoke_gauge")["data"]["result"])
q = urllib.parse.quote('{service_name="platform-smoke"}')
wait_for("loki", lambda: get(f"http://{host}:3100/loki/api/v1/query_range?query={q}&limit=5")["data"]["result"])
PY
}

# covers: alloy loki
t_alloy() {
  # shellcheck disable=SC2317,SC2329  # invoked through retry
  streams() {
    curl_s -G "http://$HOST:3100/loki/api/v1/query_range" --data-urlencode 'query={project="platform"}' \
      --data-urlencode 'limit=1' | python3 -c 'import sys,json; sys.exit(0 if json.load(sys.stdin)["data"]["result"] else 1)'
  }
  retry 30 streams || { echo "no container logs from Alloy in Loki" >&2; return 1; }
}

# covers: grafana
t_grafana() {
  assert_eq "$(curl_s "http://$HOST:3000/api/health" | jget database)" ok "grafana database"
  local ds backend
  for ds in prometheus tempo loki; do
    backend=$ds
    [[ "${STATE[$backend]:-down}" == up ]] || { echo "skipping datasource $ds ($backend not running)"; continue; }
    # shellcheck disable=SC2016  # expanded by the inner bash, on purpose
    retry 15 bash -c 'curl -fsS -m 15 -u "$0:$1" "http://$2:3000/api/datasources/uid/$3/health" | grep -q "\"status\":\"OK\""' \
      "${GRAFANA_ADMIN_USER:-admin}" "$GRAFANA_ADMIN_PASSWORD" "$HOST" "$ds" \
      || { echo "grafana datasource $ds is unhealthy" >&2; return 1; }
  done
}

# covers: kafka kafka-init
t_kafka() {
  local img bin=/opt/kafka/bin topic="smoke-$RANDOM" msg="hello-$RANDOM" t got
  img=$(image_of kafka)
  for t in ${KAFKA_TOPICS//,/ }; do # topics requested through KAFKA_TOPICS must exist (created by kafka-init)
    docker exec kafka "$bin/kafka-topics.sh" --bootstrap-server kafka:29092 --describe --topic "$t" >/dev/null
  done
  docker exec kafka "$bin/kafka-topics.sh" --bootstrap-server kafka:29092 --create --topic "$topic" \
    --partitions 1 --replication-factor 1 >/dev/null
  # shellcheck disable=SC2064
  trap "docker exec kafka $bin/kafka-topics.sh --bootstrap-server kafka:29092 --delete --topic $topic >/dev/null 2>&1 || true" EXIT
  # Produce through the listener that remote (tailnet) clients use, consume on the internal one.
  echo "$msg" | docker run --rm -i --network host "$img" "$bin/kafka-console-producer.sh" \
    --bootstrap-server "$TAILNET_HOST:9094" --topic "$topic" 2>/dev/null
  got=$(docker exec kafka "$bin/kafka-console-consumer.sh" --bootstrap-server kafka:29092 --topic "$topic" \
    --from-beginning --max-messages 1 --timeout-ms 30000 2>/dev/null)
  assert_eq "$got" "$msg" "message produced on $TAILNET_HOST:9094 and consumed on kafka:29092"
}

# covers: kafka-ui
t_kafka_ui() {
  retry 15 curl_s "http://$HOST:8085/api/clusters" >/dev/null
  local status
  status=$(curl_s "http://$HOST:8085/api/clusters" | jget 0.status)
  assert_eq "${status,,}" online "cluster status"
}

# covers: schema-registry
t_schema_registry() {
  curl_s "http://$HOST:8086/apis/registry/v3/system/info" | jget version >/dev/null
  local subject="smoke-$RANDOM-value" id
  id=$(curl_s -X POST "http://$HOST:8086/apis/ccompat/v7/subjects/$subject/versions" \
    -H 'Content-Type: application/vnd.schemaregistry.v1+json' -d '{"schema":"{\"type\":\"string\"}"}' | jget id)
  [[ "$id" =~ ^[0-9]+$ ]] || { echo "schema was not registered: $id" >&2; return 1; }
  grep -q "$subject" < <(curl_s "http://$HOST:8086/apis/ccompat/v7/subjects")
  curl_s -X DELETE "http://$HOST:8086/apis/ccompat/v7/subjects/$subject" >/dev/null
}

# covers: debezium
t_debezium() {
  grep -q PostgresConnector < <(curl_s "http://$HOST:8083/connector-plugins") \
    || { echo "Postgres connector plugin is not installed" >&2; return 1; }
  curl_s "http://$HOST:8083/connectors" >/dev/null
}

# covers: elasticsearch
t_elasticsearch() {
  local status idx="smoke-$RANDOM" hits
  status=$(curl_s "http://$HOST:9200/_cluster/health" | jget status)
  [[ "$status" == green || "$status" == yellow ]] || { echo "cluster status: $status" >&2; return 1; }
  curl_s -X PUT "http://$HOST:9200/$idx/_doc/1?refresh=true" -H 'Content-Type: application/json' -d '{"msg":"hello"}' >/dev/null
  hits=$(curl_s "http://$HOST:9200/$idx/_search?q=msg:hello" | jget hits.total.value)
  curl_s -X DELETE "http://$HOST:9200/$idx" >/dev/null
  assert_eq "$hits" 1 "indexed document found by search"
}

# covers: camunda
t_camunda() {
  # shellcheck disable=SC2016  # expanded by the inner bash, on purpose
  retry 30 bash -c 'curl -fsS -m 15 "http://$0:8081/actuator/health" | grep -q "\"status\":\"UP\""' "$HOST" \
    || { echo "actuator health is not UP" >&2; return 1; }
  local brokers
  brokers=$(curl_s "http://$HOST:8081/v2/topology" | python3 -c 'import sys,json; print(len(json.load(sys.stdin)["brokers"]))')
  (( brokers >= 1 )) || { echo "no Zeebe broker in the topology" >&2; return 1; }
  port_open "$HOST" 26500
}

# ── runner ───────────────────────────────────────────────────────────────────────

declare -A STATE # compose service -> up | finished (one-shot exited 0) | down

refresh_state() {
  STATE=()
  local svc state code
  while read -r svc state code; do
    case "$state" in
      running) STATE[$svc]=up ;;
      exited) if [[ "$code" == 0 ]]; then STATE[$svc]=finished; else STATE[$svc]=down; fi ;;
      *) STATE[$svc]=down ;;
    esac
  done < <(docker compose --profile '*' ps -a --format '{{.Service}} {{.State}} {{.ExitCode}}' 2>/dev/null)
}

wait_ready() {
  local deadline=$((SECONDS + WAIT)) svc info st hl ec
  for svc in $REQUIRED; do
    while true; do
      info=$(docker inspect -f '{{.State.Status}}|{{if .State.Health}}{{.State.Health.Status}}{{end}}|{{.State.ExitCode}}' "$svc" 2>/dev/null || echo "missing||")
      IFS='|' read -r st hl ec <<<"$info"
      if [[ "$st" == running && ( -z "$hl" || "$hl" == healthy ) ]] || [[ "$st" == exited && "$ec" == 0 ]]; then
        break
      fi
      if (( SECONDS >= deadline )); then
        echo "timed out waiting for $svc (state=$st health=${hl:-none})" >&2
        break
      fi
      sleep 3
    done
  done
}

if (( WAIT > 0 )) && [[ -n "$REQUIRED" ]]; then
  echo "Waiting up to ${WAIT}s for: $REQUIRED"
  wait_ready
fi
refresh_state

pass=0 fail=0 skip=0
summary=""
while read -r fn covers; do
  if (( ${#ONLY[@]} > 0 )) && [[ " ${ONLY[*]} " != *" $fn "* ]]; then continue; fi

  missing="" needed=false
  for s in $covers; do
    [[ " $REQUIRED " == *" $s "* ]] && needed=true
    [[ "${STATE[$s]:-down}" == down ]] && missing+="$s "
  done

  if [[ -n "$missing" ]]; then
    if $needed; then
      printf '  FAIL  %-18s required service not running: %s\n' "$fn" "$missing"
      fail=$((fail + 1)); summary+="| $fn | ❌ not running |"$'\n'
    else
      printf '  skip  %-18s not running: %s\n' "$fn" "$missing"
      skip=$((skip + 1)); summary+="| $fn | ⏭️ skipped |"$'\n'
    fi
    continue
  fi

  start=$SECONDS
  if out=$( ( set -euo pipefail; "$fn" ) 2>&1 ); then
    printf '  PASS  %-18s (%ss)  covers: %s\n' "$fn" "$((SECONDS - start))" "$covers"
    pass=$((pass + 1)); summary+="| $fn | ✅ passed |"$'\n'
  else
    printf '  FAIL  %-18s (%ss)\n' "$fn" "$((SECONDS - start))"
    echo "          ${out//$'\n'/$'\n          '}"
    fail=$((fail + 1)); summary+="| $fn | ❌ failed |"$'\n'
  fi
done < <(tests/registry.sh)

echo
echo "passed: $pass   failed: $fail   skipped: $skip"
if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  {
    echo "### Smoke tests"
    echo "| test | result |"
    echo "|---|---|"
    printf '%s' "$summary"
  } >>"$GITHUB_STEP_SUMMARY"
fi
(( pass + fail == 0 )) && echo "nothing ran: no tested service is running" >&2
(( fail == 0 ))

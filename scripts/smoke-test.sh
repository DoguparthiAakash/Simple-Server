#!/bin/sh
# Quick smoke test for both Simple-Server backends (C orchestrator + C web UI).
#
# Usage:  bash scripts/smoke-test.sh [orchestrator-url] [webui-url]
# Exits non-zero on the first failing check. No auth is required when the
# servers run in dev mode (SIMPLE_SERVER_TOKEN unset).
set -e

ORCH_URL=${1:-http://localhost:8081}
UI_URL=${2:-http://localhost:8080}

pass=0; fail=0

check() { # check <name> <expected-status> <curl args...>
  name=$1; want=$2; shift 2
  got=$(curl -s -o /dev/null -w '%{http_code}' "$@") || got=000
  if [ "$got" = "$want" ]; then
    echo "ok   $name ($got)"; pass=$((pass+1))
  else
    echo "FAIL $name (want $want, got $got)"; fail=$((fail+1))
  fi
}

json_has() { # json_has <name> <url> <substring>
  name=$1; url=$2; needle=$3
  body=$(curl -s "$url")
  case "$body" in
    *"$needle"*) echo "ok   $name (contains '$needle')"; pass=$((pass+1)) ;;
    *) echo "FAIL $name (missing '$needle' in: $(echo "$body" | head -c 120))"; fail=$((fail+1)) ;;
  esac
}

echo "== orchestrator ($ORCH_URL) =="
check "ping"                 200 "$ORCH_URL/api/v1/ping"
check "hardware"             200 "$ORCH_URL/api/v1/hardware"
check "metrics history"      200 "$ORCH_URL/api/v1/metrics/history"
check "storage"              200 "$ORCH_URL/api/v1/storage"
check "network"              200 "$ORCH_URL/api/v1/network"
check "processes"            200 "$ORCH_URL/api/v1/processes"
check "module store"         200 "$ORCH_URL/api/v1/store"
check "resource list (dev)"  200 "$ORCH_URL/api/v1/vms"
check "unknown route 404"    404 "$ORCH_URL/api/v1/does-not-exist"
json_has "ping body"         "$ORCH_URL/api/v1/ping" '"pong"'
json_has "history shape"     "$ORCH_URL/api/v1/metrics/history" '"samples"'
json_has "processes shape"   "$ORCH_URL/api/v1/processes" '"items"'

echo "== web UI ($UI_URL) =="
check "static page"     200 "$UI_URL/"
check "status"          200 "$UI_URL/api/status"
check "history"         200 "$UI_URL/api/history"
check "storage"         200 "$UI_URL/api/storage"
check "network"         200 "$UI_URL/api/network"
check "processes"       200 "$UI_URL/api/processes"
check "store"           200 "$UI_URL/api/store"
json_has "status body"  "$UI_URL/api/status" '"mem_used_pct"'
json_has "processes body" "$UI_URL/api/processes" '"rss_kb"'

echo "== login rate limiter (orchestrator) =="
# 5 failed logins must turn into HTTP 429 on the next attempt.
for i in 1 2 3 4 5; do
  curl -s -o /dev/null -X POST "$ORCH_URL/api/v1/auth/login" \
       -d '{"username":"nosuchuser","password":"wrong"}'
done
check "brute force blocked" 429 -X POST "$ORCH_URL/api/v1/auth/login" \
      -d '{"username":"nosuchuser","password":"wrong"}'

echo
echo "passed: $pass  failed: $fail"
[ "$fail" = 0 ]

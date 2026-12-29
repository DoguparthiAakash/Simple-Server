#!/usr/bin/env bash
# tests/api-test.sh — end-to-end API integration tests for the pure C stack.
#
# Builds the orchestrator and the web UI for the host (x86/ARM, no cross
# toolchain needed), boots both on scratch ports with temporary data dirs,
# and exercises every public/protected endpoint:
#
#   orchestrator : ping, version, uptime, health, auth login (+ rate limit),
#                  hardware, metrics/history, processes, storage, network,
#                  module store listing
#   webui        : version, info, status, history, storage, network,
#                  processes, UI
#
# Usage:  bash tests/api-test.sh          (build if needed + test)
#         TEST_ONLY=1 bash tests/api-test.sh   (skip the build)
set -u

PASS=0; FAIL=0
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ORCH_PORT="${ORCH_PORT:-18081}"
WEBUI_PORT="${WEBUI_PORT:-18080}"
TOKEN="testtoken-$RANDOM"
WORK="$(mktemp -d)"
ORCH_PID=""; WEBUI_PID=""

cleanup() {
  [ -n "$ORCH_PID" ] && kill "$ORCH_PID" 2>/dev/null
  [ -n "$WEBUI_PID" ] && kill "$WEBUI_PID" 2>/dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT

ok()   { PASS=$((PASS+1)); echo "  PASS: $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  FAIL: $1"; }

check() { # check <name> <expected-fragment> [curl args...] <url>
  local name="$1" want="$2"; shift 2
  local url="${@: -1}"
  local args=("${@:1:$#-1}")
  local got
  got=$(curl -s -m 10 "${args[@]}" "$url")
  case "$got" in
    *"$want"*) ok "$name" ;;
    *) bad "$name — wanted '$want' in: $(echo "$got" | head -c 200)" ;;
  esac
}

status_is() { # status_is <name> <code> [curl args...] <url>
  local name="$1" want="$2"; shift 2
  local url="${@: -1}"
  local args=("${@:1:$#-1}")
  local got
  got=$(curl -s -m 10 -o /dev/null -w '%{http_code}' "${args[@]}" "$url")
  [ "$got" = "$want" ] && ok "$name" || bad "$name — HTTP $got, wanted $want"
}

echo "== building (host arch) =="
if [ "${TEST_ONLY:-0}" != "1" ]; then
  curl -sf https://raw.githubusercontent.com/cesanta/mongoose/7.14/mongoose.c -o ui-c/mongoose.c || true
  curl -sf https://raw.githubusercontent.com/cesanta/mongoose/7.14/mongoose.h -o ui-c/mongoose.h || true
  [ -f ui-c/mongoose.c ] || { echo "cannot fetch mongoose source"; exit 1; }
  cc -std=gnu11 -O2 -Iui-c -DSS_VERSION='"test"' \
     -o "$WORK/orchestrator" orchestrator/orchestrator.c ui-c/mongoose.c || exit 1
  cc -std=gnu11 -O2 -DSS_VERSION='"test"' \
     -o "$WORK/webui" ui-c/webui.c ui-c/mongoose.c || exit 1
else
  cp orchestrator/orchestrator "$WORK/orchestrator"
  cp ui-c/webui "$WORK/webui"
fi

echo "== booting services on :$ORCH_PORT / :$WEBUI_PORT =="
SIMPLE_SERVER_PORT="$ORCH_PORT" \
SIMPLE_SERVER_TOKEN="$TOKEN" \
SIMPLE_SERVER_DATA_DIR="$WORK/data" \
SIMPLE_SERVER_BASE_DIR="$ROOT/modstore" \
"$WORK/orchestrator" 2>"$WORK/orch.log" &
ORCH_PID=$!

"$WORK/webui" -l "http://0.0.0.0:$WEBUI_PORT" -d "$ROOT/modstore" \
              -w ui-c/www 2>"$WORK/webui.log" &
WEBUI_PID=$!
sleep 1

ORCH="http://127.0.0.1:$ORCH_PORT"
WEB="http://127.0.0.1:$WEBUI_PORT"
AUTH=(-H "Authorization: Bearer $TOKEN")

echo "== orchestrator: public endpoints =="
check "GET /api/v1/ping"        '"ping":"pong"'   "$ORCH/api/v1/ping"
check "GET /api/v1/version"     '"version"'       "$ORCH/api/v1/version"
check "GET /api/v1/uptime"      '"system_uptime_s"' "$ORCH/api/v1/uptime"
check "GET /api/v1/uptime load" '"load15"'        "$ORCH/api/v1/uptime"
check "GET /api/v1/health"      '"status":"ok"'   "$ORCH/api/v1/health"
check "GET /api/v1/health disk" '"disk_pct"'      "$ORCH/api/v1/health"

echo "== orchestrator: auth =="
status_is "login without token -> 401"        401 "$ORCH/api/v1/hardware"
check "GET hardware with Bearer" '"hostname"' "$ORCH/api/v1/hardware" "${AUTH[@]}"
check "GET processes"            '"processes"' "$ORCH/api/v1/processes" "${AUTH[@]}"
check "GET metrics/history"      '"samples"'   "$ORCH/api/v1/metrics/history" "${AUTH[@]}"
check "GET storage"              '"kind":"storage"' "$ORCH/api/v1/storage" "${AUTH[@]}"
check "GET network"              '"kind":"network"' "$ORCH/api/v1/network" "${AUTH[@]}"

echo "== orchestrator: login flow + rate limit =="
status_is "bad login -> 401" 401 -X POST -H 'Content-Type: application/json' \
  -d '{"username":"admin","password":"WRONG"}' "$ORCH/api/v1/auth/login"
check "good login -> token" '"token"' -X POST -H 'Content-Type: application/json' \
  -d '{"username":"admin","password":"admin"}' "$ORCH/api/v1/auth/login"
RL_GOT=429
for i in 1 2 3 4 5 6 7; do
  code=$(curl -s -m 5 -o /dev/null -w '%{http_code}' -X POST \
    -H 'Content-Type: application/json' \
    -d '{"username":"admin","password":"nope"}' "$ORCH/api/v1/auth/login")
  [ "$code" = "429" ] && { RL_GOT=429; break; } || RL_GOT=$code
done
[ "$RL_GOT" = "429" ] && ok "login rate limit kicks in (429)" \
                        || bad "login rate limit — got HTTP $RL_GOT"

echo "== orchestrator: module store =="
STORE=$(curl -s -m 60 "${AUTH[@]}" "$ORCH/api/v1/store")
N=$(echo "$STORE" | tr ',' '\n' | grep -c '"name"')
[ "$N" -ge 21 ] && ok "store lists $N modules (>= 21)" || bad "store lists only $N modules"

echo "== webui =="
check "GET /api/version"   '"version"'    "$WEB/api/version"
check "GET /api/info"      '"hostname"'   "$WEB/api/info"
check "GET /api/info os"   '"os"'        "$WEB/api/info"
check "GET /api/status"    '"mem_used_pct"' "$WEB/api/status"
check "GET /api/history"   '"samples"'    "$WEB/api/history"
check "GET /api/storage"   '"items"'      "$WEB/api/storage"
check "GET /api/network"   '"items"'      "$WEB/api/network"
check "GET /api/processes" '"items"'      "$WEB/api/processes"
check "GET /api/store"     '"modules"'    "$WEB/api/store"
UI=$(curl -s -m 5 "$WEB/")
case "$UI" in *modq*) ok "UI serves with module search box" ;; *) bad "UI missing search box" ;; esac

echo
echo "=================================================="
echo " results: $PASS passed, $FAIL failed"
echo "=================================================="
[ "$FAIL" = 0 ]

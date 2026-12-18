#!/usr/bin/env bash
# test-herdr-bg-report.sh — herdr-bg-report.sh label writer, with a stub hc.
#
# Usage: bash tests/herdr/test-herdr-bg-report.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
HOOK="$SCRIPT_DIR/../../plugins-claude/herdr/scripts/herdr-bg-report.sh"

PASS=0
FAIL=0
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# Stub hc: `get` prints $STUB_GET_JSON; `label` records its args to $STUB_LOG.
cat >"$TMP/hc" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  get) cat "$STUB_GET_JSON" ;;
  label) shift; printf '%s\n' "$*" >>"$STUB_LOG" ;;
esac
STUB
chmod +x "$TMP/hc"
export HERDR_BG_HC="$TMP/hc"
export STUB_LOG="$TMP/log"
export STUB_GET_JSON="$TMP/get.json"
export HC_TERMINAL_ID=t9
export HERDR_BG_NOW_MS=2000

check() {
  if [[ "$2" == "0" ]]; then
    printf "  \033[32m✓\033[0m %s\n" "$1"
    PASS=$((PASS + 1))
  else
    printf "  \033[31m✗\033[0m %s\n    %s\n" "$1" "${3:-}" >&2
    FAIL=$((FAIL + 1))
  fi
}

reset() {
  : >"$STUB_LOG"
  echo '{"labels":{}}' >"$STUB_GET_JSON"
}

run() { # run <payload-json>; returns hook rc, captures stdout in $OUT
  local rc=0
  OUT=$(bash "$HOOK" <<<"$1" 2>&1) || rc=$?
  return "$rc"
}

# Value of the last `label t9 bg=...` call, without the key prefix.
last_value() { tail -n1 "$STUB_LOG" | sed -e 's/^t9 bg=//'; }

PAYLOAD='{"hook_event_name":"Stop","background_tasks":[
 {"id":"b1","type":"shell","status":"running","description":"watch\nCI run","command":"gh run watch"},
 {"id":"a1","type":"subagent","status":"running","description":"explore repo","agent_type":"Explore"},
 {"id":"m1","type":"monitor","status":"running","command":"tail -f log"}],
 "session_crons":[{"id":"c1","schedule":"*/5 * * * *","recurring":true,"prompt":"x"}]}'

echo "tasks present"
reset
rc=0; run "$PAYLOAD" || rc=$?
v=$(last_value)
check "exit 0, no output" "$([[ $rc -eq 0 && -z "$OUT" ]] && echo 0 || echo 1)" "rc=$rc out=$OUT"
check "label key bg set" "$(grep -q '^t9 bg={' "$STUB_LOG" && echo 0 || echo 1)" "$(cat "$STUB_LOG")"
check "v/at" "$(jq -e '.v==1 and .at==2000' <<<"$v" >/dev/null && echo 0 || echo 1)" "$v"
check "3 tasks, since=now" "$(jq -e '(.tasks|length)==3 and all(.tasks[]; .since==2000)' <<<"$v" >/dev/null && echo 0 || echo 1)" "$v"
check "desc: newline collapsed" "$(jq -e '.tasks[0].desc=="watch CI run"' <<<"$v" >/dev/null && echo 0 || echo 1)" "$v"
check "desc falls back to command" "$(jq -e '.tasks[2].desc=="tail -f log"' <<<"$v" >/dev/null && echo 0 || echo 1)" "$v"
check "agent_type only on subagent" "$(jq -e '.tasks[1].agent_type=="Explore" and (.tasks[0]|has("agent_type")|not)' <<<"$v" >/dev/null && echo 0 || echo 1)" "$v"
check "crons" "$(jq -e '.crons==[{"id":"c1","schedule":"*/5 * * * *","recurring":true}]' <<<"$v" >/dev/null && echo 0 || echo 1)" "$v"
check "SubagentStop also writes" "$(reset; run "${PAYLOAD/Stop/SubagentStop}"; grep -q '^t9 bg={' "$STUB_LOG" && echo 0 || echo 1)"

echo "empty -> removal"
reset
run '{"hook_event_name":"Stop","background_tasks":[],"session_crons":[]}'
check "bg= issued" "$([[ "$(cat "$STUB_LOG")" == "t9 bg=" ]] && echo 0 || echo 1)" "$(cat "$STUB_LOG")"

echo "since carry-over"
reset
prev=$(jq -cn '{v:1,at:1000,tasks:[{id:"b1",type:"shell",desc:"x",since:500}],crons:[]}')
jq -n --arg bg "$prev" '{labels:{bg:$bg}}' >"$STUB_GET_JSON"
run "$PAYLOAD"
v=$(last_value)
check "b1 keeps since=500" "$(jq -e '(.tasks[]|select(.id=="b1")|.since)==500' <<<"$v" >/dev/null && echo 0 || echo 1)" "$v"
check "new ids get now" "$(jq -e '(.tasks[]|select(.id=="a1")|.since)==2000' <<<"$v" >/dev/null && echo 0 || echo 1)" "$v"
echo '{"labels":{"bg":"not json"}}' >"$STUB_GET_JSON"; : >"$STUB_LOG"
run "$PAYLOAD"
check "garbage previous label tolerated" "$(grep -q '^t9 bg={' "$STUB_LOG" && echo 0 || echo 1)"

echo "truncation"
reset
big=$(jq -cn '{hook_event_name:"Stop",background_tasks:[range(0;60)|{id:("t\(.)"),type:"shell",description:("d"*200)}]}' 2>/dev/null ||
  jq -cn '{hook_event_name:"Stop",background_tasks:[range(0;60)|{id:("t\(.)"),type:"shell",description:([range(0;200)|"d"]|join(""))}]}')
run "$big"
v=$(last_value)
check "under 3500 bytes" "$([[ ${#v} -le 3500 ]] && echo 0 || echo 1)" "len=${#v}"
check "truncated:true" "$(jq -e '.truncated==true' <<<"$v" >/dev/null && echo 0 || echo 1)" "$v"
check "desc long clipped to 120" "$(run "$(jq -cn '{hook_event_name:"Stop",background_tasks:[{id:"x",type:"shell",description:([range(0;300)|"d"]|join(""))}]}')"; last_value | jq -e '.tasks[0].desc|length==120' >/dev/null && echo 0 || echo 1)"
many=$(jq -cn '{hook_event_name:"Stop",background_tasks:[range(0;400)|{id:("task-\(.)"),type:"shell",description:"x"}]}')
run "$many"
v=$(last_value)
check "oversized: oldest tasks dropped, still fits" "$(jq -e '.truncated==true and (.tasks|length)<400 and (.tasks|length)>0' <<<"$v" >/dev/null && [[ ${#v} -le 3500 ]] && echo 0 || echo 1)" "len=${#v}"

echo "unset HC_TERMINAL_ID / missing hc"
reset
rc=0; OUT=$(env -u HC_TERMINAL_ID bash "$HOOK" <<<"$PAYLOAD" 2>&1) || rc=$?
check "unset id: exit 0, silent, no hc call" "$([[ $rc -eq 0 && -z "$OUT" && ! -s "$STUB_LOG" ]] && echo 0 || echo 1)" "rc=$rc"
rc=0; OUT=$(HERDR_BG_HC=/nonexistent/hc bash "$HOOK" <<<"$PAYLOAD" 2>&1) || rc=$?
check "missing hc: exit 0, silent" "$([[ $rc -eq 0 && -z "$OUT" ]] && echo 0 || echo 1)" "rc=$rc"
rc=0; run 'garbage{' || rc=$?
check "bad stdin: exit 0, silent" "$([[ $rc -eq 0 && -z "$OUT" ]] && echo 0 || echo 1)" "rc=$rc"

echo "SessionEnd removal"
reset
run '{"hook_event_name":"SessionEnd","reason":"other"}'
check "bg= issued" "$([[ "$(cat "$STUB_LOG")" == "t9 bg=" ]] && echo 0 || echo 1)" "$(cat "$STUB_LOG")"

echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]

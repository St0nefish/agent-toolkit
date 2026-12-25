#!/usr/bin/env bash
# test-required-checks.sh — git-wait against repos whose required checks report
# late or from another workflow, and `--sha` against unrelated runs.
#
# Usage: bash tests/git-wait/test-required-checks.sh [filter]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
GIT_WAIT="$SCRIPT_DIR/../../utils/git-wait"
source "$SCRIPT_DIR/../lib/mock-git.sh"

PASS=0
FAIL=0
FILTER="${1:-}"

MOCK_DIR=""
cleanup() { [[ -n "$MOCK_DIR" ]] && rm -rf "$MOCK_DIR"; }
trap cleanup EXIT
MOCK_DIR=$(mktemp -d)
write_mock_git "$MOCK_DIR" "https://github.com/test/repo.git"

SHA="abcdef1234567890abcdef1234567890abcdef12"
URL="https://github.com/test/repo"

# gh mock. $MOCK_DIR/rollup.N is the rollup for the Nth `state,statusCheckRollup`
# or `statusCheckRollup` poll; the last file repeats. $MOCK_DIR/runs is `run list`.
cat >"$MOCK_DIR/gh" <<EOF
#!/usr/bin/env bash
D="$MOCK_DIR"
rollup() {
  n=\$((\$(cat "\$D/count" 2>/dev/null || echo 0) + 1))
  echo "\$n" >"\$D/count"
  while [[ ! -f "\$D/rollup.\$n" ]]; do n=\$((n - 1)); done
  cat "\$D/rollup.\$n"
}
case "\$*" in
  "pr view"*"--json number,url"*) echo '{"number":7,"url":"$URL/pull/7"}' ;;
  "pr view"*"--json baseRefName"*) echo '{"baseRefName":"master"}' ;;
  "pr view"*"--json state,statusCheckRollup"*) echo "{\"state\":\"OPEN\",\"statusCheckRollup\":\$(rollup)}" ;;
  "pr view"*"--json statusCheckRollup"*) echo "{\"statusCheckRollup\":\$(rollup)}" ;;
  "pr view"*"--json autoMergeRequest"*) echo '{"autoMergeRequest":{}}' ;;
  "pr view"*) echo '{"number":7,"state":"OPEN","headRefName":"feat","mergeable":"MERGEABLE","author":{"login":"a"},"labels":[],"assignees":[],"comments":[],"url":"$URL/pull/7"}' ;;
  "pr list"*) echo '[{"number":7,"state":"OPEN","headRefName":"feat","author":{"login":"a"},"labels":[],"assignees":[],"url":"$URL/pull/7"}]' ;;
  "api repos/{owner}/{repo}/rules/branches/master") echo '[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"ci-fast"},{"context":"ci-slow"}]}}]' ;;
  "api repos/{owner}/{repo}/branches/master") echo '{}' ;;
  "api repos/{owner}/{repo}/actions/runs/11") echo '{"event":"push"}' ;;
  "api repos/{owner}/{repo}/actions/runs/12") echo '{"event":"pull_request"}' ;;
  "run list"*) cat "\$D/runs" ;;
  "run view"*"--log-failed"*) echo "LOG-OF-\$3" ;;
  "run view"*) echo '{"databaseId":1,"status":"completed","conclusion":"success","jobs":[]}' ;;
  *) echo "unexpected gh call: \$*" >&2; exit 1 ;;
esac
EOF
chmod +x "$MOCK_DIR/gh"

FAST='{"__typename":"CheckRun","name":"ci-fast","conclusion":"SUCCESS"}'
slow() { echo "{\"__typename\":\"StatusContext\",\"context\":\"ci-slow\",\"state\":\"$1\",\"targetUrl\":\"$URL/actions/runs/999\"}"; }

reset() { rm -f "$MOCK_DIR"/rollup.* "$MOCK_DIR/count"; echo '[]' >"$MOCK_DIR/runs"; }

gw() {
  CODE=0
  OUT=$(PATH="$MOCK_DIR:$PATH" bash "$GIT_WAIT" "$@" 2>"$MOCK_DIR/stderr") || CODE=$?
  ERR=$(cat "$MOCK_DIR/stderr")
}

check() {
  if [[ "$2" == 0 ]]; then
    printf "  \033[32m✓\033[0m %s\n" "$1"
    ((PASS++)) || true
  else
    printf "  \033[31m✗\033[0m %s  (exit=%s out=%s)\n" "$1" "$CODE" "$OUT"
    ((FAIL++)) || true
  fi
}
wanted() { [[ -z "$FILTER" ]] || grep -qi "$FILTER" <<<"$1"; }
watch() { gw run watch --branch feat --initial-delay 0 --interval 1 --timeout 30 "$@"; }

label="late required check: not a pass until it reports"
if wanted "$label"; then
  reset
  echo "[$FAST]" >"$MOCK_DIR/rollup.1"
  echo "[$FAST]" >"$MOCK_DIR/rollup.2"
  echo "[$FAST,$(slow SUCCESS)]" >"$MOCK_DIR/rollup.3"
  watch
  check "$label" "$([[ "$OUT" == *"status: pass"* && "$(cat "$MOCK_DIR/count")" -ge 3 ]] && echo 0 || echo 1)"
fi

label="required check that never reports fails, by name"
if wanted "$label"; then
  reset
  echo "[$FAST]" >"$MOCK_DIR/rollup.1"
  watch --no-run-timeout 2
  check "$label" "$([[ "$OUT" == *"required check never reported: ci-slow"* ]] && echo 0 || echo 1)"
fi

label="failed status: logs come from the run in its targetUrl"
if wanted "$label"; then
  reset
  echo "[$FAST,$(slow FAILURE)]" >"$MOCK_DIR/rollup.1"
  watch
  check "$label" "$([[ "$OUT" == *"status: fail"* && "$ERR" == *"LOG-OF-999"* ]] && echo 0 || echo 1)"
fi

label="pr wait: failed required check is blocked, even when armed"
if wanted "$label"; then
  reset
  echo "[$FAST,$(slow FAILURE)]" >"$MOCK_DIR/rollup.1"
  gw pr wait --branch feat --interval 1 --timeout 10
  check "$label" "$([[ "$OUT" == *"status: blocked"* && "$OUT" == *"ci-slow"* ]] && echo 0 || echo 1)"
fi

label="superseded failed and cancelled entries are ignored"
if wanted "$label"; then
  reset
  run() { echo "{\"__typename\":\"CheckRun\",\"workflowName\":\"CI\",\"name\":\"ci-fast\",\"conclusion\":\"$1\",\"startedAt\":\"$2\"}"; }
  echo "[$(run FAILURE 2026-01-01T00:00:00Z),$(run CANCELLED 2026-01-01T00:01:00Z),$(run SUCCESS 2026-01-01T00:02:00Z),$(slow SUCCESS)]" >"$MOCK_DIR/rollup.1"
  watch
  check "$label" "$([[ "$OUT" == *"status: pass"* ]] && echo 0 || echo 1)"
fi

label="cancelled required check: pr wait is blocked"
if wanted "$label"; then
  reset
  echo "[{\"__typename\":\"CheckRun\",\"name\":\"ci-fast\",\"conclusion\":\"CANCELLED\"}]" >"$MOCK_DIR/rollup.1"
  gw pr wait --branch feat --interval 1 --timeout 10
  check "$label" "$([[ "$OUT" == *"status: blocked"* ]] && echo 0 || echo 1)"
fi

entry() { # conclusion run-id second
  echo "{\"__typename\":\"CheckRun\",\"workflowName\":\"CI\",\"name\":\"ci-fast\",\"conclusion\":\"$1\",\"startedAt\":\"2026-01-01T00:00:0$3Z\",\"detailsUrl\":\"$URL/actions/runs/$2/job/1\"}"
}

label="failed push run is not hidden by a passing pull_request run"
if wanted "$label"; then
  reset
  echo "[$(entry FAILURE 11 0),$(entry SUCCESS 12 3),$(slow SUCCESS)]" >"$MOCK_DIR/rollup.1"
  watch
  check "$label" "$([[ "$OUT" == *"status: fail"* ]] && echo 0 || echo 1)"
fi

label="cancelled entry waits while another check is pending"
if wanted "$label"; then
  reset
  lint() { echo "{\"__typename\":\"CheckRun\",\"name\":\"lint\",\"conclusion\":\"$1\"}"; }
  echo "[$(entry CANCELLED 12 0),$(lint ""),$(slow SUCCESS)]" >"$MOCK_DIR/rollup.1"
  echo "[$(entry SUCCESS 12 3),$(lint SUCCESS),$(slow SUCCESS)]" >"$MOCK_DIR/rollup.2"
  watch
  check "$label" "$([[ "$OUT" == *"status: pass"* ]] && echo 0 || echo 1)"
fi

label="pending push run is not hidden by a passing pull_request run"
if wanted "$label"; then
  reset
  echo "[$(entry "" 11 0),$(entry SUCCESS 12 3),$(slow SUCCESS)]" >"$MOCK_DIR/rollup.1"
  watch --timeout 3
  check "$label" "$([[ "$OUT" == *"status: timeout"* ]] && echo 0 || echo 1)"
fi

label="--sha: scheduled and dispatched runs are ignored"
if wanted "$label"; then
  reset
  cat >"$MOCK_DIR/runs" <<EOF
[{"databaseId":1,"status":"completed","conclusion":"success","workflowName":"Master","headSha":"$SHA","event":"push","url":"$URL/actions/runs/1"},
 {"databaseId":2,"status":"completed","conclusion":"failure","workflowName":"cron","headSha":"$SHA","event":"schedule"},
 {"databaseId":3,"status":"in_progress","conclusion":"","workflowName":"CI slow","headSha":"$SHA","event":"workflow_dispatch"}]
EOF
  gw run watch --sha "$SHA" --initial-delay 0 --interval 1 --timeout 5
  check "$label" "$([[ "$OUT" == *"status: pass"* ]] && echo 0 || echo 1)"
fi

echo ""
echo "Total: $((PASS + FAIL))  PASS: $PASS  FAIL: $FAIL"
[[ "$FAIL" -eq 0 ]]

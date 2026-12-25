#!/usr/bin/env bash
# test-ci-poll.sh — Test harness for git-wait run watch.
# Uses mock gh/gt scripts via PATH manipulation to test polling logic.
#
# Usage: bash tests/session/test-ci-poll.sh [filter]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
GIT_WAIT="$SCRIPT_DIR/../../utils/git-wait"
source "$SCRIPT_DIR/../lib/mock-git.sh"

PASS=0
FAIL=0
SKIP=0
FILTER="${1:-}"

MOCK_DIR=""
cleanup() { [[ -n "$MOCK_DIR" ]] && rm -rf "$MOCK_DIR"; }
trap cleanup EXIT
MOCK_DIR=$(mktemp -d)

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

run_test() {
  local expected_status="$1" expected_exit="$2" label="$3"

  if [[ -n "$FILTER" ]] && ! grep -qi "$FILTER" <<<"$label"; then
    ((SKIP++)) || true
    return 0
  fi

  local output exit_code
  exit_code=0
  output=$(PATH="$MOCK_DIR:$PATH" bash "$GIT_WAIT" run watch \
    --branch "test-branch" --initial-delay 0 --timeout 3 --interval 1 --no-run-timeout 2 2>/dev/null) || exit_code=$?

  local got_status
  got_status=$(echo "$output" | grep '^status:' | head -1 | sed 's/^status: *//')

  if [[ "$got_status" == "$expected_status" && "$exit_code" == "$expected_exit" ]]; then
    printf "  \033[32m✓\033[0m %s\n" "$label"
    ((PASS++)) || true
  else
    printf "  \033[31m✗\033[0m %s  (expected status=%s exit=%s, got status=%s exit=%s)\n" \
      "$label" "$expected_status" "$expected_exit" "$got_status" "$exit_code"
    ((FAIL++)) || true
  fi
}

write_mock_gh() {
  cat >"$MOCK_DIR/gh" <<'MOCK_HEADER'
#!/usr/bin/env bash
# Mock gh script — reads GH_MOCK_MODE from environment
# The required-check lookup: a PR into master with no protection.
[[ "$*" == *"--json baseRefName"* ]] && { echo '{"baseRefName":"master"}'; exit 0; }
[[ "$1" == "api" ]] && exit 0
MOCK_HEADER
  cat >>"$MOCK_DIR/gh"
  chmod +x "$MOCK_DIR/gh"
}

# Also mock git so platform detection works (returns github.com remote)
write_mock_git "$MOCK_DIR" "https://github.com/test/repo.git"

# ---------------------------------------------------------------------------
# Test: pass — run completes with success
# ---------------------------------------------------------------------------

echo "── run watch: CI outcomes ──"

write_mock_gh <<'EOF'
case "$1:$2" in
  pr:view)
    # No PR found — force fallback to run list path
    exit 1
    ;;
  run:list)
    echo '[{"databaseId":100,"status":"completed","conclusion":"success","workflowName":"CI","headBranch":"test-branch","event":"push","createdAt":"2024-01-01T00:00:00Z","url":"https://github.com/test/repo/actions/runs/100"}]'
    ;;
  run:view)
    echo '{"databaseId":100,"status":"completed","conclusion":"success","workflowName":"CI","headBranch":"test-branch","event":"push","createdAt":"2024-01-01T00:00:00Z","url":"https://github.com/test/repo/actions/runs/100","jobs":[{"databaseId":1,"name":"build","conclusion":"success","status":"completed","steps":[{"name":"checkout","conclusion":"success","status":"completed"}]}]}'
    ;;
esac
EOF

run_test "pass" "0" "success → status: pass, exit 0"

# ---------------------------------------------------------------------------
# Test: fail — run completes with failure
# ---------------------------------------------------------------------------

write_mock_gh <<'EOF'
case "$1:$2" in
  pr:view)
    exit 1
    ;;
  run:list)
    echo '[{"databaseId":200,"status":"completed","conclusion":"failure","workflowName":"CI","headBranch":"test-branch","event":"push","createdAt":"2024-01-01T00:00:00Z","url":"https://github.com/test/repo/actions/runs/200"}]'
    ;;
  run:view)
    # Check for --log-failed (run logs --failed-only)
    if [[ "${3:-}" == "--log-failed" || "${4:-}" == "--log-failed" ]]; then
      echo "Error in test step"
      exit 0
    fi
    echo '{"databaseId":200,"status":"completed","conclusion":"failure","workflowName":"CI","headBranch":"test-branch","event":"push","createdAt":"2024-01-01T00:00:00Z","url":"https://github.com/test/repo/actions/runs/200","jobs":[{"databaseId":1,"name":"lint","conclusion":"failure","status":"completed","steps":[{"name":"run lint","conclusion":"failure","status":"completed"}]},{"databaseId":2,"name":"test","conclusion":"success","status":"completed","steps":[{"name":"run tests","conclusion":"success","status":"completed"}]}]}'
    ;;
esac
EOF

run_test "fail" "0" "failure → status: fail, exit 0"

# Verify failed_jobs field contains the failed job name
output=$(PATH="$MOCK_DIR:$PATH" bash "$GIT_WAIT" run watch \
  --branch "test-branch" --initial-delay 0 --timeout 3 --interval 1 --no-run-timeout 2 2>/dev/null) || true
got_failed=$(echo "$output" | grep '^failed_jobs:' | sed 's/^failed_jobs: *//')
if [[ "$got_failed" == "lint" ]]; then
  printf "  \033[32m✓\033[0m %s\n" "failure → failed_jobs includes 'lint'"
  ((PASS++)) || true
else
  printf "  \033[31m✗\033[0m %s  (got: '%s')\n" "failure → failed_jobs includes 'lint'" "$got_failed"
  ((FAIL++)) || true
fi

# ---------------------------------------------------------------------------
# Test: completed with null conclusion (GitHub race condition) → treated as pass
#
# REGRESSION GUARD — this is the exact scenario that caused repeated watch
# timeouts (#53, #57, #58, #60).  GitHub's API can return status:"completed"
# with conclusion:null.  The jq transform in `run list` maps this to
# "success", but if that transform ever breaks again the fallback case
# statement must still exit (not loop).  If this test fails, the watch loop
# will spin for the full timeout on completed runs.
# ---------------------------------------------------------------------------

write_mock_gh <<'EOF'
case "$1:$2" in
  pr:view)
    exit 1
    ;;
  run:list)
    echo '[{"databaseId":250,"status":"completed","conclusion":null,"workflowName":"CI","headBranch":"test-branch","event":"push","createdAt":"2024-01-01T00:00:00Z","url":"https://github.com/test/repo/actions/runs/250"}]'
    ;;
  run:view)
    echo '{"databaseId":250,"status":"completed","conclusion":null,"workflowName":"CI","headBranch":"test-branch","event":"push","createdAt":"2024-01-01T00:00:00Z","url":"https://github.com/test/repo/actions/runs/250","jobs":[]}'
    ;;
esac
EOF

run_test "pass" "0" "completed (null conclusion) → status: pass, exit 0"

# ---------------------------------------------------------------------------
# Test: cancelled → fail (with reason: cancelled)
# Issue #87: cancelled/skipped runs must NOT be reported as pass — the ship
# and session/end skills gate on `status: pass` and would otherwise advance
# onto an aborted CI run.
# ---------------------------------------------------------------------------

write_mock_gh <<'EOF'
case "$1:$2" in
  pr:view)
    exit 1
    ;;
  run:list)
    echo '[{"databaseId":300,"status":"completed","conclusion":"cancelled","workflowName":"CI","headBranch":"test-branch","event":"push","createdAt":"2024-01-01T00:00:00Z","url":"https://github.com/test/repo/actions/runs/300"}]'
    ;;
  run:view)
    echo '{"databaseId":300,"status":"completed","conclusion":"cancelled","workflowName":"CI","headBranch":"test-branch","event":"push","createdAt":"2024-01-01T00:00:00Z","url":"https://github.com/test/repo/actions/runs/300","jobs":[]}'
    ;;
esac
EOF

run_test "fail" "0" "cancelled → status: fail, exit 0"

# Verify the cancelled run also emits `reason: cancelled`
output=$(PATH="$MOCK_DIR:$PATH" bash "$GIT_WAIT" run watch \
  --branch "test-branch" --initial-delay 0 --timeout 3 --interval 1 --no-run-timeout 2 2>/dev/null) || true
got_reason=$(echo "$output" | grep '^reason:' | sed 's/^reason: *//')
if [[ "$got_reason" == "cancelled" ]]; then
  printf "  \033[32m✓\033[0m %s\n" "cancelled → reason: cancelled"
  ((PASS++)) || true
else
  printf "  \033[31m✗\033[0m %s  (got: '%s')\n" "cancelled → reason: cancelled" "$got_reason"
  ((FAIL++)) || true
fi

# ---------------------------------------------------------------------------
# Test: no-workflow — no runs found
# ---------------------------------------------------------------------------

write_mock_gh <<'EOF'
case "$1:$2" in
  pr:view)
    exit 1
    ;;
  run:list)
    echo '[]'
    ;;
  run:view)
    echo '{}'
    ;;
esac
EOF

run_test "no-workflow" "3" "no runs → status: no-workflow, exit 3"

# ---------------------------------------------------------------------------
# Test: timeout — run stays in_progress past deadline
# ---------------------------------------------------------------------------

write_mock_gh <<'EOF'
case "$1:$2" in
  pr:view)
    exit 1
    ;;
  run:list)
    echo '[{"databaseId":500,"status":"in_progress","conclusion":null,"workflowName":"CI","headBranch":"test-branch","event":"push","createdAt":"2024-01-01T00:00:00Z","url":"https://github.com/test/repo/actions/runs/500"}]'
    ;;
  run:view)
    echo '{"databaseId":500,"status":"in_progress","conclusion":null,"workflowName":"CI","headBranch":"test-branch","event":"push","createdAt":"2024-01-01T00:00:00Z","url":"https://github.com/test/repo/actions/runs/500","jobs":[]}'
    ;;
esac
EOF

run_test "timeout" "2" "in_progress past deadline → status: timeout, exit 2"

# ---------------------------------------------------------------------------
# Test: missing --branch → usage error, exit 1
# ---------------------------------------------------------------------------

echo "── run watch: argument validation ──"

exit_code=0
PATH="$MOCK_DIR:$PATH" bash "$GIT_WAIT" run watch 2>/dev/null || exit_code=$?
if [[ "$exit_code" == "1" ]]; then
  printf "  \033[32m✓\033[0m %s\n" "missing --branch → exit 1"
  ((PASS++)) || true
else
  printf "  \033[31m✗\033[0m %s  (got exit %s)\n" "missing --branch → exit 1" "$exit_code"
  ((FAIL++)) || true
fi

# ---------------------------------------------------------------------------
# Test: url field present in output
# ---------------------------------------------------------------------------

echo "── run watch: output fields ──"

write_mock_gh <<'EOF'
case "$1:$2" in
  pr:view)
    exit 1
    ;;
  run:list)
    echo '[{"databaseId":600,"status":"completed","conclusion":"success","workflowName":"CI","headBranch":"test-branch","event":"push","createdAt":"2024-01-01T00:00:00Z","url":"https://github.com/test/repo/actions/runs/600"}]'
    ;;
  run:view)
    echo '{"databaseId":600,"status":"completed","conclusion":"success","workflowName":"CI","headBranch":"test-branch","event":"push","createdAt":"2024-01-01T00:00:00Z","url":"https://github.com/test/repo/actions/runs/600","jobs":[{"databaseId":1,"name":"build","conclusion":"success","status":"completed","steps":[]}]}'
    ;;
esac
EOF

output=$(PATH="$MOCK_DIR:$PATH" bash "$GIT_WAIT" run watch \
  --branch "test-branch" --initial-delay 0 --timeout 3 --interval 1 --no-run-timeout 2 2>/dev/null) || true
got_url=$(echo "$output" | grep '^url:' | sed 's/^url: *//')
if [[ "$got_url" == *"github.com"* ]]; then
  printf "  \033[32m✓\033[0m %s\n" "output includes url field"
  ((PASS++)) || true
else
  printf "  \033[31m✗\033[0m %s  (got: '%s')\n" "output includes url field" "$got_url"
  ((FAIL++)) || true
fi

got_duration=$(echo "$output" | grep '^duration:' | sed 's/^duration: *//')
if [[ "$got_duration" == *"s" ]]; then
  printf "  \033[32m✓\033[0m %s\n" "output includes duration field"
  ((PASS++)) || true
else
  printf "  \033[31m✗\033[0m %s  (got: '%s')\n" "output includes duration field" "$got_duration"
  ((FAIL++)) || true
fi

# ===========================================================================
# PR-based path tests (GitHub statusCheckRollup)
# ===========================================================================

echo "── run watch: PR-based CI status ──"

# Helper for PR-path tests — mock returns a PR so the PR path is used
run_pr_test() {
  local expected_status="$1" expected_exit="$2" label="$3"

  if [[ -n "$FILTER" ]] && ! grep -qi "$FILTER" <<<"$label"; then
    ((SKIP++)) || true
    return 0
  fi

  local output exit_code
  exit_code=0
  output=$(PATH="$MOCK_DIR:$PATH" bash "$GIT_WAIT" run watch \
    --branch "test-branch" --initial-delay 0 --timeout 3 --interval 1 --no-run-timeout 2 2>/dev/null) || exit_code=$?

  local got_status
  got_status=$(echo "$output" | grep '^status:' | head -1 | sed 's/^status: *//')

  if [[ "$got_status" == "$expected_status" && "$exit_code" == "$expected_exit" ]]; then
    printf "  \033[32m✓\033[0m %s\n" "$label"
    ((PASS++)) || true
  else
    printf "  \033[31m✗\033[0m %s  (expected status=%s exit=%s, got status=%s exit=%s)\n" \
      "$label" "$expected_status" "$expected_exit" "$got_status" "$exit_code"
    ((FAIL++)) || true
  fi
}

# PR path: all checks pass
write_mock_gh <<'EOF'
case "$1:$2" in
  pr:view)
    # Check for --json flag to distinguish lookup vs status poll
    if [[ "$*" == *"number,url"* ]]; then
      echo '{"number":42,"url":"https://github.com/test/repo/pull/42"}'
    else
      echo '{"state":"OPEN","url":"https://github.com/test/repo/pull/42","statusCheckRollup":[{"__typename":"CheckRun","name":"build","status":"COMPLETED","conclusion":"SUCCESS"},{"__typename":"CheckRun","name":"lint","status":"COMPLETED","conclusion":"SUCCESS"}]}'
    fi
    ;;
esac
EOF

run_pr_test "pass" "0" "PR checks all pass → status: pass, exit 0"

# PR path: a check fails
write_mock_gh <<'EOF'
case "$1:$2" in
  pr:view)
    if [[ "$*" == *"number,url"* ]]; then
      echo '{"number":43,"url":"https://github.com/test/repo/pull/43"}'
    else
      echo '{"state":"OPEN","url":"https://github.com/test/repo/pull/43","statusCheckRollup":[{"__typename":"CheckRun","name":"build","status":"COMPLETED","conclusion":"SUCCESS"},{"__typename":"CheckRun","name":"lint","status":"COMPLETED","conclusion":"FAILURE"}]}'
    fi
    ;;
  run:list)
    echo '[]'
    ;;
esac
EOF

run_pr_test "fail" "0" "PR check failure → status: fail, exit 0"

# Verify failed_jobs contains the failed check name
output=$(PATH="$MOCK_DIR:$PATH" bash "$GIT_WAIT" run watch \
  --branch "test-branch" --initial-delay 0 --timeout 3 --interval 1 --no-run-timeout 2 2>/dev/null) || true
got_failed=$(echo "$output" | grep '^failed_jobs:' | sed 's/^failed_jobs: *//')
if [[ "$got_failed" == "lint" ]]; then
  printf "  \033[32m✓\033[0m %s\n" "PR check failure → failed_jobs includes 'lint'"
  ((PASS++)) || true
else
  printf "  \033[31m✗\033[0m %s  (got: '%s')\n" "PR check failure → failed_jobs includes 'lint'" "$got_failed"
  ((FAIL++)) || true
fi

# PR path: PR already merged
write_mock_gh <<'EOF'
case "$1:$2" in
  pr:view)
    if [[ "$*" == *"number,url"* ]]; then
      echo '{"number":44,"url":"https://github.com/test/repo/pull/44"}'
    else
      echo '{"state":"MERGED","url":"https://github.com/test/repo/pull/44","statusCheckRollup":[]}'
    fi
    ;;
esac
EOF

run_pr_test "pass" "0" "PR merged → status: pass, exit 0"

# PR path: PR closed without merge
write_mock_gh <<'EOF'
case "$1:$2" in
  pr:view)
    if [[ "$*" == *"number,url"* ]]; then
      echo '{"number":45,"url":"https://github.com/test/repo/pull/45"}'
    else
      echo '{"state":"CLOSED","url":"https://github.com/test/repo/pull/45","statusCheckRollup":[]}'
    fi
    ;;
esac
EOF

run_pr_test "closed" "0" "PR closed → status: closed, exit 0"

# PR path: checks still pending → timeout
write_mock_gh <<'EOF'
case "$1:$2" in
  pr:view)
    if [[ "$*" == *"number,url"* ]]; then
      echo '{"number":46,"url":"https://github.com/test/repo/pull/46"}'
    else
      echo '{"state":"OPEN","url":"https://github.com/test/repo/pull/46","statusCheckRollup":[{"__typename":"CheckRun","name":"build","status":"IN_PROGRESS","conclusion":null}]}'
    fi
    ;;
esac
EOF

run_pr_test "timeout" "2" "PR checks pending → status: timeout, exit 2"

# ===========================================================================
# Pre-check tests — verify watch exits immediately for terminal states
# ===========================================================================

echo "── run watch: pre-check (skips initial delay) ──"

# Helper that verifies both status and duration: 0s (proves pre-check fired)
run_precheck_test() {
  local expected_status="$1" expected_exit="$2" label="$3"

  if [[ -n "$FILTER" ]] && ! grep -qi "$FILTER" <<<"$label"; then
    ((SKIP++)) || true
    return 0
  fi

  local output exit_code
  exit_code=0
  # Use a large initial-delay — if pre-check works, we never sleep it
  output=$(PATH="$MOCK_DIR:$PATH" bash "$GIT_WAIT" run watch \
    --branch "test-branch" --initial-delay 30 --timeout 60 --interval 10 2>/dev/null) || exit_code=$?

  local got_status got_duration
  got_status=$(echo "$output" | grep '^status:' | head -1 | sed 's/^status: *//')
  got_duration=$(echo "$output" | grep '^duration:' | head -1 | sed 's/^duration: *//')

  if [[ "$got_status" == "$expected_status" && "$exit_code" == "$expected_exit" && "$got_duration" == "0s" ]]; then
    printf "  \033[32m✓\033[0m %s\n" "$label"
    ((PASS++)) || true
  else
    printf "  \033[31m✗\033[0m %s  (expected status=%s exit=%s duration=0s, got status=%s exit=%s duration=%s)\n" \
      "$label" "$expected_status" "$expected_exit" "$got_status" "$exit_code" "$got_duration"
    ((FAIL++)) || true
  fi
}

# Pre-check: PR already merged
write_mock_gh <<'EOF'
case "$1:$2" in
  pr:view)
    if [[ "$*" == *"number,url"* ]]; then
      echo '{"number":50,"url":"https://github.com/test/repo/pull/50"}'
    else
      echo '{"state":"MERGED","url":"https://github.com/test/repo/pull/50","statusCheckRollup":[]}'
    fi
    ;;
esac
EOF

run_precheck_test "pass" "0" "PR already merged → instant exit, duration 0s"

# Pre-check: PR already closed
write_mock_gh <<'EOF'
case "$1:$2" in
  pr:view)
    if [[ "$*" == *"number,url"* ]]; then
      echo '{"number":51,"url":"https://github.com/test/repo/pull/51"}'
    else
      echo '{"state":"CLOSED","url":"https://github.com/test/repo/pull/51","statusCheckRollup":[]}'
    fi
    ;;
esac
EOF

run_precheck_test "closed" "0" "PR already closed → instant exit, duration 0s"

# Pre-check: CI already passed (PR path)
write_mock_gh <<'EOF'
case "$1:$2" in
  pr:view)
    if [[ "$*" == *"number,url"* ]]; then
      echo '{"number":52,"url":"https://github.com/test/repo/pull/52"}'
    else
      echo '{"state":"OPEN","url":"https://github.com/test/repo/pull/52","statusCheckRollup":[{"__typename":"CheckRun","name":"build","status":"COMPLETED","conclusion":"SUCCESS"}]}'
    fi
    ;;
esac
EOF

run_precheck_test "pass" "0" "CI already passed (PR) → instant exit, duration 0s"

# Pre-check: CI already failed (PR path)
write_mock_gh <<'EOF'
case "$1:$2" in
  pr:view)
    if [[ "$*" == *"number,url"* ]]; then
      echo '{"number":53,"url":"https://github.com/test/repo/pull/53"}'
    else
      echo '{"state":"OPEN","url":"https://github.com/test/repo/pull/53","statusCheckRollup":[{"__typename":"CheckRun","name":"lint","status":"COMPLETED","conclusion":"FAILURE"}]}'
    fi
    ;;
  run:list)
    echo '[]'
    ;;
esac
EOF

run_precheck_test "fail" "0" "CI already failed (PR) → instant exit, duration 0s"

# Pre-check: CI already passed (fallback path, no PR)
write_mock_gh <<'EOF'
case "$1:$2" in
  pr:view)
    exit 1
    ;;
  run:list)
    echo '[{"databaseId":700,"status":"completed","conclusion":"success","workflowName":"CI","headBranch":"test-branch","event":"push","createdAt":"2024-01-01T00:00:00Z","url":"https://github.com/test/repo/actions/runs/700"}]'
    ;;
  run:view)
    echo '{"databaseId":700,"status":"completed","conclusion":"success","workflowName":"CI","headBranch":"test-branch","event":"push","createdAt":"2024-01-01T00:00:00Z","url":"https://github.com/test/repo/actions/runs/700","jobs":[]}'
    ;;
esac
EOF

run_precheck_test "pass" "0" "CI already passed (no PR) → instant exit, duration 0s"

# Pre-check: CI already failed (fallback path, no PR)
write_mock_gh <<'EOF'
case "$1:$2" in
  pr:view)
    exit 1
    ;;
  run:list)
    echo '[{"databaseId":800,"status":"completed","conclusion":"failure","workflowName":"CI","headBranch":"test-branch","event":"push","createdAt":"2024-01-01T00:00:00Z","url":"https://github.com/test/repo/actions/runs/800"}]'
    ;;
  run:view)
    if [[ "${3:-}" == "--log-failed" || "${4:-}" == "--log-failed" ]]; then
      echo "Error in test step"
      exit 0
    fi
    echo '{"databaseId":800,"status":"completed","conclusion":"failure","workflowName":"CI","headBranch":"test-branch","event":"push","createdAt":"2024-01-01T00:00:00Z","url":"https://github.com/test/repo/actions/runs/800","jobs":[{"databaseId":1,"name":"lint","conclusion":"failure","status":"completed","steps":[]}]}'
    ;;
esac
EOF

run_precheck_test "fail" "0" "CI already failed (no PR) → instant exit, duration 0s"

# Pre-check: CI still pending (PR path) → should NOT pre-check exit, should proceed to poll
write_mock_gh <<'EOF'
case "$1:$2" in
  pr:view)
    if [[ "$*" == *"number,url"* ]]; then
      echo '{"number":55,"url":"https://github.com/test/repo/pull/55"}'
    else
      echo '{"state":"OPEN","url":"https://github.com/test/repo/pull/55","statusCheckRollup":[{"__typename":"CheckRun","name":"build","status":"IN_PROGRESS","conclusion":null}]}'
    fi
    ;;
esac
EOF

# This should timeout (not pre-check exit) since CI is still pending
exit_code=0
output=$(PATH="$MOCK_DIR:$PATH" bash "$GIT_WAIT" run watch \
  --branch "test-branch" --initial-delay 0 --timeout 10 --interval 1 --no-run-timeout 2 2>/dev/null) || exit_code=$?
got_status=$(echo "$output" | grep '^status:' | head -1 | sed 's/^status: *//')
if [[ "$got_status" == "timeout" && "$exit_code" == "2" ]]; then
  printf "  \033[32m✓\033[0m %s\n" "CI pending → pre-check does not exit, falls through to poll"
  ((PASS++)) || true
else
  printf "  \033[31m✗\033[0m %s  (expected timeout/2, got %s/%s)\n" \
    "CI pending → pre-check does not exit, falls through to poll" "$got_status" "$exit_code"
  ((FAIL++)) || true
fi

# Pre-check: no runs yet (fallback path) → should NOT pre-check exit
write_mock_gh <<'EOF'
case "$1:$2" in
  pr:view)
    exit 1
    ;;
  run:list)
    echo '[]'
    ;;
esac
EOF

exit_code=0
output=$(PATH="$MOCK_DIR:$PATH" bash "$GIT_WAIT" run watch \
  --branch "test-branch" --initial-delay 0 --timeout 10 --interval 1 --no-run-timeout 2 2>/dev/null) || exit_code=$?
got_status=$(echo "$output" | grep '^status:' | head -1 | sed 's/^status: *//')
if [[ "$got_status" == "no-workflow" && "$exit_code" == "3" ]]; then
  printf "  \033[32m✓\033[0m %s\n" "no runs yet → pre-check does not exit, falls through to poll"
  ((PASS++)) || true
else
  printf "  \033[31m✗\033[0m %s  (expected no-workflow/3, got %s/%s)\n" \
    "no runs yet → pre-check does not exit, falls through to poll" "$got_status" "$exit_code"
  ((FAIL++)) || true
fi

# ===========================================================================
# Gitea path tests (issue #87 — job-level failure aggregation)
#
# These tests swap the git mock to a Gitea remote and add a gt mock so
# detect_platform picks the gitea code path. They cover:
#   - run-level success masking a failed job → status: fail (the #87 repro)
#   - run-level failure → status: fail
#   - cancelled → status: fail with reason: cancelled
#   - pull_request runs (empty branch) correlated by head SHA (#103/#140)
#   - no-workflow stderr distinguishing "no runs" from "none correlate"
#   - pre-check path (completed run already present) catches a failed job
#
# There is no jobs-REST or log-scan fallback any more: `gt run view` returns
# the jobs in the same call, so the old "jobs API unavailable, log-grep finds
# the failure" cases no longer have anything to exercise and were dropped.
# ===========================================================================

echo "── run watch: Gitea outcomes ──"

# The branch head SHA `git rev-parse` yields for test-branch, and SHAs for runs.
BRANCH_SHA="abcdef1234567890abcdef1234567890abcdef12"
OTHER_SHA="1111111111111111111111111111111111111111"

# Switch the git mock to a Gitea-style remote so detect_platform takes the
# gitea branch (also installs the default gt login stub, overwritten below).
# rev-parse resolves the branch head for the head-SHA fallback.
write_mock_git "$MOCK_DIR" "https://gitea.example.com/owner/repo.git" \
  "  \"rev-parse test-branch\"|\"rev-parse origin/test-branch\") echo \"$BRANCH_SHA\" ;;"

# Fixture-driven gt mock. Tests write $GT_FIX/runs.json (the `run list` array,
# filtered by --branch / --commit like the server does: an exact branch match,
# so pull_request runs with branch "" never match) and $GT_FIX/view-<id>.json
# (the `run view` object, jobs included). Unknown calls exit 1.
export GT_FIX="$MOCK_DIR/gt-fixtures"
mkdir -p "$GT_FIX"
cat >"$MOCK_DIR/gt" <<'GT_MOCK'
#!/usr/bin/env bash
case "$1 $2" in
  "auth status") echo '[{"host":"https://gitea.example.com"}]'; exit 0 ;;
  "run list")
    branch=""; commit=""
    args=("$@")
    for ((i = 0; i < ${#args[@]}; i++)); do
      case "${args[i]}" in
        --branch) branch="${args[i+1]}" ;;
        --commit) commit="${args[i+1]}" ;;
      esac
    done
    jq -c --arg b "$branch" --arg c "$commit" \
      '[.[] | select(($b == "" or .branch == $b) and ($c == "" or .commit == $c))]' \
      "$GT_FIX/runs.json"
    exit 0
    ;;
  "run view") cat "$GT_FIX/view-$3.json"; exit 0 ;;
  "run logs") echo "log output"; exit 0 ;;
esac
echo "unexpected gt call: $*" >&2
exit 1
GT_MOCK
chmod +x "$MOCK_DIR/gt"

# gitea_add_run <id> <status> <conclusion|""> <branch> <sha> <event> <jobs-json>
# Appends one run to runs.json and writes its view-<id>.json. conclusion ""
# becomes JSON null.
gitea_add_run() {
  local id="$1" status="$2" concl="$3" branch="$4" sha="$5" event="$6" jobs="$7"
  local url="https://gitea.example.com/owner/repo/actions/runs/$id"
  [[ -f "$GT_FIX/runs.json" ]] || echo '[]' >"$GT_FIX/runs.json"
  local tmp
  tmp=$(jq -c --argjson id "$id" --arg s "$status" --arg c "$concl" --arg b "$branch" \
    --arg sha "$sha" --arg e "$event" --arg u "$url" \
    '. + [{id: $id, status: $s, conclusion: (if $c == "" then null else $c end), workflow: "ci.yml", branch: $b, commit: $sha, event: $e, created_at: "2024-01-01T00:00:00Z", started_at: "2024-01-01T00:00:00Z", url: $u}]' \
    "$GT_FIX/runs.json")
  echo "$tmp" >"$GT_FIX/runs.json"
  jq -nc --argjson id "$id" --arg s "$status" --arg c "$concl" --arg b "$branch" \
    --arg e "$event" --arg u "$url" --argjson jobs "$jobs" \
    '{id: $id, status: $s, conclusion: (if $c == "" then null else $c end), workflow: "ci.yml", branch: $b, event: $e, created_at: "2024-01-01T00:00:00Z", started_at: "2024-01-01T00:00:00Z", url: $u, jobs: $jobs}' \
    >"$GT_FIX/view-$id.json"
}

gitea_reset_runs() { rm -f "$GT_FIX"/*.json; echo '[]' >"$GT_FIX/runs.json"; }

# job_json <id> <name> <status> <conclusion>
job_json() {
  jq -nc --argjson id "$1" --arg n "$2" --arg s "$3" --arg c "$4" \
    '{id: $id, name: $n, status: $s, conclusion: (if $c == "" then null else $c end), steps: [{name: "step", status: $s, conclusion: (if $c == "" then null else $c end), number: 1}]}'
}

# Run a watch invocation against the gitea mocks. Mirrors run_test but
# leaves the gh mock alone (it is unused on the gitea path; the wrapper
# does not invoke gh when PLATFORM == "gitea").
gitea_run_test() {
  local expected_status="$1" expected_exit="$2" label="$3"

  if [[ -n "$FILTER" ]] && ! grep -qi "$FILTER" <<<"$label"; then
    ((SKIP++)) || true
    return 0
  fi

  local output exit_code
  exit_code=0
  output=$(PATH="$MOCK_DIR:$PATH" bash "$GIT_WAIT" run watch \
    --branch "test-branch" --initial-delay 0 --timeout 3 --interval 1 --no-run-timeout 2 2>/dev/null) || exit_code=$?

  local got_status
  got_status=$(echo "$output" | grep '^status:' | head -1 | sed 's/^status: *//')

  if [[ "$got_status" == "$expected_status" && "$exit_code" == "$expected_exit" ]]; then
    printf "  \033[32m✓\033[0m %s\n" "$label"
    ((PASS++)) || true
  else
    printf "  \033[31m✗\033[0m %s  (expected status=%s exit=%s, got status=%s exit=%s)\n" \
      "$label" "$expected_status" "$expected_exit" "$got_status" "$exit_code"
    ((FAIL++)) || true
  fi
}

# ---------------------------------------------------------------------------
# Test: top-level success, all jobs success → status: pass (sanity baseline)
# ---------------------------------------------------------------------------

gitea_reset_runs
gitea_add_run 900 completed success test-branch "$BRANCH_SHA" push \
  "[$(job_json 1 build completed success)]"

gitea_run_test "pass" "0" "[gitea] all jobs success → status: pass"

# ---------------------------------------------------------------------------
# Test: #87 repro — top-level success, one job failure → status: fail
# ---------------------------------------------------------------------------

# Gitea bug: the run-level conclusion reads success even though a job failed.
gitea_reset_runs
gitea_add_run 879 completed success test-branch "$BRANCH_SHA" push \
  "[$(job_json 2 lint completed failure),$(job_json 3 merge completed skipped)]"

gitea_run_test "fail" "0" "[gitea] #87 — run success masks job failure → status: fail"

# Verify the failed_jobs field names the failed job
output=$(PATH="$MOCK_DIR:$PATH" bash "$GIT_WAIT" run watch \
  --branch "test-branch" --initial-delay 0 --timeout 3 --interval 1 --no-run-timeout 2 2>/dev/null) || true
got_failed=$(echo "$output" | grep '^failed_jobs:' | sed 's/^failed_jobs: *//')
if [[ "$got_failed" == "lint" ]]; then
  printf "  \033[32m✓\033[0m %s\n" "[gitea] #87 — failed_jobs includes 'lint'"
  ((PASS++)) || true
else
  printf "  \033[31m✗\033[0m %s  (got: '%s')\n" "[gitea] #87 — failed_jobs includes 'lint'" "$got_failed"
  ((FAIL++)) || true
fi

# ---------------------------------------------------------------------------
# Test: top-level failure → status: fail
# ---------------------------------------------------------------------------

gitea_reset_runs
gitea_add_run 880 completed failure test-branch "$BRANCH_SHA" push \
  "[$(job_json 4 build completed failure)]"

gitea_run_test "fail" "0" "[gitea] top-level failure → status: fail"

# ---------------------------------------------------------------------------
# Test: cancelled → status: fail with reason: cancelled
# ---------------------------------------------------------------------------

gitea_reset_runs
gitea_add_run 881 completed cancelled test-branch "$BRANCH_SHA" push '[]'

gitea_run_test "fail" "0" "[gitea] cancelled run → status: fail"

output=$(PATH="$MOCK_DIR:$PATH" bash "$GIT_WAIT" run watch \
  --branch "test-branch" --initial-delay 0 --timeout 3 --interval 1 --no-run-timeout 2 2>/dev/null) || true
got_reason=$(echo "$output" | grep '^reason:' | sed 's/^reason: *//')
if [[ "$got_reason" == "cancelled" ]]; then
  printf "  \033[32m✓\033[0m %s\n" "[gitea] cancelled → reason: cancelled"
  ((PASS++)) || true
else
  printf "  \033[31m✗\033[0m %s  (got: '%s')\n" "[gitea] cancelled → reason: cancelled" "$got_reason"
  ((FAIL++)) || true
fi

# ---------------------------------------------------------------------------
# Test (#103/#140): pull_request run with empty branch correlates to the
# branch head by commit SHA and run watch reports success. Repro: Gitea
# leaves `branch: ""` on pull_request events, so `gt run list --branch`
# matches nothing; the watcher falls back to head-SHA correlation.
# ---------------------------------------------------------------------------

gitea_reset_runs
gitea_add_run 920 completed success "" "$BRANCH_SHA" pull_request \
  "[$(job_json 11 build completed success)]"

gitea_run_test "pass" "0" "[gitea] #103 — pull_request run (empty branch) correlates via head SHA → status: pass"

# ---------------------------------------------------------------------------
# Test (#103): the head-SHA fallback filters client-side. `run list` is no
# longer a public subcommand, so this is exercised through `run watch`: the
# mock returns two PR runs with the NON-matching run listed FIRST and given a
# DIFFERENT conclusion than the matching one, so a broken (or absent) SHA
# filter would report the wrong outcome — either the wrong status (failure
# instead of success) or the wrong url — instead of just happening to work by
# array-order luck.
# ---------------------------------------------------------------------------

gitea_reset_runs
gitea_add_run 1002 completed failure "" "$OTHER_SHA" pull_request \
  "[$(job_json 1 build completed success)]"
gitea_add_run 1001 completed success "" "$BRANCH_SHA" pull_request \
  "[$(job_json 1 build completed success)]"

exit_code=0
output=$(PATH="$MOCK_DIR:$PATH" bash "$GIT_WAIT" run watch \
  --branch "test-branch" --initial-delay 0 --timeout 3 --interval 1 --no-run-timeout 2 2>/dev/null) || exit_code=$?
got_status=$(echo "$output" | grep '^status:' | head -1 | sed 's/^status: *//')
got_url=$(echo "$output" | grep '^url:' | sed 's/^url: *//')
if [[ "$exit_code" == "0" && "$got_status" == "pass" && "$got_url" == *"/runs/1001" ]]; then
  printf "  \033[32m✓\033[0m %s\n" "[gitea] #103 — SHA filter picks the matching run, not array order"
  ((PASS++)) || true
else
  printf "  \033[31m✗\033[0m %s  (exit=%s status=%s url=%s)\n" \
    "[gitea] #103 — SHA filter picks the matching run, not array order" "$exit_code" "$got_status" "$got_url"
  ((FAIL++)) || true
fi

# ---------------------------------------------------------------------------
# Test (#103): no-workflow stderr distinguishes "no runs" from "runs exist
# but none correlate to branch". This is defense in depth — the
# head-SHA correlation above should keep this branch from firing in
# normal operation.
# ---------------------------------------------------------------------------

# Case A: no runs at all → stderr says "No CI workflow found".
gitea_reset_runs

exit_code=0
stderr_out=$(PATH="$MOCK_DIR:$PATH" bash "$GIT_WAIT" run watch \
  --branch test-branch --initial-delay 0 --timeout 10 --interval 1 --no-run-timeout 2 2>&1 >/dev/null) || exit_code=$?
if [[ "$exit_code" == "3" ]] && grep -q "No CI workflow found" <<<"$stderr_out"; then
  printf "  \033[32m✓\033[0m %s\n" "[gitea] #103 — no runs → stderr says 'No CI workflow found'"
  ((PASS++)) || true
else
  printf "  \033[31m✗\033[0m %s  (exit=%s stderr=%s)\n" \
    "[gitea] #103 — no runs → stderr says 'No CI workflow found'" "$exit_code" "$stderr_out"
  ((FAIL++)) || true
fi

# Case B: runs exist but none match branch → stderr says "none correlate".
gitea_reset_runs
gitea_add_run 2001 completed success "" "$OTHER_SHA" pull_request \
  "[$(job_json 1 build completed success)]"

exit_code=0
stderr_out=$(PATH="$MOCK_DIR:$PATH" bash "$GIT_WAIT" run watch \
  --branch test-branch --initial-delay 0 --timeout 10 --interval 1 --no-run-timeout 2 2>&1 >/dev/null) || exit_code=$?
if [[ "$exit_code" == "3" ]] && grep -q "none correlate to branch" <<<"$stderr_out"; then
  printf "  \033[32m✓\033[0m %s\n" "[gitea] #103 — runs exist but none match → stderr says 'none correlate'"
  ((PASS++)) || true
else
  printf "  \033[31m✗\033[0m %s  (exit=%s stderr=%s)\n" \
    "[gitea] #103 — runs exist but none match → stderr says 'none correlate'" "$exit_code" "$stderr_out"
  ((FAIL++)) || true
fi

# ---------------------------------------------------------------------------
# Test: pre-check path — completed run with failed job present before loop
# ---------------------------------------------------------------------------

gitea_reset_runs
gitea_add_run 884 completed success test-branch "$BRANCH_SHA" push \
  "[$(job_json 8 lint completed failure)]"

# initial-delay 60 forces use of the pre-check path: if it doesn't catch the
# failed job, the test would hang on the initial sleep.
exit_code=0
output=$(PATH="$MOCK_DIR:$PATH" bash "$GIT_WAIT" run watch \
  --branch "test-branch" --initial-delay 60 --timeout 3 --interval 1 2>/dev/null) || exit_code=$?
got_status=$(echo "$output" | grep '^status:' | head -1 | sed 's/^status: *//')
got_duration=$(echo "$output" | grep '^duration:' | sed 's/^duration: *//')
if [[ "$got_status" == "fail" && "$exit_code" == "0" && "$got_duration" == "0s" ]]; then
  printf "  \033[32m✓\033[0m %s\n" "[gitea] pre-check catches failed job → instant exit"
  ((PASS++)) || true
else
  printf "  \033[31m✗\033[0m %s  (status=%s exit=%s duration=%s)\n" \
    "[gitea] pre-check catches failed job → instant exit" "$got_status" "$exit_code" "$got_duration"
  ((FAIL++)) || true
fi

# The new tests below are GitHub-path tests; the Gitea section above left a
# Gitea mock in place.
# Drop the Gitea gt mock; write_mock_git re-creates the default gt login stub.
rm -f "$MOCK_DIR/gt"
write_mock_git "$MOCK_DIR" "https://github.com/test/repo.git"

# Heartbeat: a pending PR check emits a stderr alert naming the pending job,
# and stdout stays clean key:value output.
write_mock_gh <<'EOF2'
case "$1:$2" in
  pr:view)
    if [[ "$*" == *"number,url"* ]]; then
      echo '{"number":56,"url":"https://github.com/test/repo/pull/56"}'
    else
      echo '{"state":"OPEN","url":"https://github.com/test/repo/pull/56","statusCheckRollup":[{"__typename":"CheckRun","name":"integration-vm","status":"IN_PROGRESS","conclusion":null}]}'
    fi
    ;;
esac
EOF2

exit_code=0
hb_err="$MOCK_DIR/hb-err"
output=$(PATH="$MOCK_DIR:$PATH" bash "$GIT_WAIT" run watch \
  --branch "test-branch" --initial-delay 0 --timeout 3 --interval 1 --alert-interval 1 2>"$hb_err") || exit_code=$?
if [[ "$exit_code" == "2" ]] && grep -q "still running after .*checks pending: integration-vm" "$hb_err" &&
  ! grep -q "still running" <<<"$output"; then
  printf "  \033[32m✓\033[0m %s\n" "pending PR checks → stderr heartbeat names the job, stdout clean"
  ((PASS++)) || true
else
  printf "  \033[31m✗\033[0m %s  (exit=%s)\n" "pending PR checks → stderr heartbeat" "$exit_code"
  ((FAIL++)) || true
fi

# no-workflow waits (and says so on stderr) for --no-run-timeout, not 2*interval.
write_mock_gh <<'EOF2'
case "$1:$2" in
  pr:view) exit 1 ;;
  run:list) echo '[]' ;;
esac
EOF2

exit_code=0
output=$(PATH="$MOCK_DIR:$PATH" bash "$GIT_WAIT" run watch \
  --branch "test-branch" --initial-delay 0 --interval 1 --no-run-timeout 4 2>"$hb_err") || exit_code=$?
waits=$(grep -c "no runs yet for 'test-branch', still waiting" "$hb_err" || true)
if [[ "$exit_code" == "3" && "$waits" -ge 3 ]] && grep -q "^status: no-workflow" <<<"$output"; then
  printf "  \033[32m✓\033[0m %s\n" "--no-run-timeout 4 → waits ${waits} polls with stderr alerts before no-workflow"
  ((PASS++)) || true
else
  printf "  \033[31m✗\033[0m %s  (exit=%s waits=%s)\n" "--no-run-timeout window honoured" "$exit_code" "$waits"
  ((FAIL++)) || true
fi

# Restore the GitHub git mock so any future tests added below still see github.
rm -f "$MOCK_DIR/gt"
write_mock_git "$MOCK_DIR" "https://github.com/test/repo.git"

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------

echo ""
echo "Total: $((PASS + FAIL))  PASS: $PASS  FAIL: $FAIL  SKIP: $SKIP"
[[ "$FAIL" -eq 0 ]] || exit 1

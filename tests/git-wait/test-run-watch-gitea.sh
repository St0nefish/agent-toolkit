#!/usr/bin/env bash
# test-run-watch-gitea.sh — Test harness for git-wait `run watch` head-SHA
# fallback on the Gitea path.
#
# Regression test for #140: Gitea leaves head_branch/branch empty on
# pull_request-triggered runs, so `run list --branch` correlates nothing and
# `run watch` times out into status:no-workflow even when CI ran and passed.
# The fix resolves the branch head SHA up front and falls back to head_sha
# correlation when the branch-filtered lookup is empty.
#
# The tests exercise the pre-check fallback (terminal-state-before-sleep) so no
# real waiting is needed. Uses mock git/gt via PATH injection.
#
# Usage: bash tests/git-wait/test-run-watch-gitea.sh [filter]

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

# The branch head SHA the watcher resolves via `git rev-parse`, and the SHA the
# (empty-branch) Gitea run reports as its commit. They share a 12-char prefix.
BRANCH_SHA="abcdef1234567890abcdef1234567890abcdef12"
RUN_SHA="abcdef1234567890ffffffffffffffffffffffff" # same first 12 chars

pass() {
  printf "  \033[32m✓\033[0m %s\n" "$1"
  ((PASS++)) || true
}

fail() {
  printf "  \033[31m✗\033[0m %s  (%s)\n" "$1" "$2"
  ((FAIL++)) || true
}

skip_filter() {
  [[ -n "$FILTER" ]] && ! echo "$1" | grep -qi "$FILTER"
}

# ---------------------------------------------------------------------------
# Mock builders
# ---------------------------------------------------------------------------

# Mock git: Gitea remote + a configurable rev-parse SHA for the branch.
write_git_mock() {
  local sha="$1"
  write_mock_git "$MOCK_DIR" "https://git.stonefish.tech/owner/repo.git" \
    "  \"rev-parse feature-widget\"|\"rev-parse origin/feature-widget\") echo \"$sha\" ;;"
}

# Mock gt:
#  - auth status               -> gitea platform detection
#  - run list                  -> one pull_request run with EMPTY branch but a
#                                 populated commit ($RUN_SHA), conclusion success;
#                                 --branch yields nothing (branch is empty, like
#                                 the real server) and --commit filters exactly
#  - run view <id>             -> run detail with one successful job
#  - run logs <id> [--failed]  -> plain text log
write_gt_mock() {
  cat >"$MOCK_DIR/gt" <<EOF2
#!/usr/bin/env bash
case "\$1 \$2" in
  "auth status") echo '[{"host":"https://git.stonefish.tech"}]'; exit 0 ;;
  "run list")
    branch=""; commit=""
    args=("\$@")
    for ((i = 0; i < \${#args[@]}; i++)); do
      case "\${args[i]}" in
        --branch) branch="\${args[i+1]}" ;;
        --commit) commit="\${args[i+1]}" ;;
      esac
    done
    # pull_request runs carry an empty branch, so a --branch filter matches none.
    [[ -n "\$branch" ]] && { echo '[]'; exit 0; }
    [[ -n "\$commit" && "\$commit" != "$RUN_SHA" ]] && { echo '[]'; exit 0; }
    cat <<'JSON'
[
  {
    "id": 1075, "status": "completed", "conclusion": "success",
    "workflow": "CI", "branch": "", "commit": "$RUN_SHA",
    "event": "pull_request", "created_at": "2026-06-01T12:00:00Z",
    "started_at": "2026-06-01T12:00:00Z",
    "url": "https://git.stonefish.tech/owner/repo/actions/runs/1075"
  }
]
JSON
    exit 0
    ;;
  "run view")
    cat <<'JSON'
{
  "id": 1075, "status": "completed", "conclusion": "success",
  "workflow": "CI", "branch": "", "event": "pull_request",
  "created_at": "2026-06-01T12:00:00Z", "started_at": "2026-06-01T12:00:00Z",
  "url": "https://git.stonefish.tech/owner/repo/actions/runs/1075",
  "jobs": [
    {"id": 1, "name": "build", "status": "completed", "conclusion": "success",
     "steps": [{"name": "checkout", "status": "completed", "conclusion": "success", "number": 1}]}
  ]
}
JSON
    exit 0
    ;;
  "run logs") echo "build: all steps ok"; exit 0 ;;
esac
echo "unexpected gt call: \$*" >&2
exit 1
EOF2
  chmod +x "$MOCK_DIR/gt"
}


# ---------------------------------------------------------------------------
# Test: empty-branch run is correlated by head_sha → status: pass
# ---------------------------------------------------------------------------

echo "── run watch: Gitea head-SHA fallback (#140) ──"

label="run watch correlates empty-branch run via head_sha → pass"
if ! skip_filter "$label"; then
  write_git_mock "$BRANCH_SHA"
  write_gt_mock

  exit_code=0
  output=$(PATH="$MOCK_DIR:$PATH" bash "$GIT_WAIT" run watch --branch feature-widget \
    --initial-delay 0 --interval 0 --no-run-timeout 0 2>"$MOCK_DIR/stderr") || exit_code=$?
  stderr=$(cat "$MOCK_DIR/stderr")

  if [[ "$exit_code" == "0" ]] && echo "$output" | grep -q "^status: pass"; then
    pass "$label"
  else
    fail "$label" "exit=$exit_code output=$output stderr=$stderr"
  fi
fi

# ---------------------------------------------------------------------------
# Test: SHA mismatch → fallback finds nothing → no-workflow (scoped, not blanket)
# ---------------------------------------------------------------------------

label="run watch: SHA mismatch does not blanket-match → no-workflow"
if ! skip_filter "$label"; then
  write_git_mock "0000000000000000000000000000000000000000" # different prefix
  write_gt_mock

  exit_code=0
  output=$(PATH="$MOCK_DIR:$PATH" bash "$GIT_WAIT" run watch --branch feature-widget \
    --initial-delay 0 --interval 0 --no-run-timeout 0 2>"$MOCK_DIR/stderr") || exit_code=$?
  stderr=$(cat "$MOCK_DIR/stderr")

  if [[ "$exit_code" == "3" ]] && echo "$output" | grep -q "^status: no-workflow"; then
    pass "$label"
  else
    fail "$label" "exit=$exit_code output=$output stderr=$stderr"
  fi
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------

echo ""
echo "Total: $((PASS + FAIL))  PASS: $PASS  FAIL: $FAIL  SKIP: $SKIP"
[[ "$FAIL" -eq 0 ]] || exit 1

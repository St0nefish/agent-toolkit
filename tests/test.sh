#!/usr/bin/env bash
# Auto-discovery test runner — finds and runs all test-*.sh scripts under tests/*/.
# Reports per-suite results with pass/fail counts.
#
# Suites run concurrently (TEST_JOBS, default: the effective CPU count; 1 runs
# them one at a time). Each suite's output is buffered and printed in discovery
# order, so the log reads the same as a serial run.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/jobs.sh
source "$SCRIPT_DIR/lib/jobs.sh"

JOBS=${TEST_JOBS:-$(default_jobs)}
((JOBS >= 1)) || JOBS=1

OUTDIR=$(mktemp -d)
trap 'rm -rf "$OUTDIR"' EXIT

scripts=()
for script in "$SCRIPT_DIR"/*/test-*.sh; do
  [[ -f "$script" ]] || continue
  scripts+=("$script")
done

# run_one INDEX SCRIPT [ARGS...] — run a suite, buffering output and exit code.
run_one() {
  local idx="$1" script="$2"
  shift 2
  local rc=0
  bash "$script" "$@" >"$OUTDIR/$idx.out" 2>&1 || rc=$?
  echo "$rc" >"$OUTDIR/$idx.rc"
}

# Start the longest-known suites first so they overlap the rest. Order here is
# only a scheduling hint; output is always printed in discovery order.
order=("${!scripts[@]}")
heavy=()
rest=()
for i in "${order[@]}"; do
  case "${scripts[$i]}" in
    */permission-manager/test-gate.sh) heavy+=("$i") ;;
    *) rest+=("$i") ;;
  esac
done
for i in ${heavy[@]+"${heavy[@]}"} ${rest[@]+"${rest[@]}"}; do
  while (($(jobs -rp | wc -l) >= JOBS)); do wait -n || true; done
  run_one "$i" "${scripts[$i]}" "$@" &
done
wait

SUITES=0
SUITE_FAILURES=0
for i in "${!scripts[@]}"; do
  script="${scripts[$i]}"
  suite=$(basename "$(dirname "$script")")
  name=$(basename "$script" .sh)
  SUITES=$((SUITES + 1))

  echo "=== $suite/$name ==="
  cat "$OUTDIR/$i.out"
  # No .rc file means the suite never finished (killed): report it, don't abort.
  if [[ -f "$OUTDIR/$i.rc" ]]; then exit_code=$(<"$OUTDIR/$i.rc"); else exit_code=137; fi

  if [[ $exit_code -ne 0 ]]; then
    SUITE_FAILURES=$((SUITE_FAILURES + 1))
    echo "  SUITE FAILED (exit $exit_code)"
  fi
  echo ""
done

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "Ran $SUITES suite(s), $SUITE_FAILURES failed"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

exit "$SUITE_FAILURES"

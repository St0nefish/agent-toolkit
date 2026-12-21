#!/usr/bin/env bash
# validate-all.sh — run every check CI runs, in one command.
#
# This is the single source of truth for "what CI will check". AGENTS.md points
# here rather than listing the commands, so the docs cannot drift out of sync
# with the workflow the way `rumdl .` did (it was never a valid invocation, so
# the documented markdown lint silently never ran).
#
# Each check is also a CI job in .github/workflows/ci.yml, which runs them in
# parallel for per-job status. Keep the two lists in step: if you add a job
# there, add it here.
#
# The checks are independent, so they run concurrently (VALIDATE_JOBS, default:
# the effective CPU count; 1 runs them one at a time). Each check's output is
# buffered and printed in the order the checks are listed, followed by the
# summary, so the log reads the same as a serial run.
#
# Usage: bash .github/scripts/validate-all.sh

set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.."

# shellcheck source=tests/lib/jobs.sh
source tests/lib/jobs.sh
JOBS=${VALIDATE_JOBS:-$(default_jobs)}
((JOBS >= 1)) || JOBS=1

OUTDIR=$(mktemp -d)
trap 'rm -rf "$OUTDIR"' EXIT

declare -a names=()

# run_check NAME COMMAND... — register a check; it starts when a slot is free.
run_check() {
	local name="$1"
	shift
	local idx=${#names[@]}
	names+=("$name")
	while (($(jobs -rp | wc -l) >= JOBS)); do wait -n || true; done
	(
		"$@" >"$OUTDIR/$idx.out" 2>&1
		echo $? >"$OUTDIR/$idx.rc"
	) &
}

# The slowest check (plugin tests) goes first so it overlaps the rest.
run_check "plugin tests" bash test.sh
run_check "ci parity" bash .github/scripts/check-ci-parity.sh
run_check "plugin structure" bash .github/scripts/validate-plugins.sh
run_check "opencode structure" bash .github/scripts/validate-opencode.sh
run_check "frontmatter" bash .github/scripts/validate-frontmatter.sh
run_check "markdown lint" rumdl check .
run_check "shell lint" bash .github/scripts/lint-shell.sh

# Not a pass/fail check (it only warns), so it is not a run_check and has no CI
# job; the note is repeated after the summary so it is not lost in the output.
rumdl_note=$(bash .github/scripts/check-rumdl-version.sh 2>&1) || true

wait

# Print in registration order, whatever order the checks finished in.
declare -a results=()
failed=0
for i in "${!names[@]}"; do
	name="${names[$i]}"
	echo "==============================="
	echo "=== $name"
	echo "==============================="
	if [[ "$name" == "markdown lint" ]]; then
		echo "$rumdl_note"
		echo ""
	fi
	cat "$OUTDIR/$i.out"
	# No .rc file means the check never finished (killed): that is a failure.
	if [[ -f "$OUTDIR/$i.rc" && "$(<"$OUTDIR/$i.rc")" == 0 ]]; then
		results[i]="PASS"
	else
		results[i]="FAIL"
		failed=1
	fi
	echo ""
done

echo "==============================="
echo "=== Summary"
echo "==============================="
for i in "${!names[@]}"; do
	printf "  %-20s [%s]\n" "${names[$i]}" "${results[$i]}"
done
echo ""

if [[ "$rumdl_note" == WARNING* ]]; then
	echo "$rumdl_note"
	echo ""
fi

if [[ $failed -eq 0 ]]; then
	echo "All checks passed."
else
	echo "Some checks failed."
fi

exit "$failed"

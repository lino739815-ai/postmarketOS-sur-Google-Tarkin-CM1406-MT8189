# shellcheck shell=bash
# Minimal test harness shared by tests/*.sh. No dependency beyond bash and coreutils.

TESTS_RUN=0
TESTS_FAILED=0
TESTS_SKIPPED=0
FAILED_NAMES=()

t_begin() { TESTS_RUN=$((TESTS_RUN + 1)); printf '  %-58s' "$1"; }

t_ok() {
	printf 'ok\n'
}

t_fail() {
	printf 'FAILED\n'
	TESTS_FAILED=$((TESTS_FAILED + 1))
	FAILED_NAMES+=("$CURRENT_TEST")
	[[ -n "${1:-}" ]] && printf '      %s\n' "$1"
	return 0
}

t_skip() {
	printf 'skipped (%s)\n' "${1:-no reason}"
	TESTS_SKIPPED=$((TESTS_SKIPPED + 1))
}

# t_run "name" function : the function returns 0 (ok) or non-zero with a message
t_run() {
	CURRENT_TEST="$1"
	t_begin "$1"
	shift
	local out rc
	out="$("$@" 2>&1)"
	rc=$?
	# 77 means "this machine cannot host the test", which is reported as a
	# skip rather than as a pass (a pass would be a lie) or a failure.
	if (( rc == 77 )); then
		# the reason travels in the captured output, because a variable set in
		# a command substitution cannot reach this shell
		t_skip "$(printf '%s' "${out:-not applicable on this machine}" | tr '\n' ' ' | sed 's/  *$//')"
	elif (( rc == 0 )); then
		t_ok
	else
		t_fail "${out//$'\n'/ | }"
	fi
	return 0
}

t_summary() {
	echo
	echo "== $TESTS_RUN test(s): $((TESTS_RUN - TESTS_FAILED - TESTS_SKIPPED)) passed," \
	     "$TESTS_FAILED failed, $TESTS_SKIPPED skipped"
	if (( TESTS_FAILED )); then
		printf '   failed: %s\n' "${FAILED_NAMES[*]}"
		return 1
	fi
	return 0
}

# assert helpers usable inside a test function
assert_eq() {  # expected actual message
	[[ "$1" == "$2" ]] || { echo "expected [$1], got [$2]"; return 1; }
}
assert_ok() {  # message command...
	local msg="$1"; shift
	"$@" >/dev/null 2>&1 || { echo "$msg"; return 1; }
}
assert_grep() {  # pattern file message
	grep -q -- "$1" "$2" || { echo "$3 (pattern '$1' not in $2)"; return 1; }
}

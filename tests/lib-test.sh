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

# ------------------------------------------------------------ upstream fetch --
#
# Fetching a file from api.github.com is the only thing most suites do that can
# depend on the machine rather than on the repository, and it has gone wrong in
# three separate ways here:
#
#   * `curl -sf` reports a 404 and a 403 (rate limit) as the same exit 22;
#   * `curl -o` without -f writes the error page into the destination, so
#     `git apply` fails on a JSON 403 body and the failure looks like a patch
#     break;
#   * six --max-time 25 requests can outlast a CI job's timeout.
#
# t_fetch() exists so no suite has to remember any of that. It writes the body
# to $2 and returns:
#   0   200, body written
#   1   404/410: the file really is not there (a fact the test should assert)
#   77  401/403/429/5xx/transport: could not look (a skip, never a failure)
#
# Callers pass the ref, e.g. t_fetch sound/soc/codecs/rt5645.c "$f" v6.19.
UPSTREAM_CONTENTS="${UPSTREAM_CONTENTS:-https://api.github.com/repos/torvalds/linux/contents}"

t_fetch() {  # $1 = repo path, $2 = output file, $3 = ref (default master)
	local path="$1" out="$2" ref="${3:-master}" rc code
	command -v curl >/dev/null 2>&1 || { echo "no curl on this machine"; return 77; }
	rc=0
	# No -f: the body must survive a 4xx so the caller is not handed an empty
	# file, and so this function can tell a throttle from an absence.
	code=$(curl -s --max-time 20 --connect-timeout 5 \
		-H 'Accept: application/vnd.github.raw' -o "$out" -w '%{http_code}' \
		"$UPSTREAM_CONTENTS/$path?ref=$ref" 2>/dev/null) || rc=$?
	if (( rc != 0 )); then
		echo "cannot reach api.github.com (curl $rc) -- cannot verify upstream"
		rm -f "$out"
		return 77
	fi
	case "$code" in
		200) return 0 ;;
		404|410)
			echo "$path is not in $ref"
			rm -f "$out"
			return 1 ;;
		*)
			echo "github answered $code for $path -- cannot verify upstream"
			rm -f "$out"
			return 77 ;;
	esac
}

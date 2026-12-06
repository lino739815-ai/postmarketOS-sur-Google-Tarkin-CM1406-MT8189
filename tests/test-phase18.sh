#!/bin/bash
# test-phase18.sh - the phase 18 runtime tools, offline.
#
# The rule for this suite: it proves the tools REPORT the truth in each
# situation, including situations this machine cannot enter (a CM1406 with a
# Mali GPU). It never claims a hardware result. Where the only way to produce an
# answer needs real hardware, the test reports 77 (skipped) with the reason.
#
# Fixtures are used where a fake is honest: a device node, a library file, a
# JSON blob. Where a fake would be a lie -- "hardware decoded a frame" -- the
# test does not exist at all.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=tests/lib-test.sh
. "$HERE/lib-test.sh"

GPU_REPORT="$ROOT/rootfs/usr/local/bin/tarkin-gpu-report"
GPU_TEST="$ROOT/scripts/device/test-gpu-runtime.sh"
VID_TEST="$ROOT/scripts/device/test-video-runtime.sh"
COLLECT="$ROOT/scripts/device/collect-phase18-report.sh"
AUDIT="$ROOT/docs/PHASE18-AUDIT.md"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# A vendor prefix that looks installed, with a probe that emits a chosen JSON.
# The probe is a script here, not the real binary: what is under test is the
# *consumer* of the probe, and the real probe's own behaviour is tested by
# building it, in the compiler test below.
fake_prefix() {
	local d="$TMP/prefix" exit_code="$1" json="$2"
	mkdir -p "$d/bin" "$d/mali" "$d/lib"
	: >"$d/mali/libmali.so.0.54.1"
	: >"$d/lib/tarkin-egl-shim.so"
	# <<-EOF (with the dash) so the terminator may be indented: a bare <<EOF
	# with an indented EOF is never terminated, and bash then reads the rest of
	# the file as heredoc body -- which is exactly the syntax error this caused.
	# The JSON is written by the heredoc itself, unquoted at the printf level:
	# wrapping it in another pair of quotes inside the heredoc made the fake
	# probe emit a JSON object with its quotes stripped, which the report tool
	# then read as "no steps" -- a fixture bug that looked like a tool bug.
	cat >"$d/bin/tarkin-gpu-probe" <<-EOF
		#!/bin/sh
		cat <<-JSON
		$json
		JSON
		exit $exit_code
	EOF
	chmod +x "$d/bin/tarkin-gpu-probe"
	printf '%s\n' "$d"
}

HW_JSON='{"exit":3,"meaning":"rendered, but scanout unverified (no DRM card)","steps":[{"n":5,"name":"gles context + renderer","state":"PASS","detail":"GL_RENDERER=Mali-G57 GL_VERSION=OpenGL ES 3.2"},{"n":7,"name":"dma-buf render target","state":"SKIPPED","detail":"no DRM card node"}]}'
SW_JSON='{"exit":1,"meaning":"a step failed","steps":[{"n":5,"name":"gles context + renderer","state":"FAILED","detail":"GL_RENDERER=llvmpipe (LLVM 17) (software renderer: not the vendor stack)"},{"n":7,"name":"dma-buf render target","state":"SKIPPED","detail":"no DRM card node"}]}'

# --------------------------------------------------------------- report tool ---

test_report_distinguishes_hardware_from_software() {
	# The central claim of the whole phase: a renderer string decides, and
	# llvmpipe must never be classified as hardware.
	local p out
	p="$(fake_prefix 3 "$HW_JSON")"
	out="$(TARKIN_FAKE_KBASE=1 TARKIN_VENDOR_GPU_PREFIX="$p" sh "$GPU_REPORT" 2>&1)" || true
	printf '%s\n' "$out" | grep -q 'HARDWARE' \
		|| { echo "a Mali renderer was not classified HARDWARE"; return 1; }

	p="$(fake_prefix 1 "$SW_JSON")"
	out="$(TARKIN_FAKE_KBASE=1 TARKIN_VENDOR_GPU_PREFIX="$p" sh "$GPU_REPORT" 2>&1)" || true
	printf '%s\n' "$out" | grep -q 'SOFTWARE' \
		|| { echo "llvmpipe was not classified SOFTWARE"; return 1; }
	printf '%s\n' "$out" | grep -q 'HARDWARE' \
		&& { echo "llvmpipe was ALSO classified HARDWARE"; return 1; }
	return 0
}

test_report_is_valid_json_and_says_the_same_thing() {
	local p out
	p="$(fake_prefix 3 "$HW_JSON")"
	out="$(TARKIN_FAKE_KBASE=1 TARKIN_VENDOR_GPU_PREFIX="$p" sh "$GPU_REPORT" --json 2>/dev/null)" || true
	printf '%s' "$out" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["schema"] == "tarkin-gpu-report/1", d["schema"]
c = d["classification"]["renderer"]
assert c == "HARDWARE", "text JSON disagrees: " + c
assert d["dma_buf"]["tested"] in ("yes", "no", "not-attempted"), d["dma_buf"]
' || { echo "the JSON report is invalid or contradicts the text report"; return 1; }
	return 0
}

test_report_exit_code_carries_the_verdict() {
	# A script that ignores the text must not read "no GPU" as success.
	local p rc
	p="$(fake_prefix 3 "$HW_JSON")"
	( TARKIN_FAKE_KBASE=1 TARKIN_VENDOR_GPU_PREFIX="$p" sh "$GPU_REPORT" >/dev/null 2>&1 ); rc=$?
	[ "$rc" = 3 ] || { echo "expected 3 (scanout unverified), got $rc"; return 1; }
	p="$(fake_prefix 1 "$SW_JSON")"
	( TARKIN_FAKE_KBASE=1 TARKIN_VENDOR_GPU_PREFIX="$p" sh "$GPU_REPORT" >/dev/null 2>&1 ); rc=$?
	[ "$rc" = 1 ] || { echo "expected 1 (a step failed), got $rc"; return 1; }
	return 0
}

test_report_with_no_vendor_stack_is_not_an_error() {
	# The default state of every installation: no vendor stack. That is a
	# "nothing to test" answer (77) or "not installed" (2), never a failure.
	local rc out
	out="$(TARKIN_VENDOR_GPU_PREFIX="$TMP/none" sh "$GPU_REPORT" 2>&1)"; rc=$?
	case "$rc" in
	2|77) : ;;
	*) echo "an uninstalled vendor stack exited $rc"; return 1 ;;
	esac
	# and it must say which of the two it is
	printf '%s\n' "$out" | grep -qiE 'no KBase|not installed|no GPU path' \
		|| { echo "the report did not explain the state"; return 1; }
	return 0
}

test_report_never_fabricates_a_render_node() {
	# It reports what /dev/dri contains. On a machine with no render node the
	# report must not print one.
	local p out
	p="$(fake_prefix 3 "$HW_JSON")"
	out="$(TARKIN_FAKE_KBASE=1 TARKIN_VENDOR_GPU_PREFIX="$p" sh "$GPU_REPORT" --json 2>/dev/null)" || true
	if [ ! -e /dev/dri/renderD128 ]; then
		printf '%s' "$out" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["drm"]["render_node"] == "", "invented a render node: " + d["drm"]["render_node"]
' || return 1
	fi
	return 0
}

# ------------------------------------------------------------ device scripts ---

test_gpu_runtime_json_is_valid_and_classifies() {
	local p out
	p="$(fake_prefix 3 "$HW_JSON")"
	out="$(TARKIN_FAKE_KBASE=1 TARKIN_VENDOR_GPU_PREFIX="$p" sh "$GPU_TEST" --json 2>/dev/null)" || true
	printf '%s' "$out" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["schema"] == "tarkin-gpu-runtime/1"
for k in ("kbase", "drm", "panfrost", "vendor", "classification", "dma_buf"):
    assert k in d, "missing key: " + k
assert d["classification"] in ("HARDWARE", "SOFTWARE", "NONE", "FAILED"), d["classification"]
assert "shim" in d
' || { echo "the GPU runtime JSON is invalid or incomplete"; return 1; }
	return 0
}

test_gpu_runtime_separates_kbase_from_panfrost() {
	# The two drivers are different answers to the same question and must be
	# reported in different fields, always.
	local out
	out="$(sh "$GPU_TEST" --json 2>/dev/null)" || true
	printf '%s' "$out" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert "present" in d["kbase"], "kbase has no presence field"
assert "loaded" in d["panfrost"], "panfrost has no module field"
assert d["kbase"]["present"] in ("yes", "no")
assert d["panfrost"]["loaded"] in ("yes", "no")
' || { echo "KBase and panfrost are not reported separately"; return 1; }
	return 0
}

test_gpu_runtime_skips_rather_than_failing_without_a_gpu() {
	# On the build machine there is no Mali. The script must say 77, not 1.
	# This is the "never simulate a hardware pass" rule, enforced in reverse.
	if [ -e /dev/mali0 ]; then
		echo "this host has /dev/mali0; cannot isolate the no-GPU case"
		return 77
	fi
	local rc
	( sh "$GPU_TEST" >/dev/null 2>&1 ); rc=$?
	[ "$rc" = 77 ] || { echo "expected 77 with no KBase, got $rc"; return 1; }
	return 0
}

test_video_runtime_reports_layers_separately() {
	local out
	out="$(sh "$VID_TEST" --json 2>/dev/null)" || true
	printf '%s' "$out" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["schema"] == "tarkin-video-runtime/1"
for k in ("decoder", "scp", "vaapi", "decode", "software_fallback"):
    assert k in d, "missing key: " + k
# the driver keeps a profile list, which is a claim, so the JSON must say so
assert d["vaapi"]["profiles_are_a_claim"] is True, "profiles are not marked as a claim"
# decoding must not be claimed when it was not attempted
if d["decode"]["attempted"] == "no":
    assert d["decode"]["hardware_verified"] == "no", "claimed a decode that did not run"
' || { echo "the video JSON is invalid or overclaims"; return 1; }
	return 0
}

test_video_runtime_without_a_decoder_skips() {
	if [ -e /dev/video0 ]; then
		echo "this host has video nodes; cannot isolate the no-decoder case"
		return 77
	fi
	local rc
	( sh "$VID_TEST" >/dev/null 2>&1 ); rc=$?
	# 77 = not a CM1406, 2 = a CM1406 without a decoder node. Both are honest.
	case "$rc" in
	77|2) : ;;
	*) echo "expected 77 or 2 with no decoder, got $rc"; return 1 ;;
	esac
	return 0
}

test_video_runtime_refuses_to_call_profiles_a_decode() {
	# The wording is the safeguard: step 5 must say it is not a decode.
	# Capture first: under pipefail a non-zero exit from the script would decide
	# the pipeline's status and hide grep's answer -- the test would fail on a
	# correct report, or pass on an incorrect one, depending on which side broke.
	local out
	out="$(sh "$VID_TEST" 2>/dev/null)" || true
	printf '%s\n' "$out" | grep -qi 'NOT A DECODE' \
		|| { echo "the report does not say a profile list is not a decode"; return 1; }
	return 0
}

# ---------------------------------------------------------------- collector ---

test_collector_produces_a_readable_bundle() {
	local out="$TMP/bundle"
	sh "$COLLECT" --out "$out" >/dev/null 2>&1 || true
	[ -d "$out" ] || { echo "no bundle directory was created"; return 1; }
	local f
	for f in identity.txt kernel-view.txt gpu.txt video.txt summary.json PRIVACY.txt; do
		[ -e "$out/$f" ] || { echo "the bundle is missing $f"; return 1; }
	done
	return 0
}

test_collector_json_is_valid() {
	local out="$TMP/bundle2"
	sh "$COLLECT" --out "$out" >/dev/null 2>&1 || true
	for f in "$out"/*.json; do
		printf '%s' "$f" | grep -q json || continue
		python3 -c "import json;json.load(open('$f'))" 2>/dev/null \
			|| { echo "$(basename "$f") is not valid JSON"; return 1; }
	done
	return 0
}

test_collector_does_not_overwrite_an_earlier_bundle() {
	# Two runs must not become one report: a second run into the same path is
	# how a result gets lost.
	local out="$TMP/bundle3"
	sh "$COLLECT" --out "$out" >/dev/null 2>&1 || true
	echo "first run marker" >"$out/marker.txt"
	sh "$COLLECT" --out "$out" >/dev/null 2>&1 || true
	[ -f "$out/marker.txt" ] \
		|| { echo "the second run overwrote the first bundle"; return 1; }
	return 0
}

test_collector_leaves_no_temporary_files() {
	# Every script in this phase makes a temp dir; none may survive.
	local before after
	before="$(find /tmp -maxdepth 1 -name 'tarkin-*' -type d 2>/dev/null | wc -l)"
	sh "$GPU_TEST" >/dev/null 2>&1 || true
	sh "$VID_TEST" >/dev/null 2>&1 || true
	sh "$COLLECT" --out "$TMP/bundle4" >/dev/null 2>&1 || true
	after="$(find /tmp -maxdepth 1 -name 'tarkin-*' -type d 2>/dev/null | wc -l)"
	[ "$before" = "$after" ] \
		|| { echo "temporary directories leaked: $before -> $after"; return 1; }
	return 0
}

test_collector_does_not_touch_system_state() {
	# The hard constraint: no partition, no eMMC, no firmware, no boot flags.
	# Grep the scripts themselves, because that is checkable offline.
	local script bad=""
	for script in "$GPU_TEST" "$VID_TEST" "$COLLECT"; do
		for pat in 'sgdisk' 'dd if=' 'dd of=' 'mkfs' 'blkdiscard' 'cgpt' 'vbutil_kernel' \
		           'mount ' 'umount ' 'flashrom' 'crosid' 'futility'; do
			if grep -q "$pat" "$script" 2>/dev/null; then
				bad="$bad $(basename "$script"):$pat"
			fi
		done
	done
	[ -z "$bad" ] || { echo "a device script contains a destructive command:$bad"; return 1; }
	return 0
}

# ------------------------------------------------------------------- wiring ---

test_tools_are_in_the_installed_rootfs() {
	# The requirement is that they are available after booting from USB, which
	# means the ones users run must live in rootfs/ and be executable.
	local f rc=0
	for f in rootfs/usr/local/bin/tarkin-gpu-mali \
	         rootfs/usr/local/bin/tarkin-gpu-report \
	         rootfs/usr/local/src/tarkin-vendor-gpu/tarkin-egl-shim.c \
	         rootfs/usr/local/src/tarkin-vendor-gpu/tarkin-gpu-probe.c; do
		[ -e "$ROOT/$f" ] || { echo "missing $f"; rc=1; }
	done
	for f in rootfs/usr/local/bin/tarkin-gpu-mali rootfs/usr/local/bin/tarkin-gpu-report; do
		[ -x "$ROOT/$f" ] || { echo "$f is not executable"; rc=1; }
	done
	return $rc
}

test_nothing_experimental_runs_by_default() {
	# The vendor stack is opt-in: no init script, no profile, no session file may
	# mention it, or the "normal startup is unchanged" promise is broken.
	local hits
	hits="$(cd "$ROOT" && grep -rln 'tarkin-vendor-gpu\|tarkin-egl-shim\|tarkin-gpu-mali' \
		rootfs/etc/ install/ 2>/dev/null)"
	[ -z "$hits" ] || { echo "startup files reference the experimental stack: $hits"; return 1; }
	# and nothing may set LD_PRELOAD globally
	if grep -rn 'LD_PRELOAD' "$ROOT/rootfs/etc" 2>/dev/null | grep -qv '^Binary'; then
		echo "a system config sets LD_PRELOAD"; return 1
	fi
	return 0
}

test_removal_is_complete() {
	# `remove` must delete the prefix and only the prefix. Already tested for
	# the tool in phase 17; here the report tool must also not depend on state
	# left behind.
	local p
	p="$(fake_prefix 3 "$HW_JSON")"
	TARKIN_VENDOR_GPU_PREFIX="$p" sh "$ROOT/rootfs/usr/local/bin/tarkin-gpu-mali" remove >/dev/null 2>&1
	[ -d "$p" ] && { echo "remove left the prefix behind"; return 1; }
	return 0
}

test_audit_is_recorded() {
	[ -r "$AUDIT" ] || { echo "docs/PHASE18-AUDIT.md is missing"; return 1; }
	grep -q 'D1' "$AUDIT" || { echo "the audit does not record the exit-code defect"; return 1; }
	grep -q 'D2' "$AUDIT" || { echo "the audit does not record the link-time Mesa defect"; return 1; }
	return 0
}

test_probe_has_no_link_time_egl_dependency() {
	# The D2 fix, checked where it can be checked offline: the probe source must
	# not call EGL entry points directly, and the build must not link -lEGL.
	local src="$ROOT/rootfs/usr/local/src/tarkin-vendor-gpu/tarkin-gpu-probe.c"
	# a bare eglFoo( call (not EGL_Foo) means the linker will resolve it
	# A direct call looks like eglGetDisplay( while our table uses EGL_GetDisplay(.
	if grep -nE '[^A-Za-z_]egl(GetDisplay|Initialize|QueryString|MakeCurrent|CreateContext)[(]' "$src" >/dev/null; then
		echo "the probe calls an EGL entry point directly; it would bind Mesa"
		return 1
	fi
	if grep -q -- '-lEGL' "$ROOT/rootfs/usr/local/bin/tarkin-gpu-mali"; then
		echo "the build step links -lEGL"
		return 1
	fi
	grep -q 'dlsym' "$src" || { echo "the probe does not resolve symbols itself"; return 1; }
	return 0
}

# The only test that builds the real probe. It needs headers and a compiler, so
# it reports 77 when they are absent -- never a pass.
test_probe_compiles_without_egl_libraries() {
	local cc inc
	cc="${CC:-cc}"
	command -v "$cc" >/dev/null 2>&1 || { echo "no compiler"; return 77; }
	inc="${TARKIN_TEST_INCLUDE:-}"
	if [ -z "$inc" ]; then
		[ -r /usr/include/EGL/egl.h ] && [ -r /usr/include/libdrm/drm.h ] \
			|| { echo "no EGL/libdrm headers here"; return 77; }
	fi
	local args="-fsyntax-only -Wall -Wextra"
	# shellcheck disable=SC2086
	$cc $args ${inc:+-I$inc/EGL/..} ${inc:+-I$inc} \
		"$ROOT/rootfs/usr/local/src/tarkin-vendor-gpu/tarkin-gpu-probe.c" 2>"$TMP/cc.err"
	local rc=$?
	[ "$rc" = 0 ] || { echo "the probe does not compile: $(head -3 "$TMP/cc.err")"; return 1; }
	return 0
}

test_rootfs_copies_match_the_scripts() {
  # Three device scripts exist twice: once for a developer to run from the
  # checkout, once inside rootfs/ so they reach the stick. Two copies drift
  # unless something compares them, and the copy on the stick is the one that
  # matters because that is the only one a tester can run.
  local f rc=0
  for f in test-gpu-runtime.sh test-video-runtime.sh collect-phase18-report.sh; do
    cmp -s "$ROOT/scripts/device/$f" "$ROOT/rootfs/usr/local/libexec/tarkin/device/$f" \
      || { echo "$f differs between scripts/device and rootfs/"; rc=1; }
  done
  return $rc
}

test_device_front_door_dispatches() {
  # The commands in the physical test guide go through this wrapper, so a typo
  # in its dispatch would send the tester to the wrong test.
  local tool="$ROOT/rootfs/usr/local/bin/tarkin-device-test" out
  [ -x "$tool" ] || { echo "tarkin-device-test is missing or not executable"; return 1; }
  out="$(TARKIN_DEVICE_SCRIPT_DIR="$ROOT/rootfs/usr/local/libexec/tarkin/device" sh "$tool" gpu 2>&1)" || true
  printf '%s\n' "$out" | grep -q 'Mali kernel driver' \
    || { echo "gpu did not reach the GPU test"; return 1; }
  out="$(TARKIN_DEVICE_SCRIPT_DIR="$ROOT/rootfs/usr/local/libexec/tarkin/device" sh "$tool" video 2>&1)" || true
  printf '%s\n' "$out" | grep -q 'decoder node' \
    || { echo "video did not reach the video test"; return 1; }
  return 0
}

test_experimental_packages_are_opt_in_only() {
  # The stick must not install a compiler or a Vulkan stack unless asked.
  local m="$ROOT/packages/manifest.sh" i="$ROOT/install/install-usb.sh"
  # the build tools are in the experimental list, not in the base or mandatory one
  awk '/^TARKIN_PKGS_GPU_EXPERIMENTAL=/,/^"/' "$m" | grep -qx 'gcc' \
    || { echo "gcc is not in the experimental GPU list"; return 1; }
  awk '/^TARKIN_PKGS_BASE=/,/^"/' "$m" | grep -qx 'gcc' \
    && { echo "gcc is in the base package list"; return 1; }
  awk '/^TARKIN_PKGS_MANDATORY=/,/^"/' "$m" | grep -qx 'gcc' \
    && { echo "gcc is in the mandatory package list"; return 1; }
  # and the install path must still gate it behind a flag that defaults to 0
  grep -q 'GPU_EXPERIMENTAL="${TARKIN_GPU_EXPERIMENTAL:-0}"' "$i" \
    || { echo "the experimental GPU flag does not default to 0"; return 1; }
  # the diagnostics themselves must need no flag: they are in rootfs/ and always copied
  [ -d "$ROOT/rootfs/usr/local/libexec/tarkin/device" ] \
    || { echo "the device scripts are not in rootfs/"; return 1; }
  return 0
}

echo "== phase 18: runtime tools (offline, fixtures only)"
t_run "the report separates hardware from software"    test_report_distinguishes_hardware_from_software
t_run "the report JSON agrees with its text"           test_report_is_valid_json_and_says_the_same_thing
t_run "the report exit code carries the verdict"       test_report_exit_code_carries_the_verdict
t_run "no vendor stack is not an error"                test_report_with_no_vendor_stack_is_not_an_error
t_run "the report invents no render node"              test_report_never_fabricates_a_render_node
t_run "the GPU runtime JSON is valid"                  test_gpu_runtime_json_is_valid_and_classifies
t_run "KBase and panfrost stay separate"               test_gpu_runtime_separates_kbase_from_panfrost
t_run "no GPU is a skip, not a failure"                test_gpu_runtime_skips_rather_than_failing_without_a_gpu
t_run "the video report keeps its layers apart"        test_video_runtime_reports_layers_separately
t_run "no decoder is a skip, not a failure"            test_video_runtime_without_a_decoder_skips
t_run "profiles are never called a decode"             test_video_runtime_refuses_to_call_profiles_a_decode
t_run "the collector produces a bundle"                test_collector_produces_a_readable_bundle
t_run "every bundle JSON is valid"                     test_collector_json_is_valid
t_run "a second bundle never overwrites the first"     test_collector_does_not_overwrite_an_earlier_bundle
t_run "no temporary files are left behind"             test_collector_leaves_no_temporary_files
t_run "device scripts run nothing destructive"         test_collector_does_not_touch_system_state
t_run "the tools are in the installed rootfs"          test_tools_are_in_the_installed_rootfs
t_run "nothing experimental runs at boot"              test_nothing_experimental_runs_by_default
t_run "removal is complete"                            test_removal_is_complete
t_run "the audit records both defects"                 test_audit_is_recorded
t_run "rootfs copies match scripts/device"             test_rootfs_copies_match_the_scripts
t_run "the device front door dispatches"               test_device_front_door_dispatches
t_run "experimental packages stay opt-in"              test_experimental_packages_are_opt_in_only
t_run "the probe has no link-time EGL"                 test_probe_has_no_link_time_egl_dependency
t_run "the real probe compiles"                        test_probe_compiles_without_egl_libraries

echo
t_summary

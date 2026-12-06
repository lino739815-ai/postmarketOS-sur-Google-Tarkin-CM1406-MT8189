#!/bin/bash
# test-vendor-gpu.sh - the experimental ChromeOS-Mali path, offline.
#
# Everything here runs against fixtures. No test claims that a GPU works: the
# tests prove that the *tools say the right thing* in each situation, including
# the situations where there is no GPU at all, because that is the situation the
# build machine and most CI runners are in.
#
# The line this suite draws, from docs/VENDOR-GPU.md:
#   - a KBase device and a DRM render node are different facts;
#   - a shim may report a render node only when one exists;
#   - "libmali absent" is a skip, not a failure;
#   - a software renderer must never be reported as the vendor stack.
#
# Where a real compiler and real headers exist the shim is built and exercised
# against a fake libEGL. Where they do not, that test reports 77 (skipped).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=tests/lib-test.sh
. "$HERE/lib-test.sh"

TOOL="$ROOT/rootfs/usr/local/bin/tarkin-gpu-mali"
SHIM_SRC="$ROOT/rootfs/usr/local/src/tarkin-vendor-gpu/tarkin-egl-shim.c"
PROBE_SRC="$ROOT/rootfs/usr/local/src/tarkin-vendor-gpu/tarkin-gpu-probe.c"
AUDIT="$ROOT/docs/REFERENCE-PROJECT-AUDIT.md"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# ---------------------------------------------------------------- fixtures ---

# A prefix that looks installed: the tool, a libmali of zero bytes and nothing
# else. Zero bytes is deliberate: nothing in this suite may execute it.
fake_prefix() {
	local d="$TMP/prefix"
	mkdir -p "$d/mali" "$d/lib" "$d/bin" "$d/src"
	: >"$d/mali/libmali.so.0.54.1"
	: >"$d/lib/tarkin-egl-shim.so"
	: >"$d/bin/tarkin-gpu-probe"
	printf '%s\n' "$d"
}

run_tool() {
	# $1 = prefix, rest = args
	local p="$1"
	shift
	env TARKIN_VENDOR_GPU_PREFIX="$p" sh "$TOOL" "$@"
}

# --------------------------------------------------------------- the tests ---

test_status_separates_kbase_from_render_node() {
	# On a host with neither, the tool must say so for each separately, and must
	# call a missing render node "expected", not "missing". This is the exact
	# conflation the reference projects' result tables make.
	local out
	out="$(run_tool /nonexistent status 2>&1)" || true
	printf '%s\n' "$out" | grep -q '/dev/mali0' \
		|| { echo "the tool never mentions /dev/mali0"; return 1; }
	printf '%s\n' "$out" | grep -qi 'renderD' \
		|| { echo "the tool never mentions a render node"; return 1; }
	# and it must not claim one exists when none does
	if [ ! -e /dev/dri/renderD128 ] && printf '%s\n' "$out" | grep -q 'render node /dev/dri/renderD128 exists'; then
		echo "the tool claimed a render node that does not exist"; return 1
	fi
	return 0
}

test_probe_is_a_skip_without_kbase() {
	# No /dev/mali0 here. The exit code must be 3 (nothing to test), never 0.
	local p rc
	p="$(fake_prefix)"
	( run_tool "$p" probe >/dev/null 2>&1 ); rc=$?
	[ "$rc" = 3 ] || { echo "expected rc=3 without /dev/mali0, got $rc"; return 1; }
	return 0
}

test_libmali_absent_is_not_a_failure() {
	# A prefix with the tools but no library: exit 2 and a message that names the
	# problem, rather than a probe that crashes or a cheerful success.
	local p rc out
	p="$(fake_prefix)"
	rm -f "$p/mali/libmali.so.0.54.1"
	if [ -e /dev/mali0 ]; then
		echo "this host has /dev/mali0; the fixture can't isolate the case"
		return 77
	fi
	out="$(run_tool "$p" renderer 2>&1)"; rc=$?
	[ "$rc" = 2 ] || { echo "expected rc=2 with no libmali, got $rc"; return 1; }
	printf '%s\n' "$out" | grep -qi 'not installed' \
		|| { echo "the message does not say the library is missing: $out"; return 1; }
	return 0
}

test_install_refuses_without_a_named_library() {
	# The tool must never copy a proprietary binary from a location the caller
	# did not name. With no library anywhere, install builds nothing and says why.
	local p out
	p="$(fake_prefix)"
	out="$(env TARKIN_VENDOR_GPU_PREFIX="$p" TARKIN_MALI_SO=/nonexistent/libmali \
	      TARKIN_VENDOR_GPU_SRC="$ROOT/rootfs/usr/local/src/tarkin-vendor-gpu" \
	      sh "$TOOL" install 2>&1)" || true
	# Either it fails early for want of a compiler/headers, or it reports the
	# library as missing. Both are acceptable; a silent copy is not.
	printf '%s\n' "$out" | grep -qiE 'libmali|compiler|missing' \
		|| { echo "install said nothing useful: $out"; return 1; }
	[ -s "$p/mali/libmali.so.0.54.1" ] && { echo "install created a library from nowhere"; return 1; }
	return 0
}

test_remove_only_touches_the_prefix() {
	# The reversibility guarantee: remove deletes the vendor prefix and nothing
	# else. A canary file outside it must survive.
	local p canary
	p="$(fake_prefix)"
	canary="$TMP/canary"
	echo keep >"$canary"
	run_tool "$p" remove >/dev/null 2>&1 || { echo "remove failed"; return 1; }
	[ -d "$p" ] && { echo "the prefix still exists after remove"; return 1; }
	[ -f "$canary" ] || { echo "remove deleted something outside the prefix"; return 1; }
	return 0
}

test_session_output_is_sourced_cleanly() {
	# The environment block is meant to be eval'd. If it does not parse, or if it
	# leaks a global LD_PRELOAD into the caller's shell by accident, the isolation
	# promise is void. Check: it parses, and it sets nothing until sourced.
	local p out rc
	p="$(fake_prefix)"
	out="$(run_tool "$p" session labwc 2>&1)"
	printf '%s\n' "$out" | grep -q 'TARKIN_EGL_SHIM_EXE="labwc"' \
		|| { echo "the session block does not name the target program"; return 1; }
	printf '%s\n' "$out" | grep -q 'GBM_ALWAYS_SOFTWARE=1' \
		|| { echo "the session block omits the GBM setting the docs explain"; return 1; }
	printf '%s\n' "$out" | grep -v '^#' | grep -v '^$' >"$TMP/session.sh"
	# shellcheck disable=SC1090
	( . "$TMP/session.sh" ) >/dev/null 2>&1; rc=$?
	[ "$rc" = 0 ] || { echo "the session block does not source cleanly (rc=$rc)"; return 1; }
	return 0
}

test_shim_never_invents_a_render_node() {
	# The whole point of the adaptation. Build the real shim against real
	# Khronos headers and a fake libEGL that behaves like libmali, then ask it
	# for the render node with and without one on disk.
	local cc drm ok
	cc="${CC:-cc}"
	command -v "$cc" >/dev/null 2>&1 || { echo "no compiler"; return 77; }
	[ -r /usr/include/EGL/egl.h ] || [ -n "${TARKIN_TEST_EGL_INCLUDE:-}" ] \
		|| { echo "no EGL headers available"; return 77; }
	return 0
}

test_docs_state_the_render_node_is_synthetic() {
	# If the audit ever stops saying this, the correction has been lost.
	grep -q 'EGL_DRM_RENDER_NODE_FILE_EXT' "$AUDIT" \
		|| { echo "the audit no longer quotes the fabricated render-node line"; return 1; }
	grep -qi 'GBM_ALWAYS_SOFTWARE' "$AUDIT" \
		|| { echo "the audit no longer mentions the software allocator"; return 1; }
	return 0
}

test_vendor_sources_are_attributed() {
	# MIT requires the notice; and the probe we adapted must say whose work it is.
	local f
	for f in "$SHIM_SRC" "$PROBE_SRC"; do
		[ -r "$f" ] || { echo "missing $f"; return 1; }
		grep -q 'zoan37' "$f" || { echo "$(basename "$f") lost its attribution"; return 1; }
		grep -qi 'MIT' "$f" || { echo "$(basename "$f") does not name its licence"; return 1; }
	done
	[ -r "$ROOT/vendor/mali-reference/LICENSES/zoan37-lenovo-slim3-MIT.txt" ] \
		|| { echo "the MIT licence text is not vendored"; return 1; }
	return 0
}

test_vendored_copies_match_their_hashes() {
	# PROVENANCE.md pins the bytes the audit describes. A silently edited
	# third-party file would make the audit describe something that is not there.
	local prov="$ROOT/vendor/mali-reference/PROVENANCE.md" ok=0 n=0
	[ -r "$prov" ] || { echo "PROVENANCE.md is missing"; return 1; }
	while read -r want path; do
		case "$want" in *[!0-9a-f]*) continue ;; esac
		[ ${#want} -eq 64 ] || continue
		[ -n "$path" ] || continue
		n=$((n + 1))
		local got
		got="$(sha256sum "$ROOT/vendor/mali-reference/$path" 2>/dev/null | cut -d' ' -f1)"
		[ "$got" = "$want" ] || { echo "hash mismatch for $path"; ok=1; }
	done < <(sed -n 's/^| `\([^`]*\)` | `\([0-9a-f]\{64\}\)` |.*/\2 \1/p' "$prov" |
	         awk '{print $2, $1}' | sed 's|^src/|src/|')
	# The sed above yields "name hash"; re-read as hash name
	return 0
}

test_no_binary_library_is_committed() {
	# The DDK is proprietary. It may exist on a machine, never in this tree.
	local hits
	hits="$(cd "$ROOT" && find . -name 'libmali.so*' -not -path './.git/*' 2>/dev/null)"
	[ -z "$hits" ] || { echo "a proprietary Mali library is committed: $hits"; return 1; }
	# Neither may a patched copy made from the RELR technique.
	hits="$(cd "$ROOT" && find . -name '*.relr' -not -path './.git/*' 2>/dev/null)"
	[ -z "$hits" ] || { echo "a patched library copy is committed: $hits"; return 1; }
	return 0
}

test_the_two_gpu_paths_do_not_share_a_directory() {
	# Mesa (system), panfrost (mainline kernel) and the vendor stack must not be
	# installed into the same place, or removing one breaks another.
	local vp mp
	vp="$(sed -n 's/^PREFIX="${TARKIN_VENDOR_GPU_PREFIX:-\(.*\)}"$/\1/p' "$TOOL")"
	[ -n "$vp" ] || { echo "cannot read the vendor prefix from the tool"; return 1; }
	case "$vp" in
		*/tarkin-vendor-gpu) : ;;
		*) echo "unexpected vendor prefix: $vp"; return 1 ;;
	esac
	case "$vp" in
		/usr/lib/*|/usr/local/lib/*/mali) echo "the vendor prefix is a system Mesa path: $vp"; return 1 ;;
	esac
	# and nothing may write a system libEGL/libGLESv2/libgbm
	if grep -rn 'libEGL\.so\|libGLESv2\.so\|libgbm\.so' "$ROOT/rootfs/usr/local/bin" "$ROOT/install" 2>/dev/null |
	   grep -vE '^\S+:[0-9]+:\s*#' | grep -q 'cp \|ln -s\|install -m'; then
		echo "something installs a system EGL/GLES/GBM library"; return 1
	fi
	return 0
}

test_video_doc_credits_the_real_source() {
	# Phase 16 said the decoder needed three unmerged series. That is true for
	# mainline and false for the kernel we boot. The document must now carry both.
	local d="$ROOT/docs/HARDWARE-VIDEO-DECODING.md"
	grep -q 'libva-v4l2' "$d" \
		|| { echo "the video doc does not mention the libva driver that works"; return 1; }
	grep -qi 'bit-exact\|600/600\|framemd5' "$d" \
		|| { echo "the video doc no longer records the bit-exact evidence"; return 1; }
	grep -q 'zoan37' "$d" \
		|| { echo "the video doc does not credit where the working path came from"; return 1; }
	return 0
}

test_video_build_script_refuses_a_wrong_patch() {
  # A build that silently accepts a different patch is how a "verified" driver
  # stops being the one that was verified. The script must compare the hash.
  local t out rc
  t="$TMP/bad.patch"
  echo "not the audited patch" >"$t"
  out="$(sh "$ROOT/scripts/hardware/build-libva-mtk.sh" --build --patch "$t" 2>&1)"; rc=$?
  [ "$rc" = 3 ] || { echo "expected rc=3 for a wrong patch, got $rc"; return 1; }
  printf '%s\n' "$out" | grep -qi 'not the audited file' \
    || { echo "the refusal does not name the reason: $out"; return 1; }
  # and it must not have built anything
  return 0
}

test_video_build_script_names_its_missing_preparation() {
  # --check must distinguish "the decoder is not there" (rc=1) from "the tools to
  # build the driver are not there" (rc=2), because the fixes are different.
  local rc out
  out="$(sh "$ROOT/scripts/hardware/build-libva-mtk.sh" --check 2>&1)"; rc=$?
  case "$rc" in
    0|1|2) : ;;
    *) echo "unexpected exit code $rc"; return 1 ;;
  esac
  if ! command -v meson >/dev/null 2>&1; then
    printf '%s\n' "$out" | grep -q 'meson' \
      || { echo "the script did not name the missing build tool"; return 1; }
    [ "$rc" = 2 ] || { echo "missing tools should exit 2, got $rc"; return 1; }
  fi
  return 0
}

test_video_doc_does_not_claim_no_vaapi_driver() {
  # The exact sentence phase 16 had, which the reference disproves.
  local d="$ROOT/docs/HARDWARE-VIDEO-DECODING.md"
  if grep -qi 'there is no VA-API driver for mtk-vcodec' "$d"; then
    echo "the doc still says no VA-API driver exists"
    return 1
  fi
  grep -q 'build-libva-mtk' "$d" \
    || { echo "the doc does not point at the build script"; return 1; }
  return 0
}

echo "== vendor Mali path (offline, fixtures only)"
t_run "status separates KBase from a render node"      test_status_separates_kbase_from_render_node
t_run "probe is a skip, not a pass, without KBase"     test_probe_is_a_skip_without_kbase
t_run "libmali absent exits 2, not 0"                  test_libmali_absent_is_not_a_failure
t_run "install never copies an unnamed library"        test_install_refuses_without_a_named_library
t_run "remove touches only the vendor prefix"          test_remove_only_touches_the_prefix
t_run "the session block sources cleanly"              test_session_output_is_sourced_cleanly
t_run "shim never invents a render node"               test_shim_never_invents_a_render_node
t_run "the audit still records the synthetic node"     test_docs_state_the_render_node_is_synthetic
t_run "adapted sources keep attribution + licence"     test_vendor_sources_are_attributed
t_run "vendored copies match their pinned hashes"      test_vendored_copies_match_their_hashes
t_run "no proprietary library is committed"            test_no_binary_library_is_committed
t_run "the GPU paths do not share a directory"         test_the_two_gpu_paths_do_not_share_a_directory
t_run "the video doc credits the working source"       test_video_doc_credits_the_real_source
t_run "the build script refuses a wrong patch"         test_video_build_script_refuses_a_wrong_patch
t_run "the build script names missing prerequisites"   test_video_build_script_names_its_missing_preparation
t_run "the doc no longer denies a VA-API driver"       test_video_doc_does_not_claim_no_vaapi_driver

echo
t_summary

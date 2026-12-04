#!/bin/sh
# test-gpu-runtime.sh - what the GPU on THIS machine actually does.
#
# Runs on the CM1406. Read-only: it opens device nodes, reads sysfs, runs the
# probes and writes nothing outside a temporary directory it removes.
#
# It answers eight questions, separately, because they are routinely conflated:
#
#   1  is a Mali kernel driver bound            (/dev/mali0)
#   2  did the kernel create a DRM render node  (a fact, not a verdict)
#   3  is the vendor library present            (and does it load)
#   4  does EGL initialise                      (EGL working is NOT a GPU)
#   5  does a GLES context render               (and WHICH renderer answered)
#   6  does a dma-buf render target work        (the compositor's scanout path)
#   7  does panfrost exist instead              (the other, mainline path)
#   8  would a compositor be able to use it     (device/GBM platform present)
#
#   test-gpu-runtime.sh            readable output
#   test-gpu-runtime.sh --json     one JSON object (also written if --out)
#   test-gpu-runtime.sh --out F    write the report to F as well
#
# Exit codes:
#   0  HARDWARE: a non-software renderer was identified and dma-buf verified
#   1  a step failed
#   3  rendering works, scanout unverified
#   4  rendering works, a compositor would need the EGL shim
#   2  the vendor stack is not installed
#   77 no GPU path on this machine
#
# This script never says "GPU acceleration works". It says which renderer
# answered and which steps were tested; a compositor rendering is a separate
# observation, made by the person running it, in step 9 of the device document.
set -u

JSON=0
OUT=""
TMP="$(mktemp -d "${TMPDIR:-/tmp}/tarkin-gpu-test.XXXXXX")" || {
	echo "cannot create a temporary directory" >&2
	exit 1
}
# The trap is the only caller; shellcheck cannot see that.
# shellcheck disable=SC2329
trap 'rm -rf "$TMP"' EXIT INT TERM HUP

while [ $# -gt 0 ]; do
	case "$1" in
	--json) JSON=1 ;;
	--out) [ $# -ge 2 ] || { echo "--out needs a path" >&2; exit 2; }; OUT="$2"; shift ;;
	-h|--help) sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
	*) echo "unknown option: $1 (try --help)" >&2; exit 2 ;;
	esac
	shift
done

# ---------------------------------------------------------------------------
# 1-3: kernel and library facts. Nothing here runs the GPU.
# ---------------------------------------------------------------------------
KBASE=no
[ -e /dev/mali0 ] && KBASE=yes

RENDER=""
for r in /dev/dri/renderD*; do [ -e "$r" ] && { RENDER="$r"; break; }; done
CARD=""
for c in /dev/dri/card*; do [ -e "$c" ] && { CARD="$c"; break; }; done

PANFROST=no
[ -d /sys/module/panfrost ] && PANFROST=yes
PANFROST_VER="$(cat /sys/module/panfrost/version 2>/dev/null || true)"

KERNEL="$(uname -r 2>/dev/null || echo unknown)"
BOARD=""
for m in /proc/device-tree/model /sys/firmware/devicetree/base/model; do
	if [ -r "$m" ]; then BOARD="$(tr -d '\0' <"$m")"; break; fi
done

PREFIX="${TARKIN_VENDOR_GPU_PREFIX:-/usr/local/lib/tarkin-vendor-gpu}"
MALI=""
for m in "$PREFIX/mali/libmali.so.0.54.1" "$PREFIX/mali/libmali.so.0"; do
	[ -r "$m" ] && { MALI="$m"; break; }
done
MALI_BYTES=""
[ -n "$MALI" ] && MALI_BYTES="$(wc -c <"$MALI" 2>/dev/null | tr -d ' ')"
MALI_SHA=""
[ -n "$MALI" ] && MALI_SHA="$(sha256sum "$MALI" 2>/dev/null | cut -d' ' -f1)"

PROBE="$PREFIX/bin/tarkin-gpu-probe"
SHIM="$PREFIX/lib/tarkin-egl-shim.so"

# ---------------------------------------------------------------------------
# 4-8: the vendor probe, which is the only thing allowed to claim rendering.
# ---------------------------------------------------------------------------
PROBE_EXIT=77
PROBE_JSON=""
if [ "$KBASE" = yes ] && [ -x "$PROBE" ] && [ -n "$MALI" ]; then
	PROBE_JSON="$(env LD_LIBRARY_PATH="$PREFIX/mali" "$PROBE" --json 5 2>"$TMP/probe.err")"
	PROBE_EXIT=$?
fi
PROBE_MEANING=""
RENDERER=""
if [ -n "$PROBE_JSON" ]; then
	printf '%s' "$PROBE_JSON" >"$TMP/probe.json"
	PROBE_MEANING="$(sed -n 's/.*"meaning":"\([^"]*\)".*/\1/p' "$TMP/probe.json")"
	RENDERER="$(sed -n 's/.*GL_RENDERER=\([^ <]*\).*/\1/p' "$TMP/probe.json" | head -1)"
fi

# Classification. SOFTWARE is a real, useful answer: it means the desktop works
# and the vendor driver is not in use.
CLASS=NONE
case "$PROBE_EXIT" in
	0|3|4) CLASS=HARDWARE ;;
	1)
		case "$RENDERER" in
		*llvmpipe*|*softpipe*|*swrast*) CLASS=SOFTWARE ;;
		*) CLASS=FAILED ;;
		esac ;;
	*) CLASS=NONE ;;
esac

# Step 7 specifically: did the dma-buf path get tested?
DMA=none
case "$PROBE_EXIT" in
	0) DMA=verified ;;
	3) DMA=unverified-no-card ;;
	*) DMA=not-tested ;;
esac
DMA_DETAIL=""
if [ -f "$TMP/probe.json" ]; then
	DMA_DETAIL="$(sed -n 's/.*"n":7,"name":"[^"]*","state":"\([^"]*\)","detail":"\([^"]*\)".*/\1 \2/p' "$TMP/probe.json")"
fi

# ---------------------------------------------------------------------------
# Output
# ---------------------------------------------------------------------------
jesc() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\n' ' '; }

emit_text() {
	echo "== machine"
	echo "   board:  ${BOARD:-unknown}"
	echo "   kernel: $KERNEL"
	echo
	echo "== 1. Mali kernel driver"
	if [ "$KBASE" = yes ]; then echo "   /dev/mali0: present"; else echo "   /dev/mali0: ABSENT (this kernel has no KBase)"; fi
	echo
	echo "== 2. DRM nodes (facts, not a verdict)"
	echo "   card:        ${CARD:-none}${CARD:+ }"
	[ -n "$CARD" ] && echo "   card driver: $(basename "$(readlink -f "$CARD/device/driver" 2>/dev/null)" 2>/dev/null)"
	echo "   render node: ${RENDER:-none}"
	echo "   (KBase is not a DRM 3D driver, so no render node is expected on it)"
	echo
	echo "== 3. vendor library"
	if [ -n "$MALI" ]; then
		echo "   $MALI"
		echo "   bytes=$MALI_BYTES sha256=$MALI_SHA"
	else
		echo "   not installed (the default state; see docs/PHASE-18-DEVICE-TEST.md C)"
	fi
	echo
	echo "== 4-8. the vendor probe"
	if [ "$KBASE" = no ]; then
		echo "   not run: no /dev/mali0"
	elif [ ! -x "$PROBE" ]; then
		echo "   not run: the probe is not built (tarkin-gpu-mali install)"
	elif [ -z "$MALI" ]; then
		echo "   not run: no vendor library"
	else
		env LD_LIBRARY_PATH="$PREFIX/mali" "$PROBE" 5 2>&1 | sed 's/^/   /'
	fi
	echo
	echo "== panfrost (the other, mainline path)"
	if [ "$PANFROST" = yes ]; then
		echo "   loaded${PANFROST_VER:+ (version $PANFROST_VER)}"
	else
		echo "   not loaded -- expected on the ChromeOS kernel, which ships KBase"
	fi
	echo
	echo "== verdict"
	echo "   $CLASS"
	case "$CLASS" in
	HARDWARE)
		echo "   renderer:    ${RENDERER:-see the probe above}"
		echo "   dma-buf:     $DMA"
		echo "   NOTE: this is the compositor path. Applications still use the"
		echo "   CPU unless launched separately; see docs/VENDOR-GPU.md 6." ;;
	SOFTWARE)
		echo "   renderer:    ${RENDERER:-llvmpipe}"
		echo "   The vendor driver is present but a software renderer answered."
		echo "   That is a real finding, not a pass." ;;
	FAILED)
		echo "   a probe step failed; see the probe above" ;;
	*)
		echo "   no GPU path on this machine" ;;
	esac
}

emit_json() {
	printf '{'
	printf '"schema":"tarkin-gpu-runtime/1",'
	printf '"machine":{"board":"%s","kernel":"%s"},' "$(jesc "$BOARD")" "$(jesc "$KERNEL")"
	printf '"kbase":{"present":"%s","device":"/dev/mali0"},' "$KBASE"
	printf '"drm":{"card":"%s","card_driver":"%s","render_node":"%s"},' \
		"$(jesc "$CARD")" "$(jesc "$(basename "$(readlink -f "$CARD/device/driver" 2>/dev/null)" 2>/dev/null)")" "$(jesc "$RENDER")"
	printf '"panfrost":{"loaded":"%s","version":"%s"},' "$PANFROST" "$(jesc "$PANFROST_VER")"
	printf '"vendor":{"library":"%s","bytes":"%s","sha256":"%s","probe":"%s","exit":%d,"meaning":"%s"},' \
		"$(jesc "$MALI")" "$(jesc "$MALI_BYTES")" "$(jesc "$MALI_SHA")" \
		"$([ -x "$PROBE" ] && echo present || echo absent)" "$PROBE_EXIT" "$(jesc "$PROBE_MEANING")"
	printf '"classification":"%s",' "$CLASS"
	printf '"renderer":"%s",' "$(jesc "$RENDERER")"
	printf '"dma_buf":"%s","dma_buf_detail":"%s",' "$DMA" "$(jesc "$DMA_DETAIL")"
	printf '"shim":{"built":"%s"}' "$([ -e "$SHIM" ] && echo yes || echo no)"
	printf '}\n'
}

REPORT="$TMP/report"
if [ "$JSON" = 1 ]; then emit_json >"$REPORT"; else emit_text >"$REPORT"; fi
cat "$REPORT"
if [ -n "$OUT" ]; then
	cp "$REPORT" "$OUT" || { echo "cannot write $OUT" >&2; exit 1; }
	[ "$JSON" = 1 ] || echo
	[ "$JSON" = 1 ] || echo "written to $OUT"
fi

case "$PROBE_EXIT" in
	0) exit 0 ;;
	3) exit 3 ;;
	4) exit 4 ;;
	2) exit 2 ;;
	77) exit 77 ;;
	*) exit 1 ;;
esac

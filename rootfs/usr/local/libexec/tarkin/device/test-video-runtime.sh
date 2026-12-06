#!/bin/sh
# test-video-runtime.sh - what the video decoder on THIS machine actually does.
#
# Runs on the CM1406. Read-only by default: it opens device nodes, reads sysfs,
# and runs read-only queries. With --decode FILE it decodes one file, into a
# temporary directory that is removed afterwards.
#
# It answers seven questions separately, because a node is not a decoder and a
# loaded library is not a decoded frame:
#
#   1  is there a V4L2 decoder node, and what is it
#   2  which formats does it offer (OUTPUT and CAPTURE)
#   3  is the SCP (the co-processor it talks to) up
#   4  is a VA-API driver installed and does it load
#   5  does the driver see any profile at all
#   6  does it decode a real stream, and is the result identical to software
#   7  is software fallback what actually ran
#
#   test-video-runtime.sh                  report only (no decoding)
#   test-video-runtime.sh --json           the same as JSON
#   test-video-runtime.sh --decode FILE    additionally decode FILE
#
# Exit codes:
#   0  a frame was decoded in hardware and matched software decode
#   1  a step failed
#   2  no decoder node (the kernel does not expose one)
#   3  a decoder node exists but nothing can drive it (no VA-API driver)
#   77 not a CM1406: nothing to test here
#
# HARDWARE vs SOFTWARE: only step 6 can tell them apart. Step 5 lists profiles,
# which is a CLAIM by a driver, and the report says so every time it prints it.
set -u

JSON=0
OUT=""
DECODE=""
TMP="$(mktemp -d "${TMPDIR:-/tmp}/tarkin-video-test.XXXXXX")" || {
	echo "cannot create a temporary directory" >&2
	exit 1
}
# shellcheck disable=SC2329
trap 'rm -rf "$TMP"' EXIT INT TERM HUP

while [ $# -gt 0 ]; do
	case "$1" in
	--json) JSON=1 ;;
	--out) [ $# -ge 2 ] || { echo "--out needs a path" >&2; exit 2; }; OUT="$2"; shift ;;
	--decode) [ $# -ge 2 ] || { echo "--decode needs a file" >&2; exit 2; }; DECODE="$2"; shift ;;
	-h|--help) sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
	*) echo "unknown option: $1 (try --help)" >&2; exit 2 ;;
	esac
	shift
done

BOARD=""
for m in /proc/device-tree/model /sys/firmware/devicetree/base/model; do
	if [ -r "$m" ]; then BOARD="$(tr -d '\0' <"$m")"; break; fi
done
KERNEL="$(uname -r 2>/dev/null || echo unknown)"

# --- 1. the decoder node ---------------------------------------------------
# Match the driver name, not the number: /dev/video5 on one boot is /dev/video3
# on another, and the encoder has a similar node.
DEC_NODE=""
DEC_NAME=""
DEC_DRIVER=""
for d in /sys/class/video4linux/video*; do
	[ -e "$d/name" ] || continue
	n="$(cat "$d/name" 2>/dev/null)"
	case "$n" in
	*"MT8189 video decoder"*|*mtk-vcodec-dec*)
		DEC_NODE="/dev/$(basename "$d")"; DEC_NAME="$n"
		DEC_DRIVER="$(cat "$d/device/uevent" 2>/dev/null | sed -n 's/^DRIVER=//p')"
		break ;;
	esac
done

# --- 2. formats ------------------------------------------------------------
FORMATS=""
if [ -n "$DEC_NODE" ] && command -v v4l2-ctl >/dev/null 2>&1; then
	v4l2-ctl -d "$DEC_NODE" --all >"$TMP/v4l2.txt" 2>/dev/null || true
	FORMATS="$(sed -n 's/.*\[ *[0-9]*\]: *\([A-Z0-9]\{4,5\}\).*/\1/p' "$TMP/v4l2.txt" | sort -u | tr '\n' ' ' | sed 's/ *$//')"
	CAPTURE_FMT="$(awk '/Video Capture Multiplanar|Video Capture:/{f=1} f&&/Width\/Height/{print;exit}' "$TMP/v4l2.txt" 2>/dev/null)"
fi

# --- 3. the SCP ------------------------------------------------------------
SCP=no
if [ -d /sys/class/remoteproc/remoteproc0 ]; then
	state="$(cat /sys/class/remoteproc/remoteproc0/state 2>/dev/null || true)"
	[ "$state" = "running" ] && SCP=yes
fi
[ -d /sys/module/mtk_scp ] && SCP=yes
SCP_WHY=""
[ "$SCP" = no ] && SCP_WHY="the decoder is driven through SCP IPI; without it, nothing decodes"

# --- 4. VA-API driver ------------------------------------------------------
VADIR="${TARKIN_VA_DEST:-/usr/local/lib/tarkin-vendor-video/va}"
VASO=""
[ -r "$VADIR/v4l2_request_drv_video.so" ] && VASO="$VADIR/v4l2_request_drv_video.so"
VAPROFILES=""
VALOADED=no
VAERR=""
RN=""
for r in /dev/dri/renderD*; do [ -e "$r" ] && { RN="$r"; break; }; done
if [ -n "$VASO" ] && command -v vainfo >/dev/null 2>&1 && [ -n "$RN" ]; then
	if LIBVA_DRIVERS_PATH="$VADIR" LIBVA_DRIVER_NAME=v4l2_request \
	   vainfo --display drm --device "$RN" >"$TMP/vainfo.txt" 2>"$TMP/vainfo.err"; then
		VALOADED=yes
		VAPROFILES="$(sed -n 's/.*\(VAProfile[A-Za-z0-9_]*\).*/\1/p' "$TMP/vainfo.txt" | sort -u | tr '\n' ' ' | sed 's/ *$//')"
	else
		VAERR="$(head -2 "$TMP/vainfo.err" | tr '\n' ' ')"
	fi
fi
VA_WHY=""
[ -z "$VASO" ] && VA_WHY="no VA-API driver built (scripts/hardware/build-libva-mtk.sh)"
[ -z "$RN" ] && VA_WHY="no DRM render node for libva to open"

# --- 6/7. decode a real stream --------------------------------------------
DEC_RAN=no
DEC_OK=no
DEC_WHY="not attempted (pass --decode FILE)"
HW_FRAMES=""
SW_MATCH=""
if [ -n "$DECODE" ]; then
	DEC_RAN=yes
	if [ ! -r "$DECODE" ]; then
		DEC_WHY="cannot read $DECODE"
	elif [ -z "$VASO" ] || [ "$VALOADED" = no ]; then
		DEC_WHY="no VA-API driver to decode with"
	elif ! command -v ffmpeg >/dev/null 2>&1; then
		DEC_WHY="ffmpeg is not installed (apk add ffmpeg)"
	else
		# The hardware path and the software path on the SAME file, then compare
		# frame md5s. This is the only way to tell a decode from a fallback.
		if LIBVA_DRIVERS_PATH="$VADIR" LIBVA_DRIVER_NAME=v4l2_request \
		   ffmpeg -v error -hwaccel vaapi -hwaccel_device "$RN" \
		          -i "$DECODE" -f framemd5 "$TMP/hw.md5" 2>"$TMP/hw.err"; then
			if ffmpeg -v error -i "$DECODE" -f framemd5 "$TMP/sw.md5" 2>"$TMP/sw.err"; then
				HW_FRAMES="$(grep -c '^[0-9]' "$TMP/hw.md5" 2>/dev/null || echo 0)"
				if cmp -s "$TMP/hw.md5" "$TMP/sw.md5"; then
					SW_MATCH=yes; DEC_OK=yes
					DEC_WHY="decoded $HW_FRAMES frames, bit-identical to software decode"
				else
					SW_MATCH=no
					DEC_WHY="decoded $HW_FRAMES frames, but they DIFFER from software decode"
				fi
			else
				DEC_WHY="the software comparison decode failed"
			fi
		else
			DEC_WHY="the VA-API decode failed: $(head -2 "$TMP/hw.err" 2>/dev/null | tr '\n' ' ')"
		fi
	fi
fi

# ---------------------------------------------------------------------------
jesc() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\n' ' '; }

emit_text() {
	echo "== machine"
	echo "   board:  ${BOARD:-unknown}"
	echo "   kernel: $KERNEL"
	echo
	echo "== 1. decoder node"
	if [ -n "$DEC_NODE" ]; then
		echo "   $DEC_NODE: $DEC_NAME${DEC_DRIVER:+ (driver: $DEC_DRIVER)}"
	else
		echo "   none. No mtk-vcodec-dec node on this kernel."
	fi
	echo
	echo "== 2. formats"
	if [ -n "$FORMATS" ]; then
		echo "   fourccs seen: $FORMATS"
		[ -n "${CAPTURE_FMT:-}" ] && echo "   $CAPTURE_FMT"
		echo "   (this decoder produces MM21 only; that is why a VA-API driver"
		echo "    with an MM21 detiler is needed, see docs/HARDWARE-VIDEO-DECODING.md 6)"
	else
		echo "   not queried (v4l2-ctl missing or no node)"
	fi
	echo
	echo "== 3. SCP"
	echo "   $SCP${SCP_WHY:+ - $SCP_WHY}"
	echo
	echo "== 4. VA-API driver"
	if [ -n "$VASO" ]; then
		echo "   $VASO"
		echo "   loads: $VALOADED${VAERR:+ ($VAERR)}"
	else
		echo "   none${VA_WHY:+ - $VA_WHY}"
	fi
	echo
	echo "== 5. profiles the driver claims"
	if [ -n "$VAPROFILES" ]; then
		echo "   $VAPROFILES"
	else
		echo "   none queried"
	fi
	# Unconditional on purpose: this sentence is the safeguard, and it must be
	# there in the runs where nothing was queried too, because that is exactly
	# when a reader is most likely to treat a profile list as proof.
	echo "   A PROFILE LIST IS NOT A DECODE. It is what a driver says it can do;"
	echo "   only step 6 shows it actually doing it."
	echo
	echo "== 6. actual decoding"
	echo "   $DEC_WHY"
	if [ "$DEC_OK" = yes ]; then
		echo "   frames: $HW_FRAMES"
		echo "   identical to software: $SW_MATCH"
	fi
	echo
	echo "== 7. software fallback"
	if [ "$DEC_OK" = yes ]; then
		echo "   not used: hardware produced bit-identical frames"
	else
		echo "   decode on this machine is software (CPU)"
	fi
	echo
	echo "== verdict"
	if [ "$DEC_OK" = yes ] && [ "$SW_MATCH" = yes ]; then
		echo "   HARDWARE DECODE VERIFIED on this machine"
	elif [ -n "$DEC_NODE" ] && [ "$VALOADED" = no ]; then
		echo "   node present, no driver: nothing decodes. This is the expected"
		echo "   state until the VA-API driver is built (section D of the guide)."
	elif [ -z "$DEC_NODE" ]; then
		echo "   no decoder node on this kernel"
	else
		echo "   not verified; see step 6"
	fi
}

emit_json() {
	printf '{'
	printf '"schema":"tarkin-video-runtime/1",'
	printf '"machine":{"board":"%s","kernel":"%s"},' "$(jesc "$BOARD")" "$(jesc "$KERNEL")"
	printf '"decoder":{"node":"%s","name":"%s","driver":"%s","fourccs":"%s"},' \
		"$(jesc "$DEC_NODE")" "$(jesc "$DEC_NAME")" "$(jesc "$DEC_DRIVER")" "$(jesc "$FORMATS")"
	printf '"scp":{"running":"%s"},' "$SCP"
	printf '"vaapi":{"driver":"%s","loaded":"%s","error":"%s","profiles":"%s","profiles_are_a_claim":true},' \
		"$(jesc "$VASO")" "$VALOADED" "$(jesc "$VAERR")" "$(jesc "$VAPROFILES")"
	printf '"decode":{"attempted":"%s","hardware_verified":"%s","frames":"%s","bit_identical":"%s","why":"%s"},' \
		"$DEC_RAN" "$DEC_OK" "$(jesc "$HW_FRAMES")" "$(jesc "$SW_MATCH")" "$(jesc "$DEC_WHY")"
	printf '"software_fallback":"%s"' \
		"$(if [ "$DEC_OK" = yes ]; then echo no; else echo yes; fi)"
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

if [ "$DEC_OK" = yes ]; then exit 0; fi
if [ -z "$DEC_NODE" ]; then
	case "${BOARD:-}" in
	*Tarkin*|*CM1406*|*tarkin*) exit 2 ;;
	*) exit 77 ;;
	esac
fi
[ -n "$VASO" ] || exit 3
[ "$VALOADED" = yes ] || exit 3
exit 1

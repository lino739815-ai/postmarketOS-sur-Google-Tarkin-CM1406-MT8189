#!/bin/sh
# build-libva-mtk.sh - build the VA-API driver that can drive mtk-vcodec-dec.
#
# This is the userspace half of hardware video decode on MT8189 (see
# docs/HARDWARE-VIDEO-DECODING.md section 6). The kernel half is already in the
# kernel this project boots; the decoder node is enabled by the board device
# tree. What has been missing is a VA-API driver, because the generic V4L2
# request driver does not know MM21, and MM21 is the only CAPTURE format this
# decoder produces.
#
# WHERE THE PATCH COMES FROM
#   zoan37/lenovo-slim3-chromebook-omarchy, commit 27ba99f3,
#   port/quigon/patches/libva-v4l2-request-mtk-mm21.patch, MIT.
#   SHA-256 d52cd6a7194ea0b98fcde132877627280fe0d603272a6baef44f1fc47320fb4d.
#   It applies to sofus13/libva-v4l2_request tag 1.3 (sha256 3670a171...).
#   See docs/REFERENCE-PROJECT-AUDIT.md for the hunk-by-hunk reading.
#
# WHAT THIS SCRIPT DOES NOT DO
#   - it does not download the patch: you supply it (MIT, but it patches a
#     specific tag, and silently tracking a moving URL is how a build starts
#     producing something nobody inspected);
#   - it does not install anything outside its own prefix;
#   - it does not claim the result works. It builds it and points at the test.
#
# Usage:
#   build-libva-mtk.sh --check
#   build-libva-mtk.sh --build --patch /path/mm21.patch [--dest DIR]
#   build-libva-mtk.sh --test
#
# Exit codes: 0 ok, 1 build/setup failure, 2 a prerequisite is missing,
#             3 the patch is not the expected file.
set -u

VER=1.3
URL="https://github.com/sofus13/libva-v4l2_request/archive/refs/tags/$VER.tar.gz"
SHA_TAR=3670a1712f9f0a5a61bd44a781eba81dd9b2e0fd8271417ca8a9fbbed9dccfe9
SHA_PATCH=d52cd6a7194ea0b98fcde132877627280fe0d603272a6baef44f1fc47320fb4d
DEST="${TARKIN_VA_DEST:-/usr/local/lib/tarkin-vendor-video/va}"
PATCH=""
MODE=""

say() { printf '%s\n' "$*"; }
ok()  { printf '  ok      %s\n' "$*"; }
no()  { printf '  missing %s\n' "$*"; }

usage() { sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
	case "$1" in
		--check) MODE=check ;;
		--build) MODE=build ;;
		--test)  MODE="test" ;;
		--patch) [ $# -ge 2 ] || { say "--patch needs a path"; exit 2; }; PATCH="$2"; shift ;;
		--dest)  [ $# -ge 2 ] || { say "--dest needs a path"; exit 2; }; DEST="$2"; shift ;;
		-h|--help) usage; exit 0 ;;
		*) say "unknown option: $1 (try --help)"; exit 2 ;;
	esac
	shift
done
[ -n "$MODE" ] || { usage; exit 2; }

# The decoder node, whatever number the kernel gave it. Never assume /dev/video5.
find_vdec() {
	for d in /sys/class/video4linux/video*; do
		[ -e "$d/name" ] || continue
		if grep -qi 'MT8189 video decoder\|mtk-vcodec-dec' "$d/name" 2>/dev/null; then
			printf '/dev/%s\n' "$(basename "$d")"
			return 0
		fi
	done
	return 1
}

cmd_check() {
	rc=0
	say "== kernel side"
	if v="$(find_vdec)"; then
		ok "decoder node: $v ($(cat "/sys/class/video4linux/$(basename "$v")/name" 2>/dev/null))"
	else
		no "no mtk-vcodec-dec node. On the ChromeOS kernel this means the SCP or the"
		no "  firmware is not up; see docs/HARDWARE-VIDEO-DECODING.md section 4."
		rc=1
	fi
	# The firmware is what the firmware package provides; the decoder is useless
	# without it and the failure looks like a decoder bug.
	if [ -e /lib/firmware/mediatek/mt8189/scp.img ] || [ -e /usr/lib/firmware/mediatek/mt8189/scp.img ]; then
		ok "SCP firmware present"
	else
		no "SCP firmware absent: apk add linux-firmware-mediatek (docs/SCP-FIRMWARE.md)"
		rc=1
	fi

	say "== build prerequisites"
	for t in cc pkg-config meson ninja; do
		if command -v "$t" >/dev/null 2>&1; then ok "$t"; else no "$t"; rc=2; fi
	done
	if pkg-config --exists libdrm 2>/dev/null; then
		ok "libdrm $(pkg-config --modversion libdrm)"
	else
		no "libdrm development files (apk add libdrm-dev)"; rc=2
	fi
	# The driver ABI follows libva's __vaDriverInit_1_xx. A mismatch is the most
	# common reason a built driver is silently rejected, so check it up front.
	if pkg-config --exists libva 2>/dev/null; then
		ok "libva $(pkg-config --modversion libva) (the built driver must match this ABI)"
	else
		no "libva development files (apk add libva-dev)"; rc=2
	fi

	say "== the patch"
	if [ -n "$PATCH" ]; then
		if [ -r "$PATCH" ]; then
			got="$(sha256sum "$PATCH" | cut -d' ' -f1)"
			if [ "$got" = "$SHA_PATCH" ]; then
				ok "patch matches the audited file"
			else
				no "patch hash is $got"
				no "  the audited file is $SHA_PATCH (a newer patch may be fine; say so"
				no "  in docs/REFERENCE-PROJECT-AUDIT.md before trusting it)"
				rc=3
			fi
		else
			no "patch not readable: $PATCH"; rc=3
		fi
	else
		say "  ..      no --patch given; the audited patch is not in this tree"
		say "          (provenance and hash: docs/REFERENCE-PROJECT-AUDIT.md)"
	fi
	return $rc
}

cmd_build() {
	if [ -z "$PATCH" ] || [ ! -r "$PATCH" ]; then
		say "--build needs --patch /path/to/libva-v4l2-request-mtk-mm21.patch"
		return 3
	fi
	got="$(sha256sum "$PATCH" | cut -d' ' -f1)"
	if [ "$got" != "$SHA_PATCH" ]; then
		say "refusing: the patch is not the audited file ($got)"
		return 3
	fi
	work="$(mktemp -d)" || return 1
	trap 'rm -rf "$work"' EXIT INT TERM
	
	say "== fetching libva-v4l2_request $VER"
	if ! curl -fsSL -o "$work/src.tar.gz" "$URL"; then
		say "download failed. The tarball is MIT and its hash is"
		say "  $SHA_TAR"
		say "fetch it yourself and re-run with it in place, or build from a local copy."
		return 1
	fi
	echo "$SHA_TAR  $work/src.tar.gz" | sha256sum -c --quiet - >/dev/null 2>&1 || {
		say "the tarball does not match the pinned hash; refusing to build it"
		return 1
	}
	tar xzf "$work/src.tar.gz" -C "$work" || return 1
	cd "$work/libva-v4l2_request-$VER" || return 1

	say "== applying the patch"
	patch -p1 <"$PATCH" || { say "the patch did not apply cleanly"; return 1; }

	say "== building"
	meson setup --buildtype=release -Ddriverdir="$DEST" build >/dev/null || return 1
	meson compile -C build >/dev/null || return 1
	so="$work/libva-v4l2_request-$VER/build/src/v4l2_request_drv_video.so"
	[ -r "$so" ] || { say "build produced no driver"; return 1; }
	mkdir -p "$DEST" || return 1
	cp "$so" "$DEST/v4l2_request_drv_video.so" || return 1
	chmod 0755 "$DEST/v4l2_request_drv_video.so"
	ok "$DEST/v4l2_request_drv_video.so"
	say ""
	say "This is not proof of anything yet. Next:"
	say "  tarkin-video --probe clip.h264"
	say "  build-libva-mtk.sh --test"
	return 0
}

cmd_test() {
	rc=0
	if ! v="$(find_vdec)"; then
		say "no decoder node; nothing to test (this is a skip, not a pass)"
		return 77
	fi
	so="$DEST/v4l2_request_drv_video.so"
	[ -r "$so" ] || { say "the driver is not built at $so"; return 2; }
	rn=""
	for r in /dev/dri/renderD*; do [ -e "$r" ] && { rn="$r"; break; }; done
	[ -n "$rn" ] || { say "no render node: libva cannot open a device"; return 2; }
	if ! command -v vainfo >/dev/null 2>&1; then
		say "vainfo is not installed (apk add libva-utils); cannot query the driver"
		return 2
	fi
	say "== vainfo through the built driver"
	LIBVA_DRIVERS_PATH="$DEST" LIBVA_DRIVER_NAME=v4l2_request \
		vainfo --display drm --device "$rn" 2>&1 | sed 's/^/   /' || rc=1
	# Report what the driver claims, and say plainly that a claim is not a decode.
	if LIBVA_DRIVERS_PATH="$DEST" LIBVA_DRIVER_NAME=v4l2_request \
	   vainfo --display drm --device "$rn" 2>/dev/null | grep -q 'VAProfileH264'; then
		ok "the driver advertises H.264"
		say "  a profile list is not a decode. Bit-exactness is checked with"
		say "  ffmpeg -hwaccel vaapi ... -f framemd5 against software decode, which is"
		say "  what the reference measured (600/600 frames, H.264 and VP9)."
	else
		say "the driver advertises no H.264 profile: it loaded but did not bind the node"
		rc=1
	fi
	return $rc
}

case "$MODE" in
	check) cmd_check ;;
	build) cmd_build ;;
	test)  cmd_test ;;
esac

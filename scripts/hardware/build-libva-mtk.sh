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
	--explain) MODE=explain ;;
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
	# meson is python; on a minimal Alpine it may be absent even when the
	# package that would provide it is installed under another name.
	if command -v python3 >/dev/null 2>&1; then
		ok "python3 $(python3 -c 'import sys;print("%d.%d"%sys.version_info[:2])' 2>/dev/null)"
	else
		no "python3 (meson needs it; apk add python3)"; rc=2
	fi
	# A C library fact that decides how much of this can work: the reference
	# builds are all glibc. musl is what this rootfs has, and it is UNTESTED for
	# this driver. Say so here rather than discovering it at link time.
	if ldd --version 2>&1 | grep -qi musl; then
		ok "libc: musl (this is the untested case; see --check notes below)"
	elif ldd --version 2>&1 | grep -qi 'GNU C Library\|GLIBC'; then
		ok "libc: glibc (the configuration the reference measured)"
	else
		info "libc: could not identify (neither musl nor glibc reported)"
	fi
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

	# The install is deliberately OUTSIDE every path libva searches, so nothing
	# picks the driver up by accident and the system's own state is unchanged:
	# a program only sees it through LIBVA_DRIVERS_PATH. Same rule as the GPU
	# vendor stack, for the same reason.
	cat >"$DEST/README" <<-TXT
		This directory holds a VA-API driver built outside the package manager.

		It is NOT on libva's search path. A program uses it only when started with:
		  LIBVA_DRIVERS_PATH=$DEST LIBVA_DRIVER_NAME=v4l2_request

		tarkin-video and scripts/device/test-video-runtime.sh do that themselves.

		Source: sofus13/libva-v4l2_request $VER (MIT), plus the MT8189 MM21 patch
		(MIT, zoan37/lenovo-slim3-chromebook-omarchy 27ba99f3). Provenance and
		hashes: docs/REFERENCE-PROJECT-AUDIT.md.

		Remove with: rm -rf $DEST
		Nothing else on the system refers to this directory.
	TXT
	ok "$DEST/README (isolation note)"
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

cmd_explain() {
cat <<'TXT'
The exact musl question, stated so it can be answered rather than argued.

WHAT THE REFERENCE PROVED
  sofus13/libva-v4l2_request 1.3 plus the MM21 patch builds and runs on
  Arch/Omarchy, both glibc. It produced bit-exact VP9 and H.264 on a real
  MT8189. That result is not in doubt; it is just not about musl.

WHAT IS UNKNOWN HERE
  This rootfs is Alpine/musl. Three things could break, in order of likelihood:

  1. libva's driver ABI. The built driver exposes __vaDriverInit_1_xx and
     libva loads it by that symbol. Alpine's libva version decides xx. If the
     driver is built against a newer libva than the one installed, libva
     silently refuses to load it ("driver not initialized"). --check prints the
     installed libva version for exactly this reason; the build must use the
     same one.

  2. The patch itself. It is C against libdrm and libva, no glibc-specific
     calls that were noticed on reading it, but nobody has compiled it on musl.
     A compile error is the good outcome: it is visible. A build that succeeds
     and then misbehaves at runtime is the bad one.

  3. The detiler's NEON code. It uses 64-byte loads and byte shuffles. This is
     compiler-generic C with NEON intrinsics, so musl is irrelevant to it; the
     risk here is the compiler, not the libc.

WHAT WE DID NOT DO
  We did not switch the rootfs to glibc, and we will not. musl is what the
  postmarketOS port is built on; changing it to make one driver build would
  trade a known-good base for an unvalidated one. If the driver cannot be built
  on musl, the report says so and the path stops there -- the decision to move
  the whole rootfs belongs to whoever owns the port, not to a build script.

HOW TO ANSWER IT ON THE MACHINE
  scripts/hardware/build-libva-mtk.sh --check     prerequisites, ABI, patch
  scripts/hardware/build-libva-mtk.sh --build --patch /path/to/mm21.patch
  scripts/hardware/build-libva-mtk.sh --test      does it load and bind

  If --build fails, the message is the answer to this question. Send it back
  rather than working around it.
TXT
}

case "$MODE" in
	explain) cmd_explain ;;
	check) cmd_check ;;
	build) cmd_build ;;
	test)  cmd_test ;;
esac

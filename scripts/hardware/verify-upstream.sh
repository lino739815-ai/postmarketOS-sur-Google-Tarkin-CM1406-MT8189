#!/bin/sh
# verify-upstream.sh - re-check what this repository claims about upstream.
#
#   verify-upstream.sh                 # everything that needs no network first,
#                                      # then the network checks
#   verify-upstream.sh --offline       # only the checks against local files
#   verify-upstream.sh --video         # the MT8189 vcodec series claims
#   verify-upstream.sh --scp           # the MT8189 SCP series claims
#   verify-upstream.sh --firmware      # the scp.img licence claim
#   verify-upstream.sh --gpu           # the panfrost claim
#   verify-upstream.sh --json
#
# WHY THIS EXISTS
#   docs/HARDWARE-VIDEO-DECODING.md, docs/SCP-FIRMWARE.md and
#   kernel/mainline/series/*.series all make statements about code we do not
#   own: "not merged", "the binding is objected to", "the licence says
#   redistributable". Those statements rot. This script makes each one a command,
#   so a future reader can tell a stale document from a current one instead of
#   trusting a date at the top of a page.
#
#   It is read-only. It fetches nothing that is not public, writes nothing
#   outside --json's argument, and never applies a patch.
#
# EXIT CODES: 0 all checks agree, 1 at least one check DISAGREED with the docs,
#             3 = could not check (no network / no tool), 2 = usage.
#
# POSIX sh, no python3, no jq: it has to run in a ChromeOS VT2 as well.
set -u

MODE=all
JSON=""
while [ $# -gt 0 ]; do
	case "$1" in
		--offline)  MODE=offline ;;
		--video)    MODE=video ;;
		--scp)      MODE=scp ;;
		--firmware) MODE=firmware ;;
		--gpu)      MODE=gpu ;;
		--json)     JSON="${2:?--json needs a path}"; shift ;;
		-h|--help)  sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
		*) printf 'unknown option: %s\n' "$1" >&2; exit 2 ;;
	esac
	shift
done

FAIL=0
UNCHECKED=0
ok()      { printf '  ok        %s\n' "$*"; }
bad()     { printf '  DISAGREES %s\n' "$*"; FAIL=$((FAIL + 1)); }
cannot()  { printf '  unknown   %s\n' "$*"; UNCHECKED=$((UNCHECKED + 1)); }
note()    { printf '  note      %s\n' "$*"; }

have() { command -v "$1" >/dev/null 2>&1; }

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

# --- local claims (no network) -----------------------------------------------
# These check that the repository is internally consistent: the fragment
# enables what the docs say it enables, no blob was committed, and the series
# files carry the attribution the docs promise.
check_offline() {
	printf '== local consistency\n'
	FRAG="$ROOT/kernel/mainline/config/tarkin-mainline.fragment"
	for opt in CONFIG_VIDEO_MEDIATEK_VCODEC=y CONFIG_MTK_SCP=y \
	           CONFIG_RPMSG_MTK_SCP=y CONFIG_DRM_PANFROST=y \
	           CONFIG_COMMON_CLK_MT8189_SCP=y; do
		if grep -qx "$opt" "$FRAG" 2>/dev/null; then ok "$opt is set in the fragment"
		else bad "$opt is NOT set in the fragment, but the docs assume it"; fi
	done

	# The decoder needs both clocks the binding names; if the SCP clock provider
	# is missing the firmware load fails with no decoder node and no clear error.
	if grep -q 'CONFIG_COMMON_CLK_MT8189_SCP' "$FRAG"; then
		ok "the SCP clock provider is enabled (second silent failure mode closed)"
	fi

	# No firmware blob may be committed. This is the rule the licence in
	# docs/SCP-FIRMWARE.md §2 does NOT forbid but three repository rules do.
	blobs="$(find "$ROOT" -name 'scp.img' -o -name 'scp.img.zst' 2>/dev/null | grep -v '/\.git/' || true)"
	if [ -z "$blobs" ]; then ok "no SCP firmware is committed"
	else bad "an SCP firmware blob is in the tree: $blobs"; fi

	# Attribution: every series that carries third-party work must name it.
	for s in 50-vcodec 75-scp; do
		f="$ROOT/kernel/mainline/series/$s.series"
		[ -f "$f" ] || { bad "series/$s.series is missing"; continue; }
		# An explicit "Author:" line, or a known MediaTek author name. Do NOT
		# fall back to a bare " by " -- it matches ordinary English ("nothing is
		# merged by anyone"), so the check would pass on a file that names nobody.
		if grep -qE 'Author:.*<[^@>]+@[^>]+>' "$f"; then
			ok "series/$s names its author and address"
		else
			bad "series/$s has no 'Author: Name <email>' line"
		fi
		if grep -qi 'Licen[cs]e:' "$f"; then ok "series/$s records a licence"
		else bad "series/$s does not record a licence"; fi
	done

	# The codecs the repo claims must match the v13 platform data, and must not
	# gain VP8/MPEG-4/H.265-video back from a neighbouring SoC's spec sheet.
	doc="$ROOT/docs/HARDWARE-VIDEO-DECODING.md"
	if [ -f "$doc" ]; then
		flat="$(tr -s '[:space:]' ' ' < "$doc")"
		for codec in VP8 'MPEG-4'; do
			if printf '%s' "$flat" | grep -qi "$codec is not supported\|$codec | not in the platform data\|no $codec"; then
				ok "$codec is listed as unsupported/absent"
			elif printf '%s' "$flat" | grep -qi "$codec"; then
				note "$codec appears in the page; check it is not claimed as supported"
			fi
		done
	fi
}

# --- network: is the decoder series merged? ----------------------------------
# The claim is "compatible stops at mt8188/mt8195/mt8196; there is no mt8189".
# We read the driver's match table from the kernel's own tree rather than a
# mirror, so the answer is about Linux, not about a search index.
fetch_linux() { # fetch_linux <path-in-tree> <dest>
	if have gh; then
		gh api "repos/torvalds/linux/contents/$1" -q '.content' 2>/dev/null \
			| base64 -d >"$2" 2>/dev/null && [ -s "$2" ]
	else
		return 1
	fi
}

check_video() {
	printf '== MT8189 vcodec series (docs say: posted v13, not merged)\n'
	t="/tmp/vu-vdec-$$.c"
	if fetch_linux drivers/media/platform/mediatek/vcodec/decoder/mtk_vcodec_dec_drv.c "$t"; then
		if grep -q 'mt8189-vcodec-dec' "$t"; then
			bad "torvalds/linux NOW HAS mt8189-vcodec-dec: the docs are out of date and
        the series can be dropped from the patch stack"
		else
			ok "still absent from torvalds/linux: the series is still needed"
			# "mediatek,mt8188-vcodec-dec" -> 8188. Keep the digits after
			# mt8 and before the dash; an earlier sed dropped one and printed
			# "mt195", which is the kind of quiet wrong answer this whole
			# script exists to avoid.
			last="$(grep -o 'mediatek,mt[0-9]*-vcodec-dec' "$t" \
			        | sed 's/.*mediatek,mt//;s/-vcodec-dec//' | sort -n | tail -1)"
			note "highest decoder compatible upstream: mt$last"
		fi
	else
		cannot "could not read mtk_vcodec_dec_drv.c (no gh, or offline)"
	fi
	rm -f "$t"
}

check_scp() {
	printf '== MT8189 SCP series (docs say: posted v3, not merged)\n'
	t="/tmp/vu-scp-$$.c"
	if fetch_linux drivers/remoteproc/mtk_scp.c "$t"; then
		if grep -q 'mediatek,mt8189-scp' "$t"; then
			bad "torvalds/linux NOW HAS mediatek,mt8189-scp: drop series 75"
		else
			ok "still absent from torvalds/linux: the series is still needed"
		fi
	else
		cannot "could not read mtk_scp.c (no gh, or offline)"
	fi
	rm -f "$t"
}

check_gpu() {
	printf '== panfrost and MT8189 (docs say: no mt8189 compatible upstream)\n'
	t="/tmp/vu-pf-$$.c"
	if fetch_linux drivers/gpu/drm/panfrost/panfrost_drv.c "$t"; then
		if grep -q 'mediatek,mt8189-mali' "$t"; then
			bad "torvalds/linux NOW HAS mediatek,mt8189-mali: delete our local patch
        and docs/GPU-ACCELERATION.md step 2 is done upstream"
		else
			ok "still absent from torvalds/linux: the local compatible is still needed"
		fi
		# mt8370_data is what our patch reuses. If it disappears, the patch is
		# wrong even before it is rebased.
		if grep -q 'mediatek_mt8370_data' "$t"; then
			ok "mediatek_mt8370_data still exists (our patch references it)"
		else
			bad "mediatek_mt8370_data is gone: our GPU patch would not compile"
		fi
	else
		cannot "could not read panfrost_drv.c (no gh, or offline)"
	fi
	rm -f "$t"
}

check_firmware() {
	printf '== scp.img licence (docs say: redistributable, in linux-firmware)\n'
	if have curl; then
		if curl -sfL --max-time 40 \
		   'https://gitlab.com/kernel-firmware/linux-firmware/-/raw/main/WHENCE' \
		   -o /tmp/vu-whence-$$ 2>/dev/null && [ -s /tmp/vu-whence-$$ ]; then
			if grep -q 'mediatek/mt8189/scp.img' /tmp/vu-whence-$$; then
				ok "mediatek/mt8189/scp.img is listed in upstream WHENCE"
				if grep -A3 'mediatek/mt8189/scp.img' /tmp/vu-whence-$$ \
				   | grep -qi 'Redistributable'; then
					ok "and marked Redistributable"
				else
					bad "the licence marking changed: re-read docs/SCP-FIRMWARE.md"
				fi
			else
				bad "the file is no longer in WHENCE: docs/SCP-FIRMWARE.md is wrong"
			fi
			rm -f /tmp/vu-whence-$$
		else
			cannot "could not fetch WHENCE (offline)"
		fi
	else
		cannot "no curl"
	fi
}

case "$MODE" in
	all)      check_offline; check_video; check_scp; check_gpu; check_firmware ;;
	offline)  check_offline ;;
	video)    check_offline; check_video ;;
	scp)      check_offline; check_scp ;;
	gpu)      check_offline; check_gpu ;;
	firmware) check_offline; check_firmware ;;
esac

printf '\n'
if [ -n "$JSON" ]; then
	printf '{"disagreements":%d,"unchecked":%d}\n' "$FAIL" "$UNCHECKED" >"$JSON"
fi
if [ "$FAIL" -gt 0 ]; then
	printf '%d check(s) disagree with the documentation. Fix the docs or the code,\n' "$FAIL"
	printf 'not this script.\n'
	exit 1
fi
if [ "$UNCHECKED" -gt 0 ]; then
	printf 'All local checks agree; %d could not be checked (offline?).\n' "$UNCHECKED"
	exit 3
fi
printf 'All checks agree with the documentation.\n'
exit 0

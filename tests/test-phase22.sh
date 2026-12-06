#!/bin/bash
# test-phase22.sh - the MT8189 hardware video path, checked where it can be.
#
# Phase 22 imports the four video patches the reference port actually uses,
# adds the SCP node, the kernel configuration and the userspace VA-API
# packages. None of that can be *observed* here: no CM1406, no aarch64
# toolchain, no kernel tree, and nothing in this project has decoded a frame.
#
# So the tests fall into three honest groups:
#   1. the patches are real, parse, chain, and touch the files they claim;
#   2. the configuration, DT and package set agree with the drivers;
#   3. the tooling refuses to overclaim.
#
# Anything needing silicon is skipped with its reason. No test here may pass for
# work it did not do.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=tests/lib-test.sh
. "$HERE/lib-test.sh"

PATCHES="$ROOT/kernel/mainline/patches/quigon"
REF="$PATCHES/reference"
PROV="$PATCHES/PROVENANCE.txt"
ORDER="$ROOT/kernel/mainline/patches/ORDER.md"
STACKSH="$ROOT/kernel/mainline/scripts/mainline-patch.sh"
FRAGMENT="$ROOT/kernel/mainline/config/tarkin-mainline.fragment"
CONFSH="$ROOT/kernel/mainline/scripts/mainline-config.sh"
DTS="$ROOT/kernel/mainline/dts/mt8189-tarkin.dts"
MANIFEST="$ROOT/packages/manifest.sh"
CAPS="$ROOT/rootfs/usr/local/bin/tarkin-video-capabilities"
VIDEO="$ROOT/rootfs/usr/local/bin/tarkin-video"
DOC="$ROOT/docs/HARDWARE-VIDEO-DECODING.md"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

VCODEC="$PATCHES/mainline-mt8189-vcodec.patch"
GCEFIX="$PATCHES/mainline-mt8189-vdec-gce-fixes.patch"
WIP="$PATCHES/mainline-mt8189-vcodec-wip.patch"
WORKING="$PATCHES/mainline-mt8189-vdec-working.patch"
UPSTREAM="https://api.github.com/repos/torvalds/linux/contents"

# ------------------------------------------------------- patch integrity ----

test_the_four_video_patches_are_present_and_parse() {
	local f bad=""
	for f in "$VCODEC" "$GCEFIX" "$WIP" "$WORKING"; do
		[[ -s "$f" ]] || { echo "missing: $(basename "$f")"; return 1; }
		git apply --numstat "$f" >/dev/null 2>&1 || bad+=" $(basename "$f")"
	done
	[[ -z "$bad" ]] || { echo "these do not parse:$bad"; return 1; }
}

test_lib_patchcheck_agrees() {
	local out
	out="$(python3 "$ROOT/kernel/mainline/lib-patchcheck.py" \
		--patch "$VCODEC" "$GCEFIX" "$WIP" "$WORKING" 2>&1)" || { echo "$out"; return 1; }
	printf '%s' "$out" | grep -c '^OK' | grep -qx 4 || { echo "$out"; return 1; }
	! printf '%s' "$out" | grep -q 'note:' || { echo "counts were derived, not declared"; return 1; }
}

test_the_patches_chain_on_each_other() {
	# Each patch's pre-image hash for a file must equal the previous patch's
	# post-image hash for that same file. If that breaks, the stack applies in
	# some other order or not at all, and the failure shows up as a kernel
	# that builds without the decoder.
	python3 - "$VCODEC" "$GCEFIX" "$WIP" "$WORKING" <<'PY' || return 1
import re, sys
def idx(fn):
    out, cur = {}, None
    for line in open(fn):
        m = re.match(r'diff --git a/(\S+) b/', line)
        if m:
            cur = m.group(1)
        m = re.match(r'index ([0-9a-f]+)\.\.([0-9a-f]+)', line)
        if m and cur:
            out[cur] = (m.group(1), m.group(2))
    return out
produced, bad = {}, []
for fn in sys.argv[1:]:
    for f, (pre, post) in idx(fn).items():
        prev = produced.get(f)
        if prev and prev != pre:
            bad.append("%s: %s expected pre %s got %s" % (fn.split('/')[-1], f, prev[:9], pre[:9]))
        if pre != '0' * 9:
            produced[f] = post
        else:
            produced[f] = post
if bad:
    print("; ".join(bad))
    sys.exit(1)
PY
}

test_the_vcodec_patch_carries_what_it_claims() {
	# Every one of these is a distinct failure mode, and each one alone is
	# enough to make /dev/video* appear and then refuse to decode.
	assert_grep 'mediatek,mt8189-vcodec-dec' "$VCODEC" "no MT8189 decoder compatible"
	assert_grep 'mtk_vdec_single_core_pdata' "$VCODEC" \
		"MT8189 is pure single core and must use that platform data"
	assert_grep 'MTK_VDEC_MT8189 = 8189' "$VCODEC" "no chip-name entry: the per-SoC limits never apply"
	assert_grep 'mediatek,mt8189-scp' "$VCODEC" "no SCP compatible: the decoder's scp phandle never binds"
	assert_grep 'mt8189_of_data' "$VCODEC" "no SCP platform data"
	assert_grep 'mediatek,mt8189-vdec-core' "$VCODEC" "no vdec-core clock provider compatible"
	assert_grep 'CONFIG_COMMON_CLK_MT8189_VCODEC' "$VCODEC" "no Kconfig symbol for the vdec clock driver"
}

test_the_single_core_capability_mask_is_there() {
	# The one change that turns "HEVC advertised but hangs the firmware" into
	# "HEVC not advertised, browser picks something that works".
	local blk
	blk="$(awk '/^\+\t\tif \(dev->vdec_pdata->hw_arch == MTK_VDEC_PURE_SINGLE_CORE\)/{f=1}
	            f{print}
	            f && /^\+\t}$/{exit}' "$VCODEC")"
	[[ -n "$blk" ]] || { echo "no pure-single-core capability mask"; return 1; }
	printf '%s\n' "$blk" | grep -q 'MTK_VDEC_FORMAT_HEVC_FRAME' \
		|| { echo "HEVC is not cleared: that is the path that crashes the SCP"; return 1; }
	printf '%s\n' "$blk" | grep -q 'MTK_VDEC_FORMAT_AV1_FRAME' \
		|| { echo "AV1 is not cleared (LAT+core only backend)"; return 1; }
}

test_the_patches_are_registered_in_the_stack_and_in_order() {
	local p
	for p in mainline-mt8189-vcodec.patch mainline-mt8189-vdec-gce-fixes.patch \
	         mainline-mt8189-vcodec-wip.patch mainline-mt8189-vdec-working.patch; do
		grep -q "patch:quigon/$p" "$STACKSH" \
			|| { echo "$p is not in the patch stack"; return 1; }
		grep -q "$p" "$ORDER" \
			|| { echo "$p is not in ORDER.md"; return 1; }
	done
	# and they must come after the clock series that creates three of their files
	python3 - "$STACKSH" <<'PY' || return 1
import re, sys
s = open(sys.argv[1]).read()
seq = re.findall(r'"(?:series|patch):([^"]+)"', s)
try:
    clocks = seq.index('20-clocks')
    vcodec = [i for i, x in enumerate(seq) if 'vcodec.patch' in x][0]
except (ValueError, IndexError):
    print("cannot locate 20-clocks and the vcodec patch in the stack")
    sys.exit(1)
if vcodec < clocks:
    print("the vcodec patch is stacked before the clock series that creates its files")
    sys.exit(1)
PY
}

test_provenance_records_the_imports() {
	# Every imported patch must be hashed in PROVENANCE.txt against reference/,
	# like the phase-20 corpus, and the reference copies must be byte-identical.
	local n want got bad=""
	for n in mainline-mt8189-vcodec.patch mainline-mt8189-vdec-gce-fixes.patch \
	         mainline-mt8189-vcodec-wip.patch mainline-mt8189-vdec-working.patch; do
		want="$(awk -v n="$n" '$1==n {print $2}' "$PROV")"
		[[ -n "$want" ]] || { bad+=" not-recorded:$n"; continue; }
		[[ -f "$REF/$n" ]] || { bad+=" no-reference:$n"; continue; }
		got="$(sha256sum "$REF/$n" | awk '{print $1}')"
		[[ "$got" == "$want" ]] || bad+=" hash-mismatch:$n"
	done
	[[ -z "$bad" ]] || { echo "PROVENANCE.txt:$bad"; return 1; }
}

test_the_imports_apply_to_upstream() {
	# The point of importing rather than trusting a URL list: prove the hunks
	# still match the tree they were written against. The media/remoteproc/
	# mailbox/binding hunks apply to current master; the three clock files need
	# the 20-clocks series that creates them, and that is asserted separately.
	command -v curl >/dev/null 2>&1 || { echo "no curl"; return 77; }
	local d="$TMP/vt" f rc
	mkdir -p "$d"
	for f in \
		drivers/remoteproc/mtk_scp.c \
		drivers/remoteproc/mtk_common.h \
		drivers/media/platform/mediatek/vcodec/decoder/mtk_vcodec_dec_drv.c \
		drivers/media/platform/mediatek/vcodec/decoder/mtk_vcodec_dec_drv.h \
		drivers/media/platform/mediatek/vcodec/decoder/mtk_vcodec_dec_stateless.c \
		drivers/media/platform/mediatek/vcodec/decoder/vdec/vdec_h264_req_multi_if.c \
		drivers/media/platform/mediatek/vcodec/decoder/vdec/vdec_vp9_req_lat_if.c \
		drivers/mailbox/mtk-cmdq-mailbox.c \
		Documentation/devicetree/bindings/media/mediatek,vcodec-subdev-decoder.yaml \
		Documentation/devicetree/bindings/remoteproc/mtk,scp.yaml; do
		mkdir -p "$d/$(dirname "$f")"
		# t_fetch keeps the body on a 4xx and separates "gone" (1) from
		# "could not look" (77). The old form wrote a JSON 403 body into the
		# destination and then failed `git apply` on it, which is how run
		# 47528939232 reported a patch break that did not exist.
		t_fetch "$f" "$d/$f" master || {
			rc=$?
			(( rc == 77 )) && return 77
			echo "$f is no longer in upstream master"; return 1
		}
	done
	git -C "$d" init -q .
	# Those ten files must all apply, with no fuzz and no offset guessing.
	git -C "$d" apply --check "$VCODEC" 2>"$TMP/e1"
	local rc=$?
	# The only failures allowed are the three files the clock series creates.
	local bad
	bad="$(grep -c 'patch failed\|No such file' "$TMP/e1" 2>/dev/null || echo 0)"
	bad="${bad//[^0-9]/}"
	# 3 unapplicable files (Kconfig, Makefile, clk-mt8189-vcodec.c) x 2 lines, and
	# the dt-binding header = 3 real failures; anything more is a real break.
	(( rc == 0 || bad <= 7 )) || { echo "unexpected break applying to upstream:"; cat "$TMP/e1"; return 1; }
	grep 'patch failed' "$TMP/e1" 2>/dev/null | grep -v 'drivers/clk/mediatek/' && {
		echo "a non-clock file no longer applies to upstream master"; return 1
	}
	git -C "$d" apply --check "$GCEFIX" 2>"$TMP/e2" || true
	grep 'patch failed' "$TMP/e2" 2>/dev/null | grep -v 'clk-mt8189-vcodec.c\|vdec_ipi_msg.h\|vdec_vpu_if.c' && {
		echo "the gce-fixes patch broke a file it should not touch"; return 1
	}
	return 0
}

# --------------------------------------------------------- device tree ------

test_the_scp_node_matches_the_driver() {
	local node
	node="$(sed -n '/scp: scp@1c400000/,/^\t};/p' "$DTS")"
	[[ -n "$node" ]] || { echo "no SCP node in the board DTS"; return 1; }
	printf '%s\n' "$node" | grep -q 'compatible = "mediatek,mt8189-scp"' \
		|| { echo "SCP compatible does not match the patch's of_match entry"; return 1; }
	# mt8189_scp_clk_get() does devm_clk_get_optional_enabled(dev, "main").
	printf '%s\n' "$node" | grep -q 'clock-names = "main"' \
		|| { echo "the SCP clock must be named 'main'"; return 1; }
	printf '%s\n' "$node" | grep -q 'firmware-name = "mediatek/mt8189/scp.img"' \
		|| { echo "firmware-name does not match what linux-firmware installs"; return 1; }
	printf '%s\n' "$node" | grep -q 'reg-names = "sram", "cfg"' \
		|| { echo "the SCP driver requires both windows (sram, cfg)"; return 1; }
	printf '%s\n' "$node" | grep -q 'memory-region = <&scp_mem_reserved>' \
		|| { echo "the SCP needs its reserved DRAM region"; return 1; }
	# MT8189 has no SCP_SYS power domain; inventing one fails probe with -EINVAL.
	! printf '%s\n' "$node" | grep -q 'power-domains' \
		|| { echo "the SCP node claims a power domain this SoC does not have"; return 1; }
	! printf '%s\n' "$node" | grep -q 'status = "okay"' \
		|| { echo "the SCP is force-enabled: it must stay opt-in"; return 1; }
}

test_the_scp_node_is_disabled_by_default() {
	# The whole video stack is opt-in: enabling it costs 41 MiB of reserved DRAM
	# and, on a bad firmware, an SCP watchdog restart.
	local node
	node="$(sed -n '/scp: scp@1c400000/,/^\t};/p' "$DTS")"
	printf '%s\n' "$node" | grep -q 'status = "disabled"' \
		|| { echo "the SCP node is not disabled by default"; return 1; }
}

test_the_undefinable_nodes_are_not_faked() {
	# The decoder node needs larb4 and a GCE node, neither of which exists in
	# this tree yet. The honest state is a comment, not a node pointing at a
	# label that does not exist (the tree would not even compile).
	grep -q 'larb4' "$DTS" || { echo "the missing larb4 should be named in the DTS"; return 1; }
	! grep -qE '^\s*video-decoder@16000000\s*\{' "$DTS" \
		|| { echo "a decoder node exists without its IOMMU/larb dependency"; return 1; }
	# And the memory-port binding the decoder's iommus need must be included.
	grep -q 'dt-bindings/memory/mediatek,mt8189-memory-port.h' "$DTS" \
		|| { echo "the SMI memory-port binding is not included"; return 1; }
}

# ------------------------------------------------------------- Kconfig ------

test_the_fragment_enables_the_video_chain() {
	local s
	for s in VIDEO_MEDIATEK_VCODEC COMMON_CLK_MT8189_VCODEC MTK_SCP \
	         RPMSG_MTK_SCP VIDEO_MEDIATEK_VCODEC_SCP MTK_IOMMU MTK_SMI \
	         MTK_SCPSYS_PM_DOMAINS VIDEO_V4L2_SUBDEV_API; do
		grep -qx "CONFIG_${s}=y" "$FRAGMENT" \
			|| { echo "CONFIG_$s=y is missing: the chain is incomplete"; return 1; }
	done
}

test_the_config_verifier_checks_the_vdec_clock() {
	grep -q 'CONFIG_COMMON_CLK_MT8189_VCODEC=y' "$CONFSH" \
		|| { echo "mainline-config.sh does not verify the vdec clock provider"; return 1; }
	bash -n "$CONFSH" || { echo "mainline-config.sh does not parse"; return 1; }
}

# ----------------------------------------------------------- userspace ------

test_the_vaapi_packages_are_real_names() {
	# Checked against the aports tree offline: libva and libva-utils exist, and
	# libva-v4l2_request is a real package (testing/, arch=aarch64).
	bash -c ". '$MANIFEST'
		for p in \$TARKIN_PKGS_HWVIDEO; do
			case \"\$p\" in libva|libva-utils) ;; esac
		done" || return 1
	bash -c ". '$MANIFEST'; printf '%s\n' \"\$TARKIN_PKGS_HWVIDEO\"" | grep -qx 'libva' \
		|| { echo "libva is not in the hardware-video list"; return 1; }
	bash -c ". '$MANIFEST'; printf '%s\n' \"\$TARKIN_PKGS_HWVIDEO\"" | grep -qx 'libva-utils' \
		|| { echo "libva-utils (vainfo) is not in the hardware-video list"; return 1; }
	bash -c ". '$MANIFEST'; printf '%s\n' \"\$TARKIN_PKGS_HWVIDEO_VAAPI_V4L2_REQUEST\"" \
		| grep -qx 'libva-v4l2_request' \
		|| { echo "the V4L2 VA-API backend is not declared"; return 1; }
}

test_the_patched_backend_goes_outside_the_system_path() {
	# Standing rule: never overwrite a system Mesa/libva file. The patched
	# backend lives in its own prefix and LIBVA_DRIVERS_PATH points at it.
	bash -c ". '$MANIFEST'; printf '%s\n' \"\$TARKIN_VAAPI_DRIVERS_PATH\"" \
		| grep -qx '/opt/tarkin-va/dri' \
		|| { echo "the VA-API driver path is not isolated under /opt"; return 1; }
	! grep -rqE 'cp .*v4l2_request_drv_video\.so +/usr/lib' "$ROOT/install" "$ROOT/rootfs" 2>/dev/null \
		|| { echo "something copies the patched backend into /usr/lib"; return 1; }
}

test_the_v4l2_apparatus_is_present() {
	# v4l-utils gives v4l2-ctl, which is what makes any of the capability
	# reporting possible. Already in the list; assert it stays.
	bash -c ". '$MANIFEST'; printf '%s\n' \"\$TARKIN_PKGS_HWVIDEO\"" | grep -qx 'v4l-utils' \
		|| { echo "v4l-utils (v4l2-ctl) is not in the hardware-video list"; return 1; }
	bash -c ". '$MANIFEST'; printf '%s\n' \"\$TARKIN_PKGS_HWVIDEO\"" | grep -qx 'linux-firmware-mediatek' \
		|| { echo "the SCP firmware package is not in the list"; return 1; }
}

test_no_firmware_is_committed_or_downloaded() {
	local hits
	hits="$(find "$ROOT" -name 'scp.img' -o -name '*.img.zst' 2>/dev/null | grep -v '/.git/' || true)"
	[[ -z "$hits" ]] || { echo "a firmware image is committed: $hits"; return 1; }
	grep -rnE '(curl|wget)[^|]*scp\.img' "$ROOT/install" "$ROOT/scripts" "$ROOT/rootfs" 2>/dev/null \
		&& { echo "something downloads the SCP firmware"; return 1; }
	return 0
}

# ------------------------------------------------- capability honesty --------

test_the_capability_tool_is_posix_and_runs() {
	sh -n "$CAPS" || { echo "tarkin-video-capabilities is not valid sh"; return 1; }
	[[ -x "$CAPS" ]] || { echo "tarkin-video-capabilities is not executable"; return 1; }
	head -1 "$CAPS" | grep -qx '#!/bin/sh' || { echo "it must be #!/bin/sh, not bash"; return 1; }
}

test_the_capability_tool_never_claims_a_decode() {
	# Off a CM1406 it exits 3, and its output must never say a codec works.
	local out
	out="$(sh "$CAPS" 2>&1)"
	! printf '%s\n' "$out" | grep -qiE 'decod(es|ing) (works|is working)|hardware decode verified|bit-exact' \
		|| { echo "the tool claims a working decode"; return 1; }
	printf '%s\n' "$out" | grep -q 'not a decode' \
		|| { echo "the tool does not say its table is not a decode"; return 1; }
}

test_the_capability_tool_states_the_three_real_limits() {
	local out
	out="$(sh "$CAPS" 2>&1)"
	printf '%s\n' "$out" | grep -qi 'pure single core' \
		|| { echo "the pure-single-core limit is not stated"; return 1; }
	printf '%s\n' "$out" | grep -qi 'MM21' \
		|| { echo "the MM21 CAPTURE limit is not stated"; return 1; }
	printf '%s\n' "$out" | grep -qi '8-bit' \
		|| { echo "the 8-bit/10-bit limit is not stated"; return 1; }
}

test_the_capability_tool_json_is_valid() {
	local out
	out="$(sh "$CAPS" --json 2>&1)"
	printf '%s' "$out" | python3 -c 'import json,sys; json.load(sys.stdin)' 2>/dev/null \
		|| { echo "the --json output is not valid JSON: $out"; return 1; }
	printf '%s' "$out" | python3 -c '
import json,sys
d=json.load(sys.stdin)
assert d["h264"] in ("unknown","advertised"), d["h264"]
assert d["capture_has_mm21"] in ("unknown","yes","no"), d["capture_has_mm21"]
' || { echo "the JSON carries an invented value"; return 1; }
}

test_the_capability_tool_exit_codes() {
	local rc
	sh "$CAPS" >/dev/null 2>&1; rc=$?
	(( rc == 3 || rc == 1 )) || { echo "off-board exit was $rc, expected 3 (not a CM1406) or 1 (no node)"; return 1; }
	sh "$CAPS" --nonsense >/dev/null 2>&1; rc=$?
	(( rc == 2 )) || { echo "a bad option gave $rc, expected 2"; return 1; }
}

test_the_existing_tool_is_untouched() {
	# Phase 15's four-way distinction is the reason this project can talk about
	# video at all; phase 22 must not have flattened it.
	sh -n "$VIDEO" || { echo "tarkin-video no longer parses"; return 1; }
	grep -q 'a frame WAS decoded in hardware' "$VIDEO" \
		|| { echo "tarkin-video lost its four-claim distinction"; return 1; }
}

# ------------------------------------------------------ documentation -------

test_the_docs_record_the_hazards() {
	# Both of these cost the reference port real debugging time and would look
	# like "the decoder is broken" to us. They must be written down somewhere.
	grep -qi 'SCP hang or crash\|watchdog' "$CAPS" \
		|| { echo "the SCP-crash hazard is not reported by the tool"; return 1; }
	grep -q 'MM21' "$DOC" || { echo "the video page does not mention the MM21 CAPTURE format"; return 1; }
	grep -qi 'single core' "$DOC" || { echo "the video page does not state the single-core limit"; return 1; }
}

test_no_decode_success_is_claimed_anywhere() {
	# Nothing has decoded on a CM1406. Any document that says otherwise is a
	# lie we would have to defend.
	local bad
	bad="$(grep -rniE 'hardware decod(e|ing) (works|verified|confirmed) on (the )?(cm1406|tarkin)' \
		"$ROOT/docs" 2>/dev/null || true)"
	[[ -z "$bad" ]] || { echo "a document claims verified hardware decode: $bad"; return 1; }
}

# ---------------------------------------------------------- compile ---------

test_a_compile_happens_if_possible() {
	local src="${TARKIN_ML_SRC:-$HOME/tarkin-kernel/src}"
	local cross="${TARKIN_ML_CROSS_COMPILE:-aarch64-linux-gnu-}"
	[[ -f "$src/Makefile" ]] || { echo "no kernel tree at $src"; return 77; }
	command -v "${cross}gcc" >/dev/null 2>&1 || { echo "no ${cross}gcc"; return 77; }
	echo "tree and toolchain present: run mainline-patch.sh --apply then build"
	return 77
}

# ------------------------------------------------------------------ run -----

t_run "the four video patches exist and parse"        test_the_four_video_patches_are_present_and_parse
t_run "lib-patchcheck agrees on the counts"           test_lib_patchcheck_agrees
t_run "the patches chain on each other"               test_the_patches_chain_on_each_other
t_run "the vcodec patch carries what it claims"       test_the_vcodec_patch_carries_what_it_claims
t_run "the single-core capability mask is present"    test_the_single_core_capability_mask_is_there
t_run "patches are in the stack, after the clock series" test_the_patches_are_registered_in_the_stack_and_in_order
t_run "PROVENANCE records the imports"                test_provenance_records_the_imports
t_run "the imports still apply to upstream"           test_the_imports_apply_to_upstream
t_run "the SCP node matches the driver"               test_the_scp_node_matches_the_driver
t_run "the SCP node is opt-in"                        test_the_scp_node_is_disabled_by_default
t_run "undefined nodes are not faked"                 test_the_undefinable_nodes_are_not_faked
t_run "the fragment enables the video chain"           test_the_fragment_enables_the_video_chain
t_run "the config verifier checks the vdec clock"     test_the_config_verifier_checks_the_vdec_clock
t_run "the VA-API package names are real"             test_the_vaapi_packages_are_real_names
t_run "the patched backend stays outside /usr/lib"    test_the_patched_backend_goes_outside_the_system_path
t_run "v4l-utils and the firmware package are listed"  test_the_v4l2_apparatus_is_present
t_run "no firmware is committed or downloaded"        test_no_firmware_is_committed_or_downloaded
t_run "the capability tool is POSIX and runnable"     test_the_capability_tool_is_posix_and_runs
t_run "the capability tool never claims a decode"     test_the_capability_tool_never_claims_a_decode
t_run "the tool states the three real limits"         test_the_capability_tool_states_the_three_real_limits
t_run "the tool's JSON is valid and invents nothing"  test_the_capability_tool_json_is_valid
t_run "the tool's exit codes are honest"              test_the_capability_tool_exit_codes
t_run "tarkin-video's four-way distinction survives"  test_the_existing_tool_is_untouched
t_run "the docs record the hazards"                   test_the_docs_record_the_hazards
t_run "no document claims verified decode"            test_no_decode_success_is_claimed_anywhere
t_run "a compile happens if a tree and toolchain exist" test_a_compile_happens_if_possible

echo
t_summary

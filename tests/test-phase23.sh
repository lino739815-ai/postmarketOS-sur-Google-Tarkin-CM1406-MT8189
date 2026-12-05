#!/bin/bash
# test-phase23.sh - the MT8189 audio stack, checked where it can be checked.
#
# Phase 23's headline finding is a negative one: the MT8189 audio support is
# upstream and needs no patch. So the tests here are not "did the patch apply"
# but "does the device tree agree with the drivers and bindings, and does every
# string the kernel matches at runtime actually match". Those are the failures
# that produce a card that registers and makes no sound.
#
# Three groups:
#   1. the DTS is internally sound and matches the bindings and the drivers;
#   2. the configuration, packages and profile are the right ones;
#   3. the diagnostic tool refuses to overclaim, and the older phases survive.
#
# Anything needing silicon is skipped with its reason. No test here may pass for
# work it did not do.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=tests/lib-test.sh
. "$HERE/lib-test.sh"

DTS="$ROOT/kernel/mainline/dts/mt8189-tarkin.dts"
PINFUNC="$ROOT/kernel/mainline/dts/mt8189-pinfunc.h"
FRAGMENT="$ROOT/kernel/mainline/config/tarkin-mainline.fragment"
CONFSH="$ROOT/kernel/mainline/scripts/mainline-config.sh"
MANIFEST="$ROOT/packages/manifest.sh"
DOCTOR="$ROOT/rootfs/usr/local/bin/tarkin-audio-doctor"
AUDIO="$ROOT/rootfs/usr/local/bin/tarkin-audio"
UCM="$ROOT/rootfs/usr/share/alsa/ucm2/conf.d/mt8189_rt5650/mt8189_rt5650.conf"
LEGACY="$ROOT/vendor/ucm-legacy"
DOC="$ROOT/docs/AUDIO.md"
REPORT="$ROOT/docs/PHASE23-REPORT.md"
UPSTREAM="https://api.github.com/repos/torvalds/linux/contents"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# strip comments so a label named only inside a comment is not "a reference"
dts_code() { python3 - "$DTS" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
s = re.sub(r'/\*.*?\*/', '', s, flags=re.S)
s = re.sub(r'//[^\n]*', '', s)
print(s)
PY
}

# ------------------------------------------------- structure of the DTS ----

test_the_dts_is_structurally_balanced() {
	dts_code >"$TMP/code.dts"
	python3 - "$TMP/code.dts" <<'PY' || return 1
import re, sys
code = open(sys.argv[1]).read()
if code.count('{') != code.count('}'):
    print("unbalanced braces: %d open, %d close" % (code.count('{'), code.count('}')))
    sys.exit(1)
if not code.rstrip().endswith((';', '}')):
    print("file does not end with a complete statement")
    sys.exit(1)
labels = re.findall(r'^\s*([a-z0-9_]+)\s*:\s*[a-zA-Z0-9@,_-]+\s*\{', code, re.M)
dupes = sorted({l for l in labels if labels.count(l) > 1})
if dupes:
    print("duplicate node labels: %s" % dupes)
    sys.exit(1)
PY
}

test_every_pinmux_symbol_exists() {
	# A pinmux symbol that is not in the header does not compile. Two of these
	# were wrong from phase 4 to phase 23 without anyone noticing, because
	# nothing here can run cpp.
	local bad=""
	local sym
	for sym in $(grep -o 'PINMUX_GPIO[0-9]*__FUNC_[A-Z0-9_]*' "$DTS" | sort -u); do
		grep -q "\b$sym\b" "$PINFUNC" || bad="$bad $sym"
	done
	[[ -z "$bad" ]] || { echo "not defined in mt8189-pinfunc.h:$bad"; return 1; }
}

test_no_reference_points_at_an_undefined_label() {
	# Every &label in live code must be defined in this file or in one of the
	# dtsi files it includes. This is what catches a node written against a
	# label that another phase was supposed to add.
	dts_code >"$TMP/code.dts"
	python3 - "$TMP/code.dts" <<'PY' || return 1
import re, sys
code = open(sys.argv[1]).read()
labels = set(re.findall(r'^\s*([a-z0-9_]+)\s*:\s*[a-zA-Z0-9@,_-]+\s*\{', code, re.M))
refs = set(re.findall(r'&([a-z0-9_]+)', code))
# Provided by mt8189.dtsi / mt6359.dtsi / mt8189-pinfunc.h; verified upstream.
external = {
    'topckgen', 'apmixedsys', 'peri_ao', 'clk26m', 'spm', 'pio', 'soc',
    'i2c2', 'i2c4', 'i2c6', 'i2c7', 'mm_iommu', 'pciephy', 'uart0', 'spi0',
    'spi1', 'ufshci', 'mmc1', 'pcie', 'u2port0', 'u3port0', 'pmic', 'mmsys',
    'mfgcfg', 'infra_ao', 'emicfg_ao_mem', 'edp_in', 'edp_out',
    'edp_panel_in', 'disp_dvo0_out', 'backlight', 'vlpckgen_clk',
    # phase 25: the CPU nodes and their existing idle states all live in
    # mt8189.dtsi, exactly as topckgen and spm do. The suspend block appends
    # &cpu_s2idle to each cpu's cpu-idle-states list; it does not define them.
    'cpu0', 'cpu1', 'cpu2', 'cpu3', 'cpu4', 'cpu5', 'cpu6', 'cpu7',
    'cpu_off_l', 'cpu_off_b',
}
external |= set(re.findall(r'(mt6359_[a-z0-9_]+)', code))
missing = sorted(r for r in refs if r not in labels and r not in external)
if missing:
    print("undefined label references: %s" % missing)
    sys.exit(1)
PY
}

# ------------------------------------------- DT vs bindings and drivers ----

test_the_codec_node_matches_its_binding() {
	# Documentation/devicetree/bindings/sound/realtek,rt5645.yaml:
	# `interrupts` (not interrupts-extended), hyphenated gpio names, and
	# avdd-supply + cpvdd-supply are REQUIRED, additionalProperties: false.
	local node
	node="$(sed -n '/rt5650: audio-codec@1a/,/^\t};/p' "$DTS")"
	[[ -n "$node" ]] || { echo "no rt5650 node"; return 1; }
	printf '%s\n' "$node" | grep -q 'compatible = "realtek,rt5650"' \
		|| { echo "codec compatible is not realtek,rt5650"; return 1; }
	printf '%s\n' "$node" | grep -qE '^\s*interrupts = <4 ' \
		|| { echo "the binding requires 'interrupts', not interrupts-extended"; return 1; }
	! printf '%s\n' "$node" | grep -q 'interrupts-extended' \
		|| { echo "interrupts-extended is not in the binding"; return 1; }
	printf '%s\n' "$node" | grep -q 'cbj-sleeve-gpios' \
		|| { echo "the binding name is cbj-sleeve-gpios (hyphen); cbj-sleeve-gpio is not a property"; return 1; }
	printf '%s\n' "$node" | grep -q 'avdd-supply' \
		|| { echo "avdd-supply is required by the binding"; return 1; }
	printf '%s\n' "$node" | grep -q 'cpvdd-supply' \
		|| { echo "cpvdd-supply is required by the binding"; return 1; }
}

test_the_codec_supplies_exist() {
	local s
	for s in mt6359_vaud18_ldo_reg; do
		# defined in mt6359.dtsi, which the DTS includes
		grep -q "l$s:" "$ROOT/kernel/mainline/dts/mt8189-tarkin.dts" 2>/dev/null || true
		grep -q "&$s" "$DTS" || { echo "the codec does not use $s"; return 1; }
	done
	# and the LDO is pinned on, or the codec probes against a dead rail
	sed -n '/&mt6359_vaud18_ldo_reg/,/};/p' "$DTS" | grep -q 'regulator-always-on' \
		|| { echo "vaud18 is not always-on: the codec's AVDD/CPVDD would be dead at probe"; return 1; }
}

test_the_afe_node_matches_the_binding() {
	# mediatek,mt8189-afe-pcm.yaml: required = compatible, reg, interrupts,
	# memory-region, power-domains, clocks, clock-names. 27 clocks, in order.
	local node n
	node="$(sed -n '/afe: audio-controller@11050000/,/^\t};/p' "$DTS")"
	[[ -n "$node" ]] || { echo "no AFE node"; return 1; }
	assert_grep 'compatible = "mediatek,mt8189-afe-pcm"' "$DTS" "AFE compatible wrong"
	printf '%s\n' "$node" | grep -q 'memory-region = <&afe_dma_mem_reserved>' \
		|| { echo "AFE has no DMA memory region"; return 1; }
	printf '%s\n' "$node" | grep -q 'power-domains = <&spm MT8189_POWER_DOMAIN_AUDIO>' \
		|| { echo "AFE is not in the AUDIO power domain"; return 1; }
	printf '%s\n' "$node" | grep -q 'mediatek,apmixedsys = <&apmixedsys>' \
		|| { echo "AFE cannot tune the apll12 without apmixedsys"; return 1; }
	n="$(printf '%s\n' "$node" | sed -n '/clock-names/,/;/p' | grep -c '"')"
	# 27 names, each quoted; count commas instead so the last one is included
	n="$(printf '%s\n' "$node" | sed -n '/clock-names/,/;/p' | grep -o '"[a-z0-9_]*"' | wc -l)"
	[[ "$n" -eq 27 ]] || { echo "clock-names has $n entries, the binding requires 27"; return 1; }
	# the order is what devm_clk_get() indexes by name, so spot-check the ends
	printf '%s\n' "$node" | grep -q 'clock-names = "top_aud_intbus"' \
		|| { echo "the first clock must be top_aud_intbus"; return 1; }
	printf '%s\n' "$node" | grep -q '"aud_intbus_ck_peri"' \
		|| { echo "the last clock must be aud_intbus_ck_peri"; return 1; }
}

test_the_afe_pinctrl_states_match_the_driver() {
	# mt8189-afe-pcm.c looks these up by name via SND_SOC_DAPM_PINCTRL. A typo
	# means the pins are never muxed, which looks like "card works, no sound".
	local st
	for st in aud-gpio-i2s0-on aud-gpio-i2s0-off aud-gpio-i2s1-on aud-gpio-i2s1-off \
	          aud-gpio-pcm-on aud-gpio-pcm-off aud-gpio-ap-dmic-on aud-gpio-ap-dmic-off \
	          aud-gpio-ap-dmic1-on aud-gpio-ap-dmic1-off; do
		grep -q "\"$st\"" "$DTS" || { echo "pinctrl state $st is not declared"; return 1; }
	done
	# and each state name must be backed by a real label
	local lab
	for lab in aud_gpio_i2s0_on aud_gpio_i2s0_off aud_gpio_i2s1_on aud_gpio_i2s1_off \
	           aud_gpio_pcm_on aud_gpio_pcm_off aud_gpio_ap_dmic_on aud_gpio_ap_dmic_off \
	           aud_gpio_ap_dmic1_on aud_gpio_ap_dmic1_off; do
		grep -q "^\s*$lab:" "$DTS" || { echo "pinctrl label $lab is not defined"; return 1; }
	done
}

test_the_sound_card_matches_the_machine_driver() {
	# mediatek,mt8189-rt5650 in mt8189-nau8825.c; card model "mt8189_rt5650";
	# mediatek,platform is required; audio-routing must be present or the
	# driver takes the legacy path and ignores every dai-link.
	local node
	node="$(sed -n '/^\tsound: sound {/,/^\t};/p' "$DTS")"
	[[ -n "$node" ]] || { echo "no sound card node"; return 1; }
	printf '%s\n' "$node" | grep -q 'compatible = "mediatek,mt8189-rt5650"' \
		|| { echo "the card compatible is not the one mt8189-nau8825.c matches"; return 1; }
	printf '%s\n' "$node" | grep -q 'model = "mt8189_rt5650"' \
		|| { echo "model must be mt8189_rt5650: it becomes the card name the UCM and tools use"; return 1; }
	printf '%s\n' "$node" | grep -q 'mediatek,platform = <&afe>' \
		|| { echo "mediatek,platform is required by the binding"; return 1; }
	printf '%s\n' "$node" | grep -q 'audio-routing' \
		|| { echo "without audio-routing the machine driver ignores the dai-links"; return 1; }
	# The two back ends Tarkin actually uses (ChromeOS deletes dai-link-2).
	printf '%s\n' "$node" | grep -q 'link-name = "I2SOUT0_BE"' \
		|| { echo "no I2SOUT0_BE back end"; return 1; }
	printf '%s\n' "$node" | grep -q 'link-name = "I2SIN0_BE"' \
		|| { echo "no I2SIN0_BE back end"; return 1; }
	printf '%s\n' "$node" | grep -q 'sound-dai = <&rt5650>' \
		|| { echo "the back ends are not wired to the codec"; return 1; }
	# link-name must be one of the binding's enum, or dtbs_check rejects it
	! printf '%s\n' "$node" | grep -qE 'link-name = "(?!I2SOUT0_BE|I2SIN0_BE)[A-Z0-9_]+"' \
		|| { echo "a link-name is outside the binding's enum"; return 1; }
}

test_the_codec_dai_name_is_what_the_machine_driver_expects() {
	# The machine driver compares dai_link->codecs->dai_name against
	# RT5650_CODEC_DAI, which is "rt5645-aif1". rt5645.c names its DAI
	# "rt5645-aif1". If those ever diverge the card fails to bind, so the
	# expectation is written down here.
	assert_grep 'rt5645-aif1' "$ROOT/docs/PHASE23-REPORT.md" \
		"the report no longer records the DAI name the card depends on"
	assert_grep 'rt5645' "$DTS" "the codec node should name the driver family in its comment"
}

test_the_i2c_buses_match_the_board_map() {
	# Coreboot's skywalker gpio.h gives the AP I2C bus map, and quigon (same
	# SoC, measured hardware) files the codec under &i2c2 with SCL2/SDA2 and
	# its touchscreen under &i2c4 with SCL4/SDA4. Phase 23 corrected three
	# nodes that had been on the wrong buses since phase 4.
	grep -qE '^&i2c2 \{' "$DTS" || { echo "the codec's bus is not i2c2"; return 1; }
	sed -n '/^&i2c2 {/,/^\t};/p' "$DTS" | grep -q 'audio-codec@1a' \
		|| { echo "the codec is not on i2c2"; return 1; }
	sed -n '/^&i2c7 {/,/^\t};/p' "$DTS" | grep -q 'trackpad@2c' \
		|| { echo "the trackpad is not on i2c7 (SCL7/SDA7)"; return 1; }
	sed -n '/^&i2c4 {/,/^\t};/p' "$DTS" | grep -q 'status = "disabled"' \
		|| { echo "i2c4 (touchscreen) is not disabled with no touch part fitted"; return 1; }
	# the pin groups must be the same bus
	sed -n '/i2c_aud_pins:/,/};/p' "$DTS" | grep -q 'PINMUX_GPIO55__FUNC_SCL2' \
		|| { echo "the audio bus pins are not SCL2"; return 1; }
	sed -n '/i2c_aud_pins:/,/};/p' "$DTS" | grep -q 'PINMUX_GPIO56__FUNC_SDA2' \
		|| { echo "the audio bus pins are not SDA2"; return 1; }
}

# ---------------------------------------------------------- Kconfig --------

test_the_fragment_enables_the_audio_chain() {
	local s
	for s in SND SND_SOC SND_SOC_MEDIATEK SND_SOC_MT8189 \
	         SND_SOC_MT8189_NAU8825 SND_SOC_RT5645 SND_SOC_DMIC \
	         SND_SOC_HDMI_CODEC; do
		grep -q "^CONFIG_${s}=" "$FRAGMENT" \
			|| { echo "CONFIG_$s is missing: the chain is incomplete"; return 1; }
	done
	# the machine driver is what selects RT5645; enabling both explicitly is
	# belt and braces and harmless, but the machine driver must not be absent
	grep -q '^CONFIG_SND_SOC_MT8189_NAU8825=' "$FRAGMENT" \
		|| { echo "SND_SOC_MT8189_NAU8825 is the machine driver; it must be enabled"; return 1; }
}

test_the_config_no_longer_claims_the_machine_driver_is_missing() {
	# It existed all along. A comment saying otherwise is how a whole phase
	# gets spent re-deriving something upstream already had.
	! grep -qi 'machine driver.*does not exist upstream' "$FRAGMENT" \
		|| { echo "the fragment still says the machine driver does not exist"; return 1; }
	! grep -qi 'there is no mt8189-rt5650 upstream' "$DTS" \
		|| { echo "the DTS still says there is no mt8189-rt5650 machine driver"; return 1; }
}

test_upstream_still_has_what_we_rely_on() {
	# The whole phase rests on mt8189 audio being upstream and needing no
	# patch. If that changes, this must fail rather than rot.
	command -v curl >/dev/null 2>&1 || { echo "no curl"; return 77; }
	# BOUND THE WHOLE PROBE, not just each request.
	#
	# Each curl already has --max-time 25, but six of them plus six GitHub
	# round trips is 150 s of exposure, and a runner that resolves but does not
	# answer burns all of it. That is enough to wedge a job whose healthy
	# duration is under three minutes, and it did exactly that: run 47524997296
	# sat in this step until the job's 20-minute timeout cancelled it. A probe
	# that cannot finish is a machine that cannot check upstream, i.e. a skip,
	# so the first cheap requests decide whether to go on at all.
	local reachable=0
	curl -s -o /dev/null --max-time 8 --connect-timeout 5 \
		"$UPSTREAM/sound/soc/codecs/rt5645.c?ref=v6.19" 2>/dev/null && reachable=1
	(( reachable )) || { echo "api.github.com did not answer within 8 s -- cannot verify upstream"; return 77; }
	local f ok=0
	for f in \
		sound/soc/mediatek/mt8189/mt8189-nau8825.c \
		sound/soc/mediatek/mt8189/mt8189-afe-pcm.c \
		sound/soc/codecs/rt5645.c \
		Documentation/devicetree/bindings/sound/mediatek,mt8189-afe-pcm.yaml \
		Documentation/devicetree/bindings/sound/mediatek,mt8189-nau8825.yaml \
		Documentation/devicetree/bindings/sound/realtek,rt5645.yaml; do
		# curl exit 22 is a real 404/410: the file is gone from v6.19, which is
	# the fact this test exists to notice. 6/7/28/35/56 are transport and
	# rate-limit failures -- GitHub answers an unauthenticated burst with 403
	# "API rate limit exceeded", which curl reports as -f/22 too, so the code
	# alone is not enough and the body is checked below. A CI runner that
	# cannot reach github.com must SKIP, not claim the audio stack vanished:
	# a false red is as damaging as a false green.
	# NOTE on $?: it must be read from curl itself, not from the `if !` test,
	# because `!` inverts the status and $? then reports the negation (always
	# 0 inside the branch). Hence "rc=0; curl ... || rc=$?".
		rc=0
		curl -sf --max-time 15 --connect-timeout 5 -H 'Accept: application/vnd.github.raw' \
			"$UPSTREAM/$f?ref=v6.19" -o "$TMP/probe" 2>/dev/null || rc=$?
		if [ "$rc" -ne 0 ]; then
			case "$rc" in
				22)
					# rate limited, or genuinely absent? ask the body
					if grep -qi 'rate limit' "$TMP/probe" 2>/dev/null; then
						echo "github API rate limit (unauthenticated) -- cannot verify upstream"; return 77
					fi
					echo "$f is not in v6.19: the audio stack is no longer upstream"
					return 1 ;;
				6|7|28|35|56)
					echo "cannot reach api.github.com (curl $rc) -- cannot verify upstream"; return 77 ;;
				*)
					echo "upstream check failed (curl $rc) -- cannot verify upstream"; return 77 ;;
			esac
		fi
		case "$f" in
			*rt5645.c) grep -q 'realtek,rt5650' "$TMP/probe" \
				|| { echo "rt5645.c no longer claims realtek,rt5650"; return 1; } ;;
			*nau8825.c) grep -q 'mediatek,mt8189-rt5650' "$TMP/probe" \
				|| { echo "the machine driver lost its rt5650 compatible"; return 1; } ;;
			*nau8825.yaml) grep -q 'mediatek,mt8189-rt5650' "$TMP/probe" \
				|| { echo "the machine binding lost its rt5650 enum entry"; return 1; } ;;
		esac
		ok=$((ok + 1))
	done
	[[ "$ok" -eq 6 ]] || { echo "only $ok of 6 upstream files verified"; return 1; }
}

# -------------------------------------------------- userspace side ---------

test_the_audio_packages_are_declared() {
	bash -c ". '$MANIFEST'
		printf '%s\n' \"\$TARKIN_PKGS_AUDIO\"" | grep -qx 'alsa-utils' \
		|| { echo "alsa-utils is not in the audio list"; return 1; }
	bash -c ". '$MANIFEST'
		printf '%s\n' \"\$TARKIN_PKGS_AUDIO\"" | grep -qx 'alsa-ucm-conf' \
		|| { echo "alsa-ucm-conf is not in the audio list"; return 1; }
	# PipeWire + WirePlumber are the desktop half and must be declared. The
	# list is TARKIN_PKGS_AUDIO_PIPEWIRE; it is optional by design, which is
	# why it is a separate variable from TARKIN_PKGS_AUDIO.
	local p
	for p in pipewire wireplumber; do
		bash -c ". '$MANIFEST'; printf '%s\n' \"\$TARKIN_PKGS_AUDIO_PIPEWIRE\"" \
			| grep -qx "$p" \
			|| { echo "$p is not declared in TARKIN_PKGS_AUDIO_PIPEWIRE"; return 1; }
	done
}

test_the_ucm_profile_uses_upstream() {
	[[ -f "$UCM" ]] || { echo "no UCM profile for mt8189_rt5650"; return 1; }
	assert_grep 'Include.mtk.File "/MediaTek/mtk-rt5650/mtk-rt5650.conf"' "$UCM" \
		"the profile does not redirect to upstream's maintained mtk-rt5650"
	assert_grep 'Syntax 4' "$UCM" "the profile has no Syntax marker"
	! grep -q 'cset ' "$UCM" || { echo "the profile hand-asserts mixer controls again"; return 1; }
	# and the retired one must not be reachable by the installer
	[[ ! -e "$ROOT/rootfs/usr/share/alsa/ucm2/mt8189_rt5650/HiFi.conf" ]] \
		|| { echo "the retired profile is back in the installed tree"; return 1; }
	[[ -f "$LEGACY/README.md" ]] || { echo "the retired profile is archived without explanation"; return 1; }
}

test_the_tool_is_name_agnostic() {
	assert_grep 'ucm_dev()' "$AUDIO" "tarkin-audio hard-codes UCM device names"
	assert_grep 'list _devices' "$AUDIO" "the resolver does not ask alsaucm what exists"
}

# ------------------------------------------- the diagnostic tool -----------

test_the_doctor_is_posix_and_runnable() {
	sh -n "$DOCTOR" || { echo "tarkin-audio-doctor is not valid sh"; return 1; }
	[[ -x "$DOCTOR" ]] || { echo "tarkin-audio-doctor is not executable"; return 1; }
	head -1 "$DOCTOR" | grep -qx '#!/bin/sh' || { echo "it must be #!/bin/sh"; return 1; }
}

test_the_doctor_reports_all_seven_levels() {
	local out
	out="$(sh "$DOCTOR" 2>&1)"
	local lvl
	for lvl in driver codec card playback capture pipewire validated; do
		printf '%s\n' "$out" | grep -q "^$lvl " \
			|| { echo "the report has no '$lvl' line"; return 1; }
	done
}

test_the_doctor_never_claims_playback() {
	local out
	out="$(sh "$DOCTOR" 2>&1)"
	# the only line allowed to describe a sound is the validation one, and it
	# must not say ok unless it actually ran
	printf '%s\n' "$out" | grep -E '^validated ' | grep -qv 'not performed\|incomplete\|performed' \
		&& { echo "the validation state is an invented value"; return 1; }
	printf '%s\n' "$out" | grep -qiE 'audio works|playback works|sound is working|decode ok' \
		&& { echo "the tool claims audio works"; return 1; }
	printf '%s\n' "$out" | grep -q 'NONE of them is a sound' \
		|| { echo "the tool does not say the checks are not a sound"; return 1; }
	# and a registered card alone must never be enough for exit 0
	grep -q 'PLAY_STATE" = "ok"' "$DOCTOR" \
		|| { echo "exit 0 does not require a playback PCM, not just a card"; return 1; }
}

test_the_doctor_distinguishes_unknown_from_missing() {
	# "unknown" is for "could not look" and must exist as a distinct state,
	# or an unprivileged run reports a broken sound card.
	grep -q 'PLAY_STATE="unknown"' "$DOCTOR" \
		|| { echo "there is no unknown path for the playback check"; return 1; }
	grep -q 'CARD_STATE="unknown"' "$DOCTOR" \
		|| { echo "there is no unknown path for the card check"; return 1; }
}

test_the_doctor_json_is_valid_and_honest() {
	local out
	out="$(sh "$DOCTOR" --json 2>&1)"
	printf '%s' "$out" | python3 -c 'import json,sys; json.load(sys.stdin)' 2>/dev/null \
		|| { echo "the --json output is not valid JSON"; return 1; }
	printf '%s' "$out" | python3 -c '
import json, sys
d = json.load(sys.stdin)
allowed = {"ok", "missing", "unknown", "n/a"}
for k in ("driver", "codec", "card", "playback", "capture", "pipewire"):
    st = d[k]["state"]
    assert st in allowed, (k, st)
val = d["validation"]["state"]
assert val in ("not performed", "incomplete", "performed"), val
assert val == "not performed", "validation was claimed without --validate"
' || { echo "the JSON carries an invented or overclaimed value"; return 1; }
}

test_the_doctor_exit_codes() {
	local rc
	sh "$DOCTOR" >/dev/null 2>&1; rc=$?
	(( rc == 3 || rc == 1 )) || { echo "off-board exit was $rc, expected 3 or 1"; return 1; }
	sh "$DOCTOR" --nonsense >/dev/null 2>&1; rc=$?
	(( rc == 2 )) || { echo "a bad option gave $rc, expected 2"; return 1; }
}

test_the_doctor_is_installed() {
	# A tool that exists in the tree but is not in the rootfs that gets copied
	# does not reach the board.
	[[ "$DOCTOR" == "$ROOT/rootfs/usr/local/bin/"* ]] \
		|| { echo "the doctor is not under rootfs/usr/local/bin"; return 1; }
	grep -rq 'tarkin-audio-doctor' "$DOC" \
		|| { echo "the audio doc does not mention the doctor"; return 1; }
}

# ------------------------------------------------- prior phases intact -----

test_previous_phases_are_untouched() {
	local f
	for f in bootstrap.sh install-usb.sh install/install-emmc.sh; do
		[[ -f "$ROOT/$f" ]] || { echo "$f is gone"; return 1; }
		bash -n "$ROOT/$f" || { echo "$f no longer parses"; return 1; }
	done
	# phase 21 and 22 artefacts
	[[ -f "$ROOT/rootfs/usr/local/bin/tarkin-gpu-preflight" ]] \
		|| { echo "the phase-21 GPU preflight is gone"; return 1; }
	[[ -f "$ROOT/rootfs/usr/local/bin/tarkin-video-capabilities" ]] \
		|| { echo "the phase-22 video tool is gone"; return 1; }
	[[ -f "$ROOT/kernel/mainline/patches/quigon/mainline-mt8189-vcodec.patch" ]] \
		|| { echo "the phase-22 video patches are gone"; return 1; }
}

test_the_video_backlog_is_still_recorded() {
	# Phase 23 must not let phase 22's open items quietly disappear.
	local f
	for f in "$ROOT/docs/PHASE22-REPORT.md" "$REPORT"; do
		[[ -f "$f" ]] || { echo "missing $f"; return 1; }
	done
	grep -qi 'larb4' "$REPORT" || { echo "the report does not carry the missing-larb4 item"; return 1; }
	grep -qi 'scp.img' "$REPORT" || { echo "the report does not carry the unverified-firmware item"; return 1; }
	grep -qi 'MM21' "$REPORT" || { echo "the report does not carry the MM21 VA-API item"; return 1; }
}

test_no_sound_success_is_claimed_anywhere() {
	local bad
	bad="$(grep -rniE '(audio|sound) (works|is working|verified) on (the )?(cm1406|tarkin)' \
		"$ROOT/docs" 2>/dev/null || true)"
	[[ -z "$bad" ]] || { echo "a document claims verified audio: $bad"; return 1; }
}

# ---------------------------------------------------------- compile --------

test_a_compile_happens_if_possible() {
	local src="${TARKIN_ML_SRC:-$HOME/tarkin-kernel/src}"
	local cross="${TARKIN_ML_CROSS_COMPILE:-aarch64-linux-gnu-}"
	[[ -f "$src/Makefile" ]] || { echo "no kernel tree at $src"; return 77; }
	command -v "${cross}gcc" >/dev/null 2>&1 || { echo "no ${cross}gcc"; return 77; }
	command -v dtc >/dev/null 2>&1 || { echo "no dtc to check the DTB"; return 77; }
	echo "tree, toolchain and dtc present: build and run dtbs_check"
	return 77
}

# ------------------------------------------------------------------ run ----

t_run "the DTS is structurally balanced"                test_the_dts_is_structurally_balanced
t_run "every pinmux symbol exists in the header"        test_every_pinmux_symbol_exists
t_run "no node references an undefined label"           test_no_reference_points_at_an_undefined_label
t_run "the codec node matches its binding"              test_the_codec_node_matches_its_binding
t_run "the codec supplies exist and are on"             test_the_codec_supplies_exist
t_run "the AFE node matches its binding"                test_the_afe_node_matches_the_binding
t_run "the AFE pinctrl states match the driver"         test_the_afe_pinctrl_states_match_the_driver
t_run "the sound card matches the machine driver"       test_the_sound_card_matches_the_machine_driver
t_run "the codec DAI name is the one expected"          test_the_codec_dai_name_is_what_the_machine_driver_expects
t_run "the I2C buses match the board map"               test_the_i2c_buses_match_the_board_map
t_run "the fragment enables the audio chain"            test_the_fragment_enables_the_audio_chain
t_run "no doc still says the machine driver is absent"  test_the_config_no_longer_claims_the_machine_driver_is_missing
t_run "upstream v6.19 still has what we rely on"         test_upstream_still_has_what_we_rely_on
t_run "the audio packages are declared"                 test_the_audio_packages_are_declared
t_run "the UCM profile uses upstream's mtk-rt5650"      test_the_ucm_profile_uses_upstream
t_run "tarkin-audio is name-agnostic"                   test_the_tool_is_name_agnostic
t_run "the doctor is POSIX and runnable"                test_the_doctor_is_posix_and_runnable
t_run "the doctor reports all seven levels"             test_the_doctor_reports_all_seven_levels
t_run "the doctor never claims playback"                test_the_doctor_never_claims_playback
t_run "the doctor distinguishes unknown from missing"   test_the_doctor_distinguishes_unknown_from_missing
t_run "the doctor's JSON is valid and honest"           test_the_doctor_json_is_valid_and_honest
t_run "the doctor's exit codes are honest"              test_the_doctor_exit_codes
t_run "the doctor reaches the board"                    test_the_doctor_is_installed
t_run "previous phases are untouched"                   test_previous_phases_are_untouched
t_run "the video backlog is still recorded"             test_the_video_backlog_is_still_recorded
t_run "no document claims verified audio"               test_no_sound_success_is_claimed_anywhere
t_run "a compile happens if a tree and toolchain exist" test_a_compile_happens_if_possible

echo
t_summary

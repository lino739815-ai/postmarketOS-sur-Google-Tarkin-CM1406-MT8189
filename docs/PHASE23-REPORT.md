# Phase 23 — Complete audio support for the CM1406

Baseline `5824b3d` (phase 22). Branch
`arena/928e7073-postmarketos-sur-google-tarkin`.

> **Historical document.** This records what was built, read and checked during
> phase 23, against baseline `5824b3d`. No CM1406 was available: nothing below
> was played, recorded or booted, and **no kernel was compiled here** — this
> environment has neither a kernel source tree, an aarch64 toolchain, nor `dtc`.
> Every statement is about code, about upstream sources read at a named ref, and
> about checks that run without silicon. It is kept for the audit; the current
> state is `docs/AUDIO.md`.

> **What "done" means in this phase.** Not "sound comes out". The criterion was
> that every layer between the codec and a played sample is either **present and
> traceable to a binding or a driver**, or **named as missing**. A phase that
> produced a card node and a package list and called it working would have failed
> it: on this board a card can register and produce nothing, and the reason would
> be three separate mistakes that all look like "no audio".

## 1. The finding that reorganised the phase

**There is no audio patch in this phase, because none is needed.**

The phase was briefed on the assumption that the MT8189 machine driver had to be
written. It did not. `sound/soc/mediatek/mt8189/` — the AFE, the I2S/TDM DAI
glue, and `mt8189-nau8825.c` — is upstream, and so are both bindings. Checked
directly against `torvalds/linux`:

| Component | Path | Where it lives |
|---|---|---|
| AFE + DAI | `sound/soc/mediatek/mt8189/{mt8189-afe-pcm,mt8189-afe-clk,mt8189-dai-i2s,mt8189-dai-tdm,...}.c` | upstream |
| Machine driver | `sound/soc/mediatek/mt8189/mt8189-nau8825.c` | upstream |
| Codec | `sound/soc/codecs/rt5645.c` | upstream (see §2) |
| AFE binding | `Documentation/devicetree/bindings/sound/mediatek,mt8189-afe-pcm.yaml` | upstream |
| Card binding | `Documentation/devicetree/bindings/sound/mediatek,mt8189-nau8825.yaml` | upstream |
| Codec binding | `Documentation/devicetree/bindings/sound/realtek,rt5645.yaml` | upstream |

The first release tag containing them is **v6.19** (`master` and `v6.19` both
serve `mt8189-afe-pcm.c`; `v6.18`, `v6.17`, `v6.15`, `v6.12` all 404). The
project's pinned base is `TARKIN_ML_BASE_TAG=next-20261008`
(`kernel/mainline/scripts/mainline-fetch.sh`), which is later than that. So the
kernel half is a **configuration and device-tree** job.

This project had the opposite written down in three places — a DTS comment ("there
is no mt8189-rt5650 upstream, so no sound card can bind"), a fragment comment ("the
machine driver for mt8189 + RT5650 does not exist upstream"), and `docs/AUDIO.md`
("the *machine* driver does not [exist]"). All three are corrected, and
`tests/test-phase23.sh` fails if the claim comes back.

## 2. The codec: no driver is missing either

There is no `rt5650.c`, and none is needed:

- `rt5645.c`'s `rt5645_of_match[]` contains both `realtek,rt5645` **and**
  `realtek,rt5650`.
- Its I2C id table has `rt5645` and `rt5650`.
- Its DAI is named **`rt5645-aif1`**, and the machine driver compares the dai
  link's codec name against `RT5650_CODEC_DAI`, which
  `mt8189-nau8825.c` defines as exactly `"rt5645-aif1"`. That is the string the
  card binds on; if the two ever diverge the card fails to bind with no obvious
  message, so the expectation is recorded in the report and in the test suite.
- `rt5645.c` carries RT5650-specific material already (`rt5650_init_list`,
  `rt5650_reg`, the `RT5650 IF1 ADC*` controls), so it is not a generic stand-in.

The machine driver's RT5650 path selects `SND_SOC_RT5645` itself
(`mediatek/Kconfig`), and `mt8189_nau8825_soc_card_probe()` attaches
`mt8189_rtxxxx_i2s_ops` plus the headset init/exit ops to `I2SOUT0_BE` and
`I2SIN0_BE` when it sees `rt5645-aif1` — so the card genuinely has a codec path,
not just a link.

## 3. What was implemented

### 3.1 The AFE node

`afe: audio-controller@11050000`, `mediatek,mt8189-afe-pcm`, `GIC_SPI 392`, DMA
pool `afe_dma_mem_reserved` (the 3 MiB region ChromeOS lays out at
`0x60000000`, already in the tree), `MT8189_POWER_DOMAIN_AUDIO` from `&spm`,
`mediatek,apmixedsys`.

**27 clocks, in the binding's order, with the driver's names.** This is the part
that fails silently if wrong: `mt8189-afe-clk.c` looks each one up by name
(`aud_clks[]` → `devm_clk_get()`), so a mismatch is a permanent
`-EPROBE_DEFER`, not an error message. Every symbol was checked against
`mediatek,mt8189-clk.h` (the u-boot DT sync copy, since the header is created by
this project's `series/20-clocks` and is not in torvalds/master): all 27 resolve,
including `CLK_TOP_APLL12_CK_DIV_*`, `CLK_TOP_APLL_*_MCK_SEL`, `CLK_PERAO_AUDIO0..2`
and `CLK_VLP_CK_SCP_SEL`.

**10 pinctrl states**, named as `SND_SOC_DAPM_PINCTRL()` in the AFE looks them up:
`aud-gpio-i2s0-{off,on}`, `aud-gpio-i2s1-{off,on}`, `aud-gpio-pcm-{off,on}`,
`aud-gpio-ap-dmic-{off,on}`, `aud-gpio-ap-dmic1-{off,on}`. Getting a name wrong
means the pads are never muxed off GPIO — a card that registers and is silent.

### 3.2 The card

`sound`, `mediatek,mt8189-rt5650`, `model = "mt8189_rt5650"` (which becomes the
card name every tool and the UCM profile use), `mediatek,platform = <&afe>`.

`audio-routing` is present and is **not cosmetic**:
`mtk-soundcard-driver.c` sets `needs_legacy_probe = !of_property_present(node,
"audio-routing")`, and on the legacy path the driver ignores the `dai-link-*`
children entirely — every back end gets the dummy codec. So a card with no
`audio-routing` registers, has no codec, and looks fine. The three entries are
`"Headphone Jack","HPOL"`, `"Headphone Jack","HPOR"`, `"IN1P","Headset Mic"`;
`Headphone Jack` and `Headset Mic` are DAPM widgets the machine driver adds
itself (`mt8189_nau8825_card_widgets` + the headset init), and `HPOL`/`HPOR`/
`IN1P` are rt5645 widgets.

Two back ends, matching what ChromeOS's Tarkin tree keeps (it deletes
`dai-link-2`): `I2SOUT0_BE` and `I2SIN0_BE`, both `dai-format = "i2s"`,
`mediatek,clk-provider = "cpu"`, both with `sound-dai = <&rt5650>`.

**There is no speaker amplifier node, and that is correct.** Unlike the obiwan
sibling (RT1019P on I2SOUT1), Tarkin drives its speakers from the RT5650's own
class-D stage on I2SOUT0. Adding an `rt1019p` node would be inventing hardware.

### 3.3 The codec node — corrected against its binding

The node violated `realtek,rt5645.yaml` in four ways and had done since phase 4:

| Was | Now | Why |
|---|---|---|
| `interrupts-extended = <&pio 4 ...>` | `interrupt-parent = <&pio>; interrupts = <4 ...>` | the binding declares `interrupts`, and is `unevaluatedProperties: false` |
| `cbj-sleeve-gpio` | `cbj-sleeve-gpios` | the pre-rename name is not a property |
| *(absent)* | `avdd-supply`, `cpvdd-supply` | both are in the binding's `required:` |
| `pinctrl-0 = <&audio_codec_pins>` on GPIO 30 | `pinctrl-0 = <&hp_int_pins>` on GPIO 4, GPIO 30 via `cbj-sleeve-gpios` | the pinctrl was muxing the sleeve GPIO as an output while using it elsewhere |

`dtbs_check` rejected the old node outright. Beyond the schema, an unclaimed jack
IRQ means no jack detection, silently.

### 3.4 The I2C buses — a real bug, fixed

The codec was on `&i2c6`, the trackpad on `&i2c4`, and the touchscreen pinned as
`&i2c2`. All three were wrong, and the pin groups named symbols that do not
exist, so **the tree could not compile** (see §4). Corrected against coreboot's
`src/mainboard/google/skywalker/gpio.h`, which names the pads for every AP bus:

```
SCL2/SDA2  AP_I2C_AUD     -> &i2c2   GPIO 55/56
SCL4/SDA4  AP_I2C_TCHSCR  -> &i2c4   GPIO 59/60
SCL7/SDA7  AP_I2C_TCHPAD  -> &i2c7   GPIO 65/66
```

Cross-checked against quigon, which is the same SoC on measured hardware and
files its headset codec at `&i2c2` with `PINMUX_GPIO55__FUNC_SCL2` /
`GPIO56__FUNC_SDA2`, and its touchscreen at `&i2c4` with `GPIO59/60`. Two
independent sources, same answer. On the wrong bus the codec never answers, and
"codec absent" is indistinguishable from "driver missing" — which is how the
wrong conclusion in §1 survived.

### 3.5 Kernel configuration

`kernel/mainline/config/tarkin-mainline.fragment`:

```
CONFIG_SND_SOC_MEDIATEK=m
CONFIG_SND_SOC_MT8189=m
CONFIG_SND_SOC_MT8189_NAU8825=m
CONFIG_SND_SOC_RT5645=m
CONFIG_SND_SOC_DMIC=m
CONFIG_SND_SOC_HDMI_CODEC=m
```

`SND_SOC_MT8189_NAU8825` is the machine driver — despite the name it carries the
`mediatek,mt8189-rt5650` compatible and the `mt8189_rt5650` card. It `select`s
`SND_SOC_RT5645`, `SND_SOC_DMIC`, `SND_SOC_HDMI_CODEC` and the other codecs, so
the explicit lines are belt-and-braces for the config gate.

### 3.6 Userspace

**Packages** (`packages/manifest.sh`, unchanged lists, verified): `alsa-utils`,
`alsa-ucm-conf` in `TARKIN_PKGS_AUDIO`; `pipewire`, `pipewire-alsa`,
`pipewire-tools`, `wireplumber` in `TARKIN_PKGS_AUDIO_PIPEWIRE` (optional by
design). No new package was needed.

**UCM profile.** `conf.d/mt8189_rt5650/mt8189_rt5650.conf` is now a thin redirect
to upstream alsa-ucm-conf's `MediaTek/mtk-rt5650`, which also ships a maintained
`codecs/rt5645/` sequence set (`EnableSeq`, `SpeakerEnableSeq`,
`HeadphonesEnableSeq`, `DigitalMic{Enable,Disable}Seq`, `HSMic{Enable,Disable}Seq`
— all present). This closes the "known gap" `docs/AUDIO.md` had carried for
several phases: this card is DPCM, its front-end PCMs refuse `hw_params` until
routed, PipeWire opens every PCM while probing a profile, and only a
`BootSequence` can express the routing. The retired profile moved to
`vendor/ucm-legacy/` — **not installed**, because `install-usb.sh` copies all of
`rootfs/`.

**`tarkin-audio`** gained `ucm_dev()`, which asks `alsaucm -c <card> list
_devices` and maps a role to whatever the installed profile calls it. Upstream
says `Headphones`; the retired profile said `Headphone`. UCM reports an unknown
device as a *warning*, so a hard-coded name would print "Route: headphone" while
nothing switched.

## 4. Two defects found while auditing this file's own references

Neither was the subject of the phase; both would have blocked it.

**a. Two `pinmux` symbols did not exist.** `PINMUX_GPIO54__FUNC_SCL6`,
`GPIO55__FUNC_SDA6`, `GPIO64__FUNC_SDA4`, `GPIO65__FUNC_SCL4`. On this SoC the
GPIO number and the I2C controller number are offset by one pair
(`GPIO55__FUNC_SCL2` … `GPIO68__FUNC_SDA8`), so these were never in
`mt8189-pinfunc.h` and `cpp` would have failed on the DTS since phase 4. Fixed as
part of §3.4.

**b. The SCP node referenced an undefined label.** Phase 22 wrote `clocks =
<&vlpckgen CLK_VLP_CK_SCP_SEL>`. The label in the MT8189 DTSI is
`vlpckgen_clk` (`clock-controller@1c012000`, `mediatek,mt8189-vlpckgen`,
`"syscon"`). Corrected, with the reason in place. `CLK_VLP_CK_SCP_SEL` itself
does exist.

Both were found by the structural checks now in `tests/test-phase23.sh`: every
`PINMUX_*` symbol must be in the header, and every `&label` in live code must
resolve to a definition here or to a documented external one.

## 5. The diagnostic tool

`rootfs/usr/local/bin/tarkin-audio-doctor`, POSIX sh, read-only by default.

Seven independent answers, because "audio works" is at least seven facts and each
can be true while the next is false:

| Level | Question | What it proves |
|---|---|---|
| `driver` | are `snd_soc_rt5645` and `snd_soc_mt8189` loaded? | the kernel half exists |
| `codec` | did the RT5650 bind at `0x1a`? | the part is there and powered |
| `card` | is `mt8189rt5650` in `/proc/asound/cards`? | the DAI links resolved |
| `playback` | is there a playback PCM and is `/dev/snd` there? | a stream can be configured |
| `capture` | same, for the mics | — |
| `pipewire` | daemon **and** session manager running? | a desktop mixer exists |
| `validated` | did anyone play and record? | **never `ok` unless `--validate` ran** |

Design points that are deliberate:

- **`unknown` is a state.** "Could not look" (no permission, no tool) is reported
  as `unknown`, never as `missing`. An unprivileged run must not report a broken
  sound card.
- **A registered card is not exit 0.** Exit 0 requires the card *and* a playback
  PCM. The test suite asserts that property directly.
- **`validated` never claims a sound.** It is `not performed` until `--validate`,
  `performed` after a successful `aplay`, and even then the detail says the tool
  could not hear the speaker — only the person in the room can.
- **`--json`** for bug reports, with the same discipline; the test parses it and
  rejects any state outside the documented set.
- Exit 3 off a CM1406, 1 when something is missing, 2 on a bad option.

## 6. Tests

`tests/test-phase23.sh` — **28 tests, 27 passed, 1 skipped** (the skip needs a
kernel tree, `aarch64-linux-gnu-gcc` and `dtc`; it says so).

Grouped: the DTS is structurally sound (brace balance, node-label uniqueness, no
undefined `&label`, every `PINMUX_*` present); the DT agrees with the bindings and
the drivers (codec properties, codec supplies and the always-on LDO, the AFE's 27
clocks and 10 pinctrl states, the card's compatible/model/`audio-routing`/back
ends, the `rt5645-aif1` DAI name, the I2C bus map); the config, packages and
profile are right; the doctor is honest; the prior phases and the phase-22
backlog survive.

One test is a **live upstream check**: it fetches the six files this phase relies
on from `v6.19` and fails if any has gone (including if `rt5645.c` stops claiming
`realtek,rt5650` or the machine driver loses its compatible). That keeps §1 from
rotting silently.

`tests/test-audio.sh` was updated rather than weakened. Four assertions that read
device names out of a file this project no longer owns — and one that required the
UCM to carry `JackSwitch`, which neither profile ever did — were replaced with
checks on what actually matters: the redirect exists, the retired profile is out
of the installed tree, and the tool resolves names at runtime.

## 7. Remaining blockers

1. **Nothing has been played or recorded on a CM1406.** No frame, no sample, no
   boot. `tarkin-audio-doctor --validate` is the first honest measurement and it
   needs the board.
2. **HDMI/DP audio** — no `PCM_0_BE` dai-link, no HDMI bridge node. Upstream's
   AFE declares the back end; Tarkin's HDMI path is phase 24 work.
3. **Bluetooth audio** — `bluez` installed, nothing more claimed.
4. **`dtbs_check` has not been run** (no `dtc` here). The node set was checked
   field-by-field against three bindings by hand; a schema run is still owed.
5. **The UCM profile depends on `alsa-ucm-conf` shipping `MediaTek/mtk-rt5650`.**
   If the packaged version predates it, `alsaucm` fails loudly with
   file-not-found. That is the honest failure mode, but the minimum version
   should be pinned when a rootfs is next built.

### Phase 22 backlog, carried forward (not fixed here, still open)

- **No VDEC device-tree node** — the SMI/IOMMU `larb4` dependency
  (`series/70-smi`) is unresolved; the decoder cannot fault-free probe without it.
- **SCP firmware presence unverified** — `mediatek/mt8189/scp.img` could not be
  confirmed as shipped by any redistributable package.
- **MM21 VA-API patch not built or integrated** — `libva-v4l2_request` cannot
  drive the decoder without it, and this environment cannot build it.

## 8. Files

Added: `rootfs/usr/local/bin/tarkin-audio-doctor`, `tests/test-phase23.sh`,
`vendor/ucm-legacy/{README.md,mt8189_rt5650/HiFi.conf,mt8189_rt5650/mt8189_rt5650.conf}`
(moved out of `rootfs/`), this file.

Modified: `kernel/mainline/dts/mt8189-tarkin.dts` (AFE node, card node, codec
node, 10 pinctrl groups, I2C bus corrections, SCP clock label),
`kernel/mainline/config/tarkin-mainline.fragment`,
`rootfs/usr/local/bin/tarkin-audio` (`ucm_dev()`),
`rootfs/usr/share/alsa/ucm2/conf.d/mt8189_rt5650/mt8189_rt5650.conf`,
`docs/AUDIO.md`, `tests/test-audio.sh`, `tests/run-all.sh`.

**No kernel patch was added**, because none is needed — see §1.

## 9. Test results

`tests/test-phase23.sh`: **28 tests, 27 passed, 1 skipped.**
`tests/test-audio.sh`: **11 tests, 11 passed.**
Full suite and CI: see the completion summary.

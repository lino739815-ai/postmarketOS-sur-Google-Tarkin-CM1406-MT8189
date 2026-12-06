# Audio: RT5650, UCM, ALSA, PipeWire

> **Phase 23 rewrote the kernel half of this document.** Until phase 23 it said
> "there is no mt8189-rt5650 machine driver upstream, so no sound card can bind".
> That was wrong, and it had been wrong for several phases. The MT8189 audio
> support — AFE, machine driver, DT bindings — is **upstream and released in
> Linux v6.19**; this project's pinned base (linux-next `next-20261008`) is later
> than that, so **no kernel patch is needed for audio at all**. What was missing
> was the device tree, and three of its nodes were on the wrong I2C buses.
> `docs/PHASE23-REPORT.md` has the evidence and the corrections.

## 1. What the hardware is

From `arch/arm64/boot/dts/mediatek/mt8189-skywalker-tarkin.dts` (ChromeOS 6.6),
which is the device tree the signed kernel actually boots with:

The board's stack, as it now stands in `kernel/mainline/dts/mt8189-tarkin.dts`:

| Piece | Compatible / driver | Source |
|---|---|---|
| Codec | `realtek,rt5650` → `sound/soc/codecs/rt5645.c` | upstream; there is no `rt5650.c` and none is needed |
| Machine card | `mediatek,mt8189-rt5650` → `mt8189-nau8825.c` | upstream v6.19 |
| AFE | `mediatek,mt8189-afe-pcm` → `sound/soc/mediatek/mt8189/` | upstream v6.19 |
| Internal mic | `dmic-codec` on AP_DMIC_BE / AP_DMIC_CH34_BE | upstream |

```dts
&i2c2 {					/* SCL2/SDA2 = GPIO 55/56 */
	rt5650: audio-codec@1a {
		compatible = "realtek,rt5650";
		reg = <0x1a>;
		interrupts = <4 IRQ_TYPE_EDGE_BOTH>;	/* not interrupts-extended */
		cbj-sleeve-gpios = <&pio 30 GPIO_ACTIVE_HIGH>;	/* -gpios, hyphen */
		avdd-supply = <&mt6359_vaud18_ldo_reg>;
		cpvdd-supply = <&mt6359_vaud18_ldo_reg>;
		realtek,dmic1-data-pin = <2>;
		realtek,jd-mode = <2>;
	};
};

sound {
	compatible = "mediatek,mt8189-rt5650";
	model = "mt8189_rt5650";
	mediatek,platform = <&afe>;
	audio-routing = "Headphone Jack", "HPOL",
			"Headphone Jack", "HPOR",
			"IN1P", "Headset Mic";
	dai-link-0 { link-name = "I2SOUT0_BE"; ... sound-dai = <&rt5650>; };
	dai-link-1 { link-name = "I2SIN0_BE"; ... sound-dai = <&rt5650>; };
};
```

Note the codec is on **`&i2c2`**, not the `&i2c6` this project used until phase
23. Coreboot's skywalker board file maps `AP_I2C_AUD` to `SCL2/SDA2`, and quigon
— the same SoC on measured hardware — files its codec at `&i2c2` with exactly
those pads. See §4.

Consequences, all of which matter for the userspace:

1. The card is a **DPCM** setup: two back ends (`I2SOUT0_BE`, `I2SIN0_BE`) and
   front-end PCMs that refuse `hw_params` until they are routed to a back end.
   A UCM profile that only sets mixer switches will fail when PipeWire opens
   every PCM while probing. Front-end routing must happen in `BootSequence`.
2. The card **name** is `mt8189_rt5650` and its **id** is `mt8189rt5650`, which
   is what every tool here uses (`alsaucm -c mt8189_rt5650`, `hw:mt8189rt5650`).
3. Microphones: internal DMIC on the SoC (`realtek,dmic1-data-pin = <2>`), and a
   headset mic on the codec (`I2SIN0_BE`, UCM device `Mic`).
4. The **headset jack is a GPIO on the codec** (GPIO 30 + IRQ on GPIO 4), so jack
   detection arrives as an input device, not as a mixer control.
5. There is **no speaker amplifier codec** on Tarkin: the speakers are driven by
   the RT5650's own class-D stage (unlike the sibling `obiwan`, which has RT1019P
   amps and a different UCM card name).

## 2. What this project ships

| File | Role |
|---|---|
| `rootfs/usr/share/alsa/ucm2/conf.d/mt8189_rt5650/mt8189_rt5650.conf` | thin redirect to upstream's `MediaTek/mtk-rt5650` profile (phase 23) |
| `vendor/ucm-legacy/mt8189_rt5650/*` | the retired hand-written profile, archived and **not installed** |
| `rootfs/etc/init.d/tarkin-audio` | loads the HiFi verb at boot, waits up to 20 s for the card |
| `rootfs/usr/local/bin/tarkin-audio` | status, `--test`, `--speaker-test`, `--headphones`, `--speakers`, `--mic-test`, `--volume N`, `--watch` |
| `rootfs/usr/local/bin/tarkin-audio-doctor` | the seven-level diagnostic (§4a) |
| `rootfs/usr/local/libexec/tarkin/audio-jack` | reads the headset switch through evdev (EVIOCGSW) |
| `rootfs/usr/local/libexec/tarkin/audio-route` | called on every jack event: re-routes speakers/headphones/mic |
| `rootfs/etc/init.d/tarkin-audio-jack` | runs the watcher as a service |
| `rootfs/etc/init.d/tarkin-audio-tools` | optional PipeWire (per-user, `dsec` stack) |
| `rootfs/etc/tarkin/audio.conf` | volume defaults and the PipeWire switch |

The UCM profile is **not** ours any more. Phase 23 replaced it with a redirect to
upstream alsa-ucm-conf's maintained `MediaTek/mtk-rt5650`, which is shared by
every MediaTek + RT5650/RT5645 board. The reason is in §4: only a profile with a
`BootSequence` can route this card's DPCM front ends, and a switch-only profile
cannot express that. `tarkin-audio` resolves device names at runtime
(`ucm_dev()`) so it works with either profile's naming.

## 3. The two runtime layouts

**A. Plain ALSA (default).** `tarkin-audio` loads the verb with `alsaucm` and the
mixer controls do the routing. Works for a terminal session: `aplay`,
`speaker-test`, `arecord`. No user daemon, nothing to start, cannot break at
boot. This is also the reference project's fallback.

**B. PipeWire (opt-in, `install.sh --with-pipewire`).** `tarkin-audio-tools`
starts one `pipewire` instance as the desktop user with
`PIPEWIRE_RUNTIME_DIR=/run/user/<uid>` and the `dsec` stack. `wireplumber` then
exposes the UCM devices as pro-audio sinks/sources, `pactl` can change the
default sink, and browsers get sound. This is the configuration the reference
project uses on Arch (as systemd user units; OpenRC has no user services, hence
the explicit per-user daemon).

## 4. Known gaps, stated — and what phase 23 closed

| Gap | Status after phase 23 |
|---|---|
| No `BootSequence` routing the DPCM front ends | **CLOSED.** The UCM profile is now a redirect to upstream alsa-ucm-conf's `MediaTek/mtk-rt5650`, which ships one. |
| Hand-asserted mixer control names (several not on rt5645) | **CLOSED.** One shared `codecs/rt5645/` sequence set, maintained upstream. |
| Profile duplicated by hand in two directories | **CLOSED.** One file; the retired pair is archived under `vendor/ucm-legacy/` and not installed. |
| Headphone volume control name asserted from a mixer layout | **CLOSED** by the same change: upstream names the control. |
| Codec node violated `realtek,rt5645.yaml` | **CLOSED.** `interrupts`, `cbj-sleeve-gpios`, `avdd-supply`, `cpvdd-supply`. |
| Codec and trackpad on the wrong I2C buses | **CLOSED.** Codec `i2c6`→`i2c2`, trackpad `i2c4`→`i2c7`, touchscreen `i2c2`→`i2c4`. |
| Two `pinmux` symbols that do not exist in the header | **CLOSED.** They made the tree unable to compile. |
| SCP clock referenced an undefined label (`vlpckgen` vs `vlpckgen_clk`) | **CLOSED.** Found while auditing this file's references. |
| HDMI/DP audio untested | **OPEN.** No `PCM_0_BE` dai-link; Tarkin's HDMI path is phase 24 work. |
| Bluetooth audio untested | **OPEN.** `bluez` is installed, nothing more is claimed. |
| **Nothing has been played on a CM1406** | **OPEN, and the point of §5.** |

The I2C correction deserves its own paragraph because it is the kind of error
that survives review. The DTS called the audio bus `i2c6` and put the trackpad on
`i2c4`. Neither came from a schematic: the bus numbers were carried over from the
ChromeOS phandle *names* (`ap_i2c_aud`, `ap_i2c_tchpad`) without resolving them.
Coreboot's `src/mainboard/google/skywalker/gpio.h` gives the authoritative map:

```
SCL2/SDA2  AP_I2C_AUD     -> &i2c2
SCL3/SDA3  AP_I2C_TPM     -> &i2c3
SCL4/SDA4  AP_I2C_TCHSCR  -> &i2c4
SCL5/SDA5  AP_I2C_SAR     -> &i2c5
SCL6/SDA6  AP_I2C_HDMI    -> &i2c6
SCL7/SDA7  AP_I2C_TCHPAD  -> &i2c7
```

quigon independently files its RT5682S at `&i2c2` with `PINMUX_GPIO55__FUNC_SCL2`
/ `GPIO56__FUNC_SDA2`, and its touchscreen at `&i2c4` with `GPIO59/60`. Two
separate sources, same answer. On the wrong bus the codec simply never answers,
which presents as "no card" — identical to a missing driver, which is what this
document used to blame.

## 4a. The diagnostic tool

`tarkin-audio-doctor` reports seven independent facts, because "audio works" is at
least seven facts and each can be true while the next is false:

```
driver     codec      card       playback   capture    pipewire   validated
```

The first five are automatic and cheap. `pipewire` is `n/a` when there is no
session to ask. `validated` is **never** anything but `not performed` until
`--validate` actually plays and records, and even then the tool says it could not
hear the result. A card existing is never reported as sound.

`--json` gives the same for a bug report. Exit 0 requires the card **and** a
playback PCM; a registered card alone exits 1.

## 5. How to test each thing on the CM1406

```sh
sudo tarkin-audio-doctor           # the seven checks; start here
sudo tarkin-audio-doctor --validate  # then actually play and record
sudo tarkin-audio                  # card present? verb listed? jack state? volumes?
sudo tarkin-audio --speaker-test   # speakers, whatever the jack says
sudo tarkin-audio --test           # current output (jack-aware)
sudo tarkin-audio --headphones     # force the jack route
sudo tarkin-audio --volume 60      # loudness, percent
sudo tarkin-audio --mic-test       # record 3 s, play it back
sudo tarkin-audio --watch          # plug/unplug the headset and watch it switch
python3 /usr/local/libexec/tarkin/audio-jack --status
```

`tarkin-audio-doctor` is the faster path: it prints one line per level and the
first `missing` line is the fault. The manual order below is the same logic.

Expected results, in the order that isolates a fault:

1. `tarkin-audio` prints the card and `HiFi` → the kernel side (codec + machine
   driver) is alive. If not, the kernel modules or the card are missing: run
   `sudo tarkin-bootcheck`.
2. `--speaker-test` gives sound → the Speaker route and the amplifiers work.
3. `--headphones` moves the sound → the jack route works.
4. `--watch` switches by itself when the plug moves → evdev jack detection works.
5. `--mic-test` records your voice → the DMIC and the capture path work.

Each step is independent; report which one fails. `tarkin-audio --watch` needs
`python3` and the jack input device to exist (`/sys/class/input/*/name` contains
`mt8189_rt5650 Headset Jack`). If it does not, jack detection is not wired on
this kernel build and `--headphones` remains a manual command.

## 7. Probing the front ends instead of guessing

`tarkin-audio` now ends its report with a PCM front-end probe: it walks
`/proc/asound/pcm` for the card, opens a null stream on every playback and
capture device in turn, and prints `opens` or `REFUSED` per device. That turns
the DPCM gap of section 4 from something a reader has to take on trust into
something visible on the machine in one command:

```sh
tarkin-audio            # ... "== PCM front ends", one line per device
```

If a playback front end is refused, the tool says so and points at section 4,
because PipeWire probes every PCM when it opens a profile and a refusal is what
makes it fall back to `pro-audio`. "opens" is deliberately weaker wording than
"plays": a null stream proves the route can be opened, not that sound reaches
the speaker.

The device number is taken from `/proc/asound/pcm`, which zero-pads it (`02`);
`hw:0,02` is not the string ALSA wants, so the padding is stripped. That detail
is covered by an offline test that feeds the classifier a fixed table with a
card-0 device, a deliberately refused device and a line belonging to card 1,
and checks that the verdicts and the "1/2" count are right.

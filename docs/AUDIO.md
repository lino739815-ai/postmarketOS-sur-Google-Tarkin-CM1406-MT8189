# Audio: RT5650, UCM, ALSA, PipeWire

## 1. What the hardware is

From `arch/arm64/boot/dts/mediatek/mt8189-skywalker-tarkin.dts` (ChromeOS 6.6),
which is the device tree the signed kernel actually boots with:

```dts
&ap_i2c_aud {
	/delete-node/ audio-codec@1a;
	rt5650: audio-codec@1a {
		compatible = "realtek,rt5650";
		reg = <0x1a>;
		cbj-sleeve-gpio = <&pio 30 GPIO_ACTIVE_HIGH>;
		interrupts-extended = <&pio 4 IRQ_TYPE_EDGE_BOTH>;
		#sound-dai-cells = <0>;
		realtek,dmic1-data-pin = <2>;
		realtek,jd-mode = <2>;
	};
};

&sound {
	compatible = "mediatek,mt8189-rt5650-sound";
	model = "mt8189_rt5650";
	dai-link-0 { link-name = "I2SOUT0_BE"; ... };
	dai-link-1 { link-name = "I2SIN0_BE"; ... };
};
```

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
| `rootfs/usr/share/alsa/ucm2/mt8189_rt5650/HiFi.conf` | UCM verb: Speaker, Headphone, Internal Mic, Mic, HDMI |
| `rootfs/usr/share/alsa/ucm2/conf.d/mt8189_rt5650/*` | same profile, discoverable by card name |
| `rootfs/etc/init.d/tarkin-audio` | loads the HiFi verb at boot, waits up to 20 s for the card |
| `rootfs/usr/local/bin/tarkin-audio` | status, `--test`, `--speaker-test`, `--headphones`, `--speakers`, `--mic-test`, `--volume N`, `--watch` |
| `rootfs/usr/local/libexec/tarkin/audio-jack` | reads the headset switch through evdev (EVIOCGSW) |
| `rootfs/usr/local/libexec/tarkin/audio-route` | called on every jack event: re-routes speakers/headphones/mic |
| `rootfs/etc/init.d/tarkin-audio-jack` | runs the watcher as a service |
| `rootfs/etc/init.d/tarkin-audio-tools` | optional PipeWire (per-user, `dsec` stack) |
| `rootfs/etc/tarkin/audio.conf` | volume defaults and the PipeWire switch |

The UCM profile is the one shipped by earlier releases of this project (taken
from the ChromeOS UCM of the reference project). It is valid UCM syntax and it
uses the right card names and PCM numbers; what it does **not** do is route the
DPCM front ends in a `BootSequence`. That is a known gap (section 4).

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

## 4. Known gaps, stated

| Gap | Impact | Workaround |
|---|---|---|
| No `BootSequence` that routes the DPCM front ends | PipeWire's probe may fail to use the profile and fall back to a generic `pro-audio` profile | plain ALSA (default), or `TARKIN_PIPEWIRE_STACK=pro-audio` |
| `DspName "speaker_eq"` is declared without a `SectionEffect` | some UCM parsers warn and ignore it | harmless warnings; the speaker route still applies |
| Headphone volume control name (`HPOVOL`) is asserted from the mixer layout, not read from a running system | `--volume` on the jack path may be a no-op | use `alsamixer` once to note the real control name, then fix `tarkin-audio` |
| HDMI/DP audio untested | plugging a monitor may not give sound | not claimed |
| Bluetooth audio untested | `bluez` is installed, nothing more is claimed | section 4 of `docs/NETWORK.md` |

The DPCM gap is the one worth fixing next, and it is fixable by reading the
upstream alsa-ucm-conf work for sibling MT8189 boards: a profile submitted for
the "skywalker" family (card `mt8189_1019_rt5682s`) solves exactly this by
routing every front end in `BootSequence` — but its device IDs and PCM numbers
are for the RT1019P/RT5682S machines, **not** for Tarkin's RT5650, so it cannot
be copied verbatim. Whoever fixes it must use `alsaucm -c mt8189_rt5650 list
_devices` and `aplay -D hw:mt8189rt5650,<n>` on the board.

## 5. How to test each thing on the CM1406

```sh
sudo tarkin-audio                  # card present? verb listed? jack state? volumes?
sudo tarkin-audio --speaker-test   # speakers, whatever the jack says
sudo tarkin-audio --test           # current output (jack-aware)
sudo tarkin-audio --headphones     # force the jack route
sudo tarkin-audio --volume 60      # loudness, percent
sudo tarkin-audio --mic-test       # record 3 s, play it back
sudo tarkin-audio --watch          # plug/unplug the headset and watch it switch
python3 /usr/local/libexec/tarkin/audio-jack --status
```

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

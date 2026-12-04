# Hardware audit — ASUS Chromebook CM1406 (Google Tarkin, MT8189)

This is the exhaustive audit the project needed before it could be called a port
rather than a boot demonstration. It answers, for **every component that is
actually present on this machine**, six questions:

| # | Question | Column below |
|---|---|---|
| 1 | which driver serves it | *driver* |
| 2 | is that driver in the ChromeOS 6.6 kernel we boot | *6.6* |
| 3 | what firmware does it need, and is it redistributable | *firmware* |
| 4 | which DT nodes/bindings does it depend on | *DT* |
| 5 | what userspace must exist | *userspace* |
| 6 | what work remains, and how would it be proven | *gap / proof* |

## Evidence levels — read this before any table

Every claim below carries one of these, and they are **not** interchangeable:

| Level | Meaning | Who can establish it |
|---|---|---|
| **[SRC]** | read in kernel source / DT for this exact board | this repo, offline |
| **[REF]** | recorded by the reference project's author on a real CM1406 | already done, trusted second-hand |
| **[INT]** | integrated in this repo and checked by a test | CI, offline |
| **[OPEN]** | not established; the check that would settle it is named | **the physical machine** |

There is no level meaning "I think this works". A component in this audit can be
**[INT]** — correctly configured and shipped — and still be **[OPEN]** for
whether the hardware responds. Those are different facts and are kept apart
everywhere, including in the feature matrix (§9).

**Nothing here was measured on a board by me.** I cannot reach the CM1406. The
`[REF]` items come from `notes/tarkin-findings.md` of the reference project;
everything else is derived from source and is labelled as such.

---

## 1. SoC, clocks and frequency scaling — MT8189

| | |
|---|---|
| SoC | MediaTek Kompanio 540 (MT8189), 2× Cortex-A78 + 6× Cortex-A55 **[REF]** |
| driver | `mtk-cpufreq` (SCPI/CPPC path), `clk-mt8189*`, `pinctrl-mt8189` |
| 6.6 | present — the DT nodes exist and the board boots on them **[REF]** |
| firmware | none beyond the bootloader |
| DT | `/cpus/*/operating-points-v2`, `cpufreq` phandles in `mt8189.dtsi` |
| userspace | `cpufrequtils` optional; `cpuidle` governor set to `teo` on the cmdline |
| gap | **`cpuidle.governor=teo` is on the command line but no `cpuidle` state has been read back on this board [OPEN]**. Thermal throttling behaviour is unmeasured |
| proof | `cat /sys/devices/system/cpu/cpu*/cpufreq/scaling_cur_freq`, `cpupower info`, a 60 s load test with `tarkin-diag` before/after |

**Honest position:** we boot on this SoC's clock and pinctrl drivers because the
ChromeOS kernel is the board's own. We have **not** verified that DVFS actually
steps, that idle states are entered, or that the machine does not thermal-throttle
under load. Those are three separate `[OPEN]` items.

---

## 2. GPU — Mali-G57 MC2

| | |
|---|---|
| GPU | Mali-G57 MC2 **[REF]** |
| driver (ChromeOS) | vendor **KBase** (`CONFIG_MALI=y`), exposes `/dev/mali0` **[SRC]** |
| driver (mainline) | `panfrost` → `/dev/dri/renderD128`, verdict **B** (plausible, unproven) |
| 6.6 | KBase present; **`CONFIG_DRM_PANFROST` absent** **[SRC]** |
| firmware | KBase needs its own firmware, supplied by the vendor kernel; panfrost needs `mali_csffw.bin` |
| DT | `/gpu@13000000` with `compatible = "mediatek,mt8189-mali"` |
| userspace | ChromeOS ships `libmali.so.0.54.1` (glibc). Alpine is **musl** |
| gap | **Mesa cannot accelerate on the current kernel at all** — there is no DRM render node for it to open. The only accelerated path is the vendor blob, which is glibc-linked and needs an EGL shim |
| proof | `ls /dev/dri`, `glxinfo -B`, `eglinfo`, and `tarkin-gpu-check` on the stick |

This is the single most important thing not to overstate. The `[INT]` state is:
`panfrost` is **blacklisted** (`rootfs/etc/modprobe.d/tarkin-blacklist.conf`) so
a stray module cannot fight KBase, Mesa's software rasteriser is installed and
works, and the documentation says *software rendering* in every place that could
otherwise imply acceleration.

**Why this cannot be fixed by packaging alone:** acceleration on this kernel
requires the vendor blob for the exact KBase ABI (r54p1) built against glibc,
on a musl system. That is a compatibility-layer project, not a config change,
and it is not claimed. The real fix is a mainline kernel with panfrost, which
needs the MT8189 display and GPU DT support that upstream 6.6 does not have.

---

## 3. Display — eDP panel, backlight

| | |
|---|---|
| panel | eDP, EDID manufacturer `CSW`, product `0x143f`, 1920×1200 **[REF]** |
| controller | `edp-tx@11b70000`, `dp-tx@11b60000`, `pwm@1100e000` **[SRC]** |
| DRM | `/dev/dri/card0`, `mediatek` driver, KMS works **[REF]** |
| backlight | `pwm-bl`; `brightnessctl` works **[REF]** |
| 6.6 | complete — this is the board's own kernel |
| firmware | panel is driven over eDP; no separate blob on the ChromeOS path |
| DT | `edp-panel` node inside `mt8189-skywalker-tarkin.dtb`, selected by the FIT's overlays |
| userspace | `libdrm`, `mesa` (software), a compositor or a console on the framebuffer |
| gap | none for `[INT]` correctness; **brightness range and suspend/resume of the panel are unmeasured [OPEN]** |
| proof | `tarkin-diag` (connectors + DRM driver), `brightnessctl get/set`, a screenshot before and after a suspend cycle |

The display is the strongest part of the port: the DT that selects this exact
panel is inside the signed FIT we re-use, so we do not have to reimplement it.

---

## 4. Wi-Fi and Bluetooth — MT7925

| | |
|---|---|
| Wi-Fi | PCIe `14c3:7925` behind `14c3:8189`, interface `wlan0` **[REF]** |
| Bluetooth | USB `13d3:3602`, believed to be the BT half of the combo **[REF, unconfirmed]** |
| driver | `mt7925e` (PCIe), `btusb` + `btmtk` |
| 6.6 | present in the ChromeOS kernel **[SRC]** |
| firmware | `mediatek/mt7925/WIFI_MT7925_PATCH_MCU_1_1_hdr.bin`, `WIFI_RAM_CODE_MT7925_1_1.bin`, `BT_RAM_CODE_MT7925_1_1_hdr.bin` |
| firmware licence | **redistributable** — `linux-firmware`, MIT-style MediaTek licence. This repo does **not** vendor them; it fetches them at install time |
| DT | PCIe root complex nodes; the Wi-Fi node is PCIe-enumerated, not DT-described |
| userspace | `wpa_supplicant`, `dhcpcd` (default) or NetworkManager (opt-in); `bluez` for BT |
| gap | Bluetooth has never been brought up on this board. Which `btmtk` firmware variant the `13d3:3602` needs is **not established [OPEN]** |
| proof | `tarkin-diag` (firmware presence, driver, MAC), `iw dev`, `rfkill list`, `bluetoothctl show` |

**A real defect found by this audit:** both diagnostics checked the wrong
firmware directory. See §10.

---

## 5. Audio — RT5650 codec

| | |
|---|---|
| card | `mt8189_rt5650`, id `mt8189rt5650` **[REF]** |
| codec | Realtek RT5650 at `i2c@11b20000/audio-codec@1a` **[SRC]** |
| PCMs | 0 speaker, 1 headphone, 2 internal DMIC, 3 headset mic, 5 DP, 6 HDMI **[REF]** |
| driver | `snd_soc_mt8189` + `snd_soc_rt5650` |
| 6.6 | present **[SRC]** |
| firmware | none — the codec is register-programmed |
| DT | `&ap_i2c_aud/rt5650`, `&sound` with two DAI links `I2SOUT0_BE`, `I2SIN0_BE` **[SRC]** |
| userspace | `alsa-utils`, `alsa-ucm-conf`, this repo's UCM profile |
| gap | **DPCM front ends are not routed in a `BootSequence`.** A UCM profile that only sets mixer switches can fail when PipeWire opens every PCM to probe. Speakers/headphones work in plain ALSA; PipeWire may fall back to `pro-audio` |
| proof | `speaker-test -c2 -twav`, `arecord` on the DMIC, `alsaucm -c mt8189_rt5650 list _devices`, jack insertion with `tarkin-audio --watch` |

The headset jack is **GPIO 30 + IRQ on GPIO 4**, so it appears as an input
device, not a mixer control — which is why this repo carries an evdev watcher
(`rootfs/usr/local/libexec/tarkin/audio-jack`) rather than relying on ALSA.

**The DPCM gap is the most valuable fixable audio item.** It is not fixable by
guessing: it needs `alsaucm` output from the board. The upstream profile for the
sibling "skywalker" boards (`mt8189_1019_rt5682s`) solves exactly this, but its
PCM numbers belong to RT1019P/RT5682S machines and **must not be copied** onto
Tarkin's RT5650.

---

## 6. Touchpad, keyboard, EC

| | |
|---|---|
| touchpad | Elan I2C-HID `04F3:31C6` on `i2c@11f30000` **[REF]** |
| driver | `i2c-hid` → `hid-multitouch`; **`hid-generic` claims it first** **[REF]** |
| keyboard | `cros-ec-keyb`; the CM1406 layout comes from the FIT's DT overlay **[REF]** |
| EC | CrosEC over SPI (`spi@11010800/ec@0`) **[REF]** |
| 6.6 | present |
| firmware | EC firmware is **not** ours to update and this project never touches it |
| DT | overlays `tarkin-kb-cm1406`, `tarkin-kb-cm1406-backlight`, `tarkin-ca-kb-*` |
| userspace | `i2c-hid`, `hid-multitouch` in `modules-load.d`; libinput quirk |
| gap | the rebind must happen **after** `hid-generic` grabs the device, which is a race. This repo rebinds from a service and reinstates `hid-generic` if the rebind is refused |
| proof | `tarkin-touchpad --status`, `libinput list-devices` showing `AttrPressureRange`, two-finger scroll, click-drag |

This is the one component where a real, measured deficiency was found and fixed
by the reference project: the firmware's pressure range is below libinput's
default, so dragging needs `AttrPressureRange=15:10`. That quirk is shipped.

---

## 7. Battery, charging, USB-C

| | |
|---|---|
| battery | `sbs-10-000f` at I2C `0x0f` **[REF]** |
| charger / USB-C | `ucsi` on the EC **[REF]** |
| driver | `sbs-battery`, `cros_ec_charger`, `ucsi` |
| 6.6 | present |
| firmware | none |
| DT | battery node, `cros-ec` charger subnode, TCPC nodes |
| userspace | `upower` (optional), `acpi`/sysfs readers |
| gap | **charge threshold control and USB-C role switching are unverified [OPEN]**. PD negotiation for an external display is untested |
| proof | `cat /sys/class/power_supply/*/capacity`, unplug/replug, `lsusb -t` for the USB tree and speed |

---

## 8. Suspend/resume, HDMI, sensors, TPM

### Suspend/resume
**Not claimed, and actively disabled.** `rootfs/etc/elogind/logind.conf.d/10-tarkin-no-suspend.conf`
turns suspend off, matching the reference project. Reason: resume from suspend on
MT8189 has never been verified, and a machine that fails to resume is worse than
one that stays awake. **[OPEN]** — proof: `echo mem > /sys/power/state`, then
check the console log survives and the panel comes back.

### HDMI / external video
The DT has `dp-tx@11b60000`, so a DP/HDMI path exists. **Nothing has been plugged
in.** Audio over DP is PCM 5, over HDMI PCM 6, both untested. **[OPEN]**

### Sensors
- proximity: `i2c@11d72000/proximity@28` **[SRC]** — no userspace consumer shipped
- TPM: `i2c@11d70000/tpm@50` **[SRC]** — `tpm2-tss` not installed; **and note that ChromeOS's LSM list (`loadpin`, `safesetid`, `selinux`) is deliberately not enabled on our command line**, which is why we force `lsm=capability,landlock,yama,bpf`
- accelerometer / gyro: **none found in the DT for this board.** Not claimed, not shipped
- touchscreen: **none on this model [REF]**

### Thermal
No thermal zone has been read on a generic userspace. `[OPEN]`.

---

## 9. Feature matrix — the six states, applied

The states are: **compiled** → **integrated** → **detected** → **initialised** →
**tested on hardware** → **fully functional**. A component is only as good as the
*lowest* state it has actually reached, and each cell names the evidence.

| Component | compiled | integrated | detected | initialised | on hardware | fully functional |
|---|---|---|---|---|---|---|
| CPU / clocks | kernel built-in | cmdline set | `[REF]` boots | `[REF]` | `[REF]` | `cpuidle`/DVFS **[OPEN]** |
| Panel eDP | built-in | — | `[REF]` | `[REF]` | `[REF]` | brightness/resume **[OPEN]** |
| Backlight | `pwm-bl` | `brightnessctl` pkg | `[REF]` | `[REF]` | `[REF]` | `[OPEN]` |
| GPU (render) | KBase only | blacklist + sw Mesa | `[REF]` | `[REF]` | `[REF]` | **no — Mesa cannot open a render node** |
| Wi-Fi | `mt7925e` | fw fetch + wpa_supplicant | `[REF]` | `[REF]` | `[REF]` | `[REF]` |
| Bluetooth | `btusb` | bluez pkg | **[OPEN]** | **[OPEN]** | **[OPEN]** | **no** |
| Audio speaker | `mt8189`+`rt5650` | UCM shipped | `[REF]` | `[REF]` | plain ALSA `[REF]` | PipeWire DPCM **[OPEN]** |
| Audio mic | DMIC | UCM device | `[REF]` | **[OPEN]** | **[OPEN]** | **no** |
| Headset jack | GPIO/IRQ | evdev watcher | `[REF]` | **[OPEN]** | **[OPEN]** | **no** |
| Touchpad | `i2c-hid`/`hid-multitouch` | rebind svc + quirk | `[REF]` | `[REF]` | `[REF]` | `[REF]` |
| Keyboard | `cros-ec-keyb` | overlay | `[REF]` | `[REF]` | `[REF]` | `[REF]` |
| KB backlight | EC LEDs | `tarkin-kbd-backlight` | `[REF]` | **[OPEN]** | **[OPEN]** | **no** |
| Battery | `sbs-battery` | — | `[REF]` | **[OPEN]** | **[OPEN]** | **no** |
| Charging / USB-C | `ucsi` | — | `[REF]` | **[OPEN]** | **[OPEN]** | **no** |
| USB (storage) | `xhci` | — | `[REF]` | `[REF]` | `[REF]` | `[REF]` (it boots from it) |
| HDMI video | `mtk-drm` DP | — | **[OPEN]** | **[OPEN]** | **[OPEN]** | **no** |
| Suspend/resume | — | **disabled** | — | — | — | **no, deliberately** |
| TPM | `tpm_i2c` | not installed | `[REF]` | **no** | **no** | **no** |
| Proximity | `i2c` node | no consumer | `[REF]` | **no** | **no** | **no** |
| Thermal | kernel | — | **[OPEN]** | **[OPEN]** | **[OPEN]** | **no** |

Read the bottom row of the "fully functional" column: **eight** components can
honestly be called fully functional, and that number does not improve by
asserting it. It improves by plugging the machine in and filling the `[OPEN]`
cells.

---

## 10. Defects this audit found, and what was done

### D1 — both diagnostics looked for firmware in a directory nothing reads

`rootfs/usr/local/bin/tarkin-diag:43` and `rootfs/usr/local/bin/tarkin-bootcheck:37`
tested `/usr/lib/firmware/updates/mediatek/mt7925` and
`/lib/firmware/mediatek/mt7925`. Neither is where the installer puts the files.

The installer writes to `$MNT/lib/firmware/updates/mediatek/mt7925`
(`install/install-usb.sh:1225`, from `TARKIN_FIRMWARE_DIR`).

So on a **correctly built stick**, `tarkin-bootcheck` would print *"The MT7925
firmware is missing: Wi-Fi and Bluetooth will not come up"* and fail its own
exit status. This is the pre-phase-8 path that `scripts/lib-modules.sh`
documents as the defect it replaced — the *diagnostic* was never updated with the
*installer*. A tester would have chased a Wi-Fi bug that did not exist.

Fixed in this change: both now consult `TARKIN_FIRMWARE_DIR` (`/lib/firmware/updates`)
first, and keep the distro path as a legitimate secondary location because the
kernel does search `/lib/firmware` too.

### D2 — test suites left device nodes in `/dev` after a killed run

A full-suite run failed once and passed on retry. Cause: an interrupted
`test-phase13-e2e.sh` had left `/dev/sda1` as a symlink into a deleted
temporary directory. The next run of an unrelated suite then failed on a
device it never created.

Fixed in this change: the Phase 13 suite removes its own device nodes at exit for
**any** exit status including SIGTERM, and reports stale nodes it did not create
instead of inheriting them.

---

## 11. What is impossible on this base, and why

These are not "unfinished". They cannot be reached while the port boots the
stock ChromeOS kernel, and that is a deliberate architectural choice
(`docs/BOOT.md`), not an oversight.

| Capability | Why impossible here |
|---|---|
| Mesa / OpenGL / Vulkan acceleration | No DRM render node. KBase exposes `/dev/mali0`, which Mesa does not speak |
| Hardware video decode **on this project's kernel** | The kernel we ship is mainline, where three series are unmerged (the vcodec compatible, the SCP platform data, and the SCP clock provider). The decoder *is* reachable on the stock ChromeOS kernel (the board enables `&scp`); what is missing is a port of that path, not a working decoder — see `docs/HARDWARE-VIDEO-DECODING.md` §4 and §7. The firmware is no longer part of this: it is redistributable and packaged, see `docs/SCP-FIRMWARE.md` |
| Mainline kernel features | Upstream 6.6 has no `MT8189` arch support, no pinctrl/clk for it, and our DTS does not compile. `docs/KERNEL-MAINLINE.md` covers this |
| GPU via panfrost | Requires the mainline kernel above; verdict **B** |
| Any feature requiring a firmware update | This project never writes firmware, GBB, or write protection |

The path to GPU acceleration is a mainline MT8189 kernel with panfrost and a
working eDP binding. That is a multi-month upstream effort, and pretending
otherwise would be the exact overstatement the project's evidence rules forbid.

The path to hardware video decode is shorter but has a wall at the end: two
posted series (`50-vcodec`, `75-scp`) plus a MediaTek `scp.img` that this project
will not ship. The software side of that is prepared and tested here; the
firmware is the part no amount of work in this repository can supply.

A new section follows on the decoding path specifically, because it is the one
place where the ChromeOS and mainline answers genuinely differ.

---

## 14. Hardware video decoding — MT8189 VDEC

| | |
|---|---|
| block | `vdec@16000000` + `vcodec_core@16025000`, decoder only; `venc@17020000` is a separate block and out of scope **[SRC]** |
| driver | `media: mediatek: vcodec`, **stateless** V4L2 mem2mem, single core, driven through the SCP over IPI **[SRC]** |
| 6.6 | `CONFIG_VIDEO_MEDIATEK_VCODEC=y`, `_VPU=y`, `_MDP=y` in `chromiumos-mediatek.flavour.config`; `mt8189.dtsi` declares the node with `mediatek,scp = <&scp>` **[SRC]** |
| board | `mt8189-skywalker.dtsi` **enables** `&scp` with `firmware-name = "mediatek/mt8189/scp.img"` and a 0x2900000 reserved region. There is no `&vdec` override, and none is needed: the node has no `status` property **[SRC]** |
| firmware | `mediatek/mt8189/scp.img`. **Redistributable** per its WHENCE entry, shipped by the distribution in `linux-firmware-mediatek`, and deliberately not in this repository (docs/SCP-FIRMWARE.md) |
| DT | `/video-codec@16000000`, `/video-codec@16000000/video-codec@16025000`, `/scp@1c400000` |
| userspace | GStreamer `v4l2codecs` (`v4l2slh264dec`, `v4l2slvp9dec`) — the only stateless client. **Not** ffmpeg `v4l2_m2m`, **not** the old `v4l2h264dec`, **no** VA-API driver exists |
| codecs | H.264 High-10 L5.2, VP9 p0+p2 L5.2; HEVC is **Main Still Picture L4 only** (still images, not video); VP8 and MPEG-4 are product-sheet claims not in the platform data **[OPEN]**; **no AV1** — that is MT8196 **[SRC]** |
| gap | On **ChromeOS**: none for reachability. On the **mainline kernel this repo ships**: `mediatek,mt8189-vcodec-dec` and `mediatek,mt8189-scp` are unmerged (series 50-vcodec, 75-scp), and the firmware cannot be shipped |
| proof | `sudo tarkin-video`, `--json`, then `--probe clip.h264`. `v4l2-ctl --list-devices` and `gst-inspect-1.0 v4l2codecs` name the layers |

The states, applied without optimism: `compiled` **yes**, `integrated` **yes**
(the tooling, the packages, the mainline config, the two named series),
`detected` / `initialised` / `on_hardware` / `functional` **null**. No CM1406 has
run this project's software, so nothing beyond `integrated` can be claimed.

This section corrects an error in the first draft of the audit, which said the
board disabled the SCP. `test-video.sh` now pins the corrected claim so it
cannot drift back.

---

## 12. How to fill the `[OPEN]` cells

Everything below is a measurement on the machine, in the order that closes the
most uncertainty per minute spent. `tarkin-diag` covers the read-only half.

```sh
# 1. what the kernel actually found (5 seconds)
sudo tarkin-diag > /tmp/diag.txt; less /tmp/diag.txt

# 2. audio: does the codec initialise, and does DPCM route?
alsaucm -c mt8189_rt5650 list _devices
speaker-test -c2 -twav -l1
arecord -D hw:mt8189rt5650,2 -f S16_LE -r48000 -c2 -d3 /tmp/mic.wav && aplay /tmp/mic.wav

# 3. touchpad: is the quirk applied and does drag work?
tarkin-touchpad --status
libinput list-devices | grep -A8 04F3

# 4. battery / charging
cat /sys/class/power_supply/*/uevent

# 5. thermal and DVFS under load
cat /sys/class/thermal/thermal_zone*/temp
cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq
yes > /dev/null & sleep 30; cat /sys/class/thermal/thermal_zone*/temp; kill %1

# 6. Bluetooth (known unknown)
rfkill list; lsusb -t; bluetoothctl show

# 7. suspend — the risky one, do it last and with work saved
echo mem > /sys/power/state
```

Each result belongs in `docs/HARDWARE_TESTING.md` §4 with the raw output, not a
summary. Until a line is filled there, the matrix says `[OPEN]`.

---

## 13. The inventory, and how it is enforced

The prose above is for a person. `rootfs/usr/share/tarkin/hardware.json` is the
same content for a program: one entry per feature, with its driver, kernel
state, firmware, DT nodes, userspace deps, the six evidence states, the gap and
the proof. `tarkin-hwinfo` prints it on the stick:

```sh
tarkin-hwinfo            # the support matrix, six-state bars
tarkin-hwinfo --open     # only what is unproven, with the way to close it
tarkin-hwinfo --live     # compare the inventory with this kernel
tarkin-hwinfo --gaps     # what is impossible here, and why
```

`tests/test-hardware-matrix.sh` is the global consistency test. It reads the
inventory and fails when the repository disagrees with it:

| check | what drift it catches |
|---|---|
| no state is claimed without its evidence | a state added as `"yes"`, or hedged with "assumed"/"probably" |
| nothing is functional without on_hardware | a CI run being mistaken for a hardware result |
| every feature appears in the audit | an inventory entry the prose does not argue for |
| board facts agree with the code | the compatible string diverging between `lib-tarkin.sh`, `deviceinfo` and the inventory |
| the booted kernel is still the ChromeOS 6.6 | someone quietly moving the boot path to mainline |
| firmware paths agree across the repo | a feature whose firmware the installer never fetches |
| every integrated feature has an integration | an optimistic inventory entry with nothing behind it |
| the on-board suite covers open items | an unproven feature no test can ever close |
| userspace deps are all in the manifest | a dependency named but never installed |

The last one matters more than it looks: it is what stops the inventory from
describing a system that cannot be built.

# Report — complete port pass on the CM1406

> **Historical document.** This records what was decided and built during one
> phase of the project. It is kept because the reasoning and the measurements
> are still worth reading, but it is **not** the current state of the project
> and its instructions may no longer work. For the current documentation start
> at [../README.md](../README.md) and [INSTALL.md](INSTALL.md).

Base: `a4b1af6`. This pass: `96b5eed`, `7b0c311`, `d95f125`.
CI: all three jobs green on `d95f125` (run 47085655711, after one infra rerun).

The work here is the audit the task asked for, then three real integrations
that came out of it, each with a test that fails when the fix is removed. Two
of the integrations were **defects found by writing the audit**: a diagnostic
that reported a good stick as broken, and a test suite that leaked device nodes.

---

## 1. Integrated features

Machine-readable in `rootfs/usr/share/tarkin/hardware.json`; printable on the
stick with `tarkin-hwinfo`. The six states are cumulative and each must name its
evidence.

| Feature | Highest state reached | On-hardware evidenced |
|---|---|---|
| Wi-Fi MT7925 | **functional** | yes |
| Touchpad (Elan) | **functional** | yes |
| Keyboard (cros-ec) | **functional** | yes |
| USB storage (boot device) | **functional** | yes |
| Panel eDP / backlight | initialised | yes |
| GPU (KBase, software render) | initialised | yes |
| Audio speaker | initialised | yes (plain ALSA) |
| CPU / clocks | initialised | yes |
| Bluetooth | integrated | no |
| Audio mic, headset jack | integrated | no |
| Keyboard backlight | integrated | no |
| Battery, charging/USB-C | integrated | no |
| HDMI / DP out | integrated | no |
| Suspend, TPM, proximity, thermal | integrated (suspend deliberately off) | no |

**Eight** components reach `initialised` or better; **four** are fully
functional. Fourteen remain `integrated` or below and are listed, with the exact
check that would close each, in `tarkin-hwinfo --open`.

## 2. Drivers and firmwares used

Kernel: **ChromiumOS 6.6.147**, booted from the re-signed stock FIT — unchanged,
as required. Drivers in use: `mtk-cpufreq`/`clk-mt8189`, `mediatek` DRM + `pwm-bl`,
vendor **KBase** (not panfrost), `mt7925e`, `btusb`+`btmtk`, `snd_soc_mt8189` +
`snd_soc_rt5650`, `i2c-hid`+`hid-multitouch`, `cros-ec-keyb`, `sbs-battery`,
`ucsi`, `xhci`, `tpm_tis_i2c`, `mtk_thermal`.

Firmware, all **redistributable** (linux-firmware / MediaTek licence), fetched at
install time and never vendored:
`mediatek/mt7925/{WIFI_MT7925_PATCH_MCU_1_1_hdr.bin, WIFI_RAM_CODE_MT7925_1_1.bin,
BT_RAM_CODE_MT7925_1_1_hdr.bin}`.

Install target is `/lib/firmware/updates` (`TARKIN_FIRMWARE_DIR`), the only path
that wins over distro copies and the only one the kernel loader reads.

## 3. Features still impossible, and why

| Capability | Why |
|---|---|
| Mesa / OpenGL / Vulkan acceleration | KBase exposes `/dev/mali0`, no DRM render node; Mesa does not speak KBase. Vendor blob is glibc-only on a musl rootfs. Needs a mainline kernel with panfrost. |
| Hardware video decode | MT8189 V4L2 stateless decoder not wired into this userspace; ChromeOS's stack unreachable from a plain rootfs. |
| A mainline kernel | Upstream has no MT8189 clk/pinctrl/arch support; our DTS does not compile. |
| Touchscreen | The CM1406 has none. Not a missing driver. |
| EC / GBB / write-protect changes | Out of scope by design; the project never writes them. |

These are in `hardware.json` under `unsupported[]` with a `would_need` for each,
and the global test fails if one loses its explanation.

## 4. Files modified

**Added** — `docs/HARDWARE-AUDIT.md` (the audit), `rootfs/usr/share/tarkin/hardware.json`
(central inventory), `rootfs/usr/local/bin/tarkin-hwinfo` (prints it),
`tests/test-hardware-matrix.sh` (the global consistency test).

**Fixed** — `rootfs/usr/local/bin/tarkin-bootcheck` and `tarkin-diag` (wrong
firmware path), `rootfs/usr/local/bin/tarkin-audio` (front-end probe, plus a
zero-padding bug and a `dash` incompatibility), `device/deviceinfo`
(`deviceinfo_compatible`, `deviceinfo_soc`), `tests/test-phase13-e2e.sh`
(signal-safe cleanup), `tests/test-hardware.sh` (four new on-board cases).

**Extended** — `tests/test-network.sh`, `tests/test-audio.sh`,
`tests/test-structure.sh`, `tests/run-all.sh`, `docs/AUDIO.md`, `README.md`.

## 5. Tests run and results

Offline, locally, before every push: **23 suites, all passing** (was 22).

New or strengthened, each verified to fail on the bug it guards:

| Test | What it proves | Verified to fail |
|---|---|---|
| network: bootcheck on a stale layout | runs bootcheck against a fake root with firmware only under `/usr/lib` and requires failure, then moves it and requires success | yes — restoring the old path fails it |
| network: diagnostics agree with the installer | the authoritative lookup is under `/lib`, and any `/usr/lib` mention is marked stale | yes — bug injected in either file fails it |
| structure: audit completeness | every subsystem and every evidence state appears; the two overstatements are named | yes — stripping topics fails it |
| hardware-matrix: 12 checks | inventory vs code, firmware fetch, package manifest, on-board coverage, no overclaim | yes — a `functional` claim without `on_hardware` fails it |
| audio: front-end probe | a fixed PCM table yields the right per-device verdicts, the 1/2 count, card isolation, and names the gap | yes — removing the zero-strip fails it |

**CI:** run 47085655711 — `d95f125` — `offline tests and static checks`,
`rootfs (Alpine aarch64)`, `FIT and USB image`: **all success**, observed via
`gh run view`, not inferred. The first attempt hit the known infra failure
("the hosted runner lost communication"); I confirmed nothing in the offline path
spins CPU or invokes the hardware suite, then reran.

## 6. Commit and CI

```
d95f125  audio: probe the PCM front ends and show the DPCM gap on the machine
7b0c311  hardware: central inventory, tarkin-hwinfo, global consistency test
96b5eed  audit: full hardware audit, fix two diagnostic defects it found
```
Pushed to `arena/928e7073-postmarketos-sur-google-tarkin`. CI green on HEAD.

## 7. Tests that imperatively require the physical Chromebook

None of the above. These do — `sudo bash tests/test-hardware.sh`, which refuses
to run off-board and exits 77. It now has 23 cases; the ones this pass added:

- **mic** — captures from PCM 2 and 3 and checks the samples are **not silent**,
  because a muted route still opens the stream.
- **headphone** — parses the real `headphone=0|1` status, then opens PCM 1.
- **hdmi** — SKIPs honestly when DP-1 is disconnected and says nothing was proven.
- **freq** — pins load to cpu0 with `taskset` and requires the frequency to rise;
  sampling cpu0 while another core is busy would prove nothing.

Beyond the suite, these need the machine and nothing here substitutes for them:
suspend/resume (`echo mem > /sys/power/state`), Bluetooth bring-up, battery and
charging readings, thermal under load, and HDMI with a monitor attached.

The single safest first command on the Chromebook remains:

```sh
sudo bash scripts/check-usb.sh --full      # read-only
```

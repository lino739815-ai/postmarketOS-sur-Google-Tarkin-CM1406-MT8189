# postmarketOS on the ASUS Chromebook CM1406 (Google Tarkin, MT8189)

[![offline tests and static checks](https://github.com/lino739815-ai/postmarketOS-sur-Google-Tarkin-CM1406-MT8189/actions/workflows/build.yml/badge.svg?branch=arena%2F928e7073-postmarketos-sur-google-tarkin)](https://github.com/lino739815-ai/postmarketOS-sur-Google-Tarkin-CM1406-MT8189/actions/workflows/build.yml)

This badge is the only one in this README, and it means one thing: the offline
test suites, the shell lint, the rootfs build and the FIT/USB image check pass
on the latest commit. It is **not** a hardware claim — nothing in CI has ever
run on a CM1406. See the status box below for what is and is not verified.

An experimental **postmarketOS** port to the ASUS Chromebook CM1406 — the
"Detachable CM14" built on the MediaTek **MT8189** (Kompanio 540) SoC. It boots
from a **USB stick**, without opening the machine, without soldering, and
without touching the ChromeOS firmware.

> ## ⚠️ Status: experimental, and **not yet verified on real hardware**
>
> **No physical boot test of this project is claimed.** Every hardware claim in
> this repository is either read from kernel source, or comes from the
> reference project's author, and each one says which. An independent tester
> with a CM1406 has not yet reported results.
> See [`docs/HARDWARE-AUDIT.md`](docs/HARDWARE-AUDIT.md) for exactly what is
> proven and what is not, and [`docs/HARDWARE_TESTING.md`](docs/HARDWARE_TESTING.md)
> for the procedure that would settle it.

## How it works

The key idea is to **not replace the ChromeOS kernel**:

> We take the Chromebook's **own signed ChromeOS kernel**, re-sign it with the
> developer keys that already live in ChromeOS, and give it a command line that
> mounts a postmarketOS root filesystem. That kernel already knows how to drive
> this exact panel, keyboard, GPU and Wi-Fi. A generic kernel does not.

Everything the board needs is inside the stock **FIT** image: the
`mt8189-skywalker-tarkin` device tree plus five board overlays. The project
re-signs that blob unchanged (body verbatim, `--flags 0`, which is mandatory on
this board) and never rebuilds it — so the device tree, the overlays and the
panel wiring are the vendor's, not a reconstruction.

Consequences that follow from this choice, stated plainly:

| | |
|---|---|
| Kernel | ChromiumOS **6.6.147**, from the machine itself |
| Firmware / boot chain | coreboot + **depthcharge**; unchanged, never written |
| GPU acceleration | **Not with Mesa.** KBase gives no render node, so Mesa/panfrost cannot accelerate. An **experimental** vendor path exists (`docs/VENDOR-GPU.md`) and is **untested on this rootfs**; until someone runs it on a CM1406, the desktop is software-rendered. |
| Root filesystem | postmarketOS edge (Alpine, OpenRC, `apk`) |
| eMMC | **Never written** by this project unless you explicitly run the eMMC installer |

## Hardware support

Statuses are cumulative and each requires evidence. The authoritative,
machine-readable version is [`rootfs/usr/share/tarkin/hardware.json`](rootfs/usr/share/tarkin/hardware.json);
print it on the machine with `tarkin-hwinfo`.

| Component | Status | Known limitations |
|---|---|---|
| Internal eDP panel (1920×1200) | boots and displays | Brightness range and behaviour across suspend unmeasured |
| Backlight | works | Usable range unmeasured |
| Keyboard (cros-ec) | **fully functional** | — |
| Touchpad (Elan I2C-HID) | **fully functional** | Needs a rebind to `hid-multitouch` and a libinput pressure quirk; both shipped |
| USB storage (the boot device) | **fully functional** | — |
| Wi-Fi (MT7925) | **fully functional** | — |
| Audio — speakers | initialised | Plain ALSA works. PipeWire has a known DPCM front-end gap (`docs/AUDIO.md` §4) |
| Audio — microphones, headset jack | integrated, unverified | Capture has never been recorded on the board |
| GPU (Mali-G57) | software rendering only | **Acceleration impossible** on this kernel |
| Bluetooth (MT7925 combo) | integrated, unverified | USB id is second-hand; never brought up |
| Battery / charging / USB-C | integrated, unverified | No reading has been taken on the board |
| HDMI / DisplayPort out | integrated, unverified | Nothing has been plugged in |
| Keyboard backlight | integrated, unverified | — |
| Suspend / resume | **disabled on purpose** | Resume unverified; a machine that fails to resume is worse than one that stays awake |
| TPM, proximity sensor, thermal | integrated | No userspace consumer |
| Touchscreen | **absent** | The CM1406 has none. Not a missing driver. |
| Hardware video decode | **not supported** | The MT8189 V4L2 decoder is not wired into this userspace |

`tarkin-hwinfo --open` lists what is unproven together with the command that
would close each item. `tarkin-hwinfo --gaps` lists what cannot be done here and
why.

## Requirements

1. An **ASUS Chromebook CM1406** (google-tarkin, MT8189).
2. **Developer mode enabled** (`Esc + Refresh + Power`, then `Ctrl+D`).
3. A **USB stick of 8 GB or more** (16 GB is comfortable; the installer refuses anything under about 4 GiB) — **it will be erased**.
4. **Internet access** from ChromeOS: the root filesystem and packages are
   downloaded during installation.
5. About **10 minutes**, plus patience for the first boot.

You do not prepare anything by hand. The installer checks the board, the tools,
the developer keys and the running kernel before it writes anything.

## Installation overview

All of it happens **in ChromeOS, on the CM1406 itself**. Nothing from another
machine, nothing over SSH. The full procedure, including screenshots-free
step-by-step detail and every failure mode, is in
**[`docs/INSTALL.md`](docs/INSTALL.md)**.

**1. Enter VT2.** In ChromeOS press `Ctrl + Alt + Refresh` (that is the `→`
arrow on the top row), then log in as `chronos`. This is a real console and it
can run `sudo`, which is why installation happens here.

Two shells exist and they are not equivalent: the crosh terminal
(`Ctrl+Alt+T`, then `shell`) has the correct keyboard layout but **cannot run
`sudo`**; VT2 can run `sudo` but has a US QWERTY keyboard. Downloads done in
either place are shared, so unzipping in crosh and installing in VT2 works.

**2. Get the repository.** ChromeOS usually has **no `git`**, so the reliable
route is to download the ZIP in Chrome and unzip it:

```sh
cd ~/Downloads
# after downloading the ZIP from GitHub in the browser:
unzip postmarketOS-sur-Google-Tarkin-CM1406-MT8189-*.zip
cd postmarketOS-sur-Google-Tarkin-CM1406-MT8189-*
```

If `git` does happen to be present, cloning works the same way.

**3. Check, without writing anything.** This lists the disks, says which are
usable and why the others are not:

```sh
sudo bash install.sh --select-only
```

A full read-only preparation check (tools, board, devkeys, FIT validation):

```sh
sudo bash scripts/preflight-tarkin.sh
```

**4. Plug in the USB stick and install.**

On the Chromebook itself, with nothing but ChromeOS, the entire procedure is one
command and **needs no git**:

```sh
bash bootstrap.sh
```

It fetches the pinned commit's archive over HTTPS, checks it is that commit,
checks the installer's files are inside, unpacks to a temporary directory, runs
the installer, and cleans up however it exits. `--from FILE` does the same with
an archive you downloaded elsewhere; `--sha256 H` also pins the bytes. See
[`bootstrap.sh`](bootstrap.sh) for the argument list.

If you already have a checkout, `bash install-usb.sh` is the installer on its
own, and it is the same code as `install.sh` and
`install/install-usb.sh` — three names, one implementation, so there is only one
answer to "is this disk safe to erase". It shows the candidate disks, asks which
one to erase, asks **which desktop** to install, then does everything itself:
board check, tools, developer keys, extraction and repacking of the **running**
ChromeOS kernel, firmware download, root filesystem, the chosen desktop, the
diagnostic tools, and the boot flags. Naming a device skips the question but
never the checks.

The desktop choice is KDE Plasma (default), GNOME, XFCE or Minimal, and the menu
says what each can render on this kernel. This board's ChromeOS kernel exposes
no DRM render node, so Mesa cannot draw for an OpenGL compositor:

- **KDE Plasma** and **GNOME** cannot start. KWin 6 has no CPU compositor left
  (`QPainterCompositing` is an empty branch in `Compositor::createRenderer`),
  and mutter requires `EGL_KHR_platform_gbm`, which llvmpipe does not provide.
  Their packages are installed as asked; their session is not enabled.
- **XFCE** and **Minimal X11** use X11, which draws in software, so they are
  the two that can start. Neither has been seen running on a CM1406 — the
  reference project records XFCE's greeter as untested here.

Your choice is installed as asked, never silently replaced. When it cannot
start, the machine boots to the console with
`/var/lib/tarkin/desktop-cannot-start` explaining why, and
`sudo tarkin-desktop --xfce` switches to a session that can. See
[`docs/PHASE-19-INSTALLATION-GUIDE.md`](docs/PHASE-19-INSTALLATION-GUIDE.md).

A dry run writes nothing:

```sh
sudo bash install.sh --dry-run
```

**5. Boot from the stick.** Reboot, and at the firmware screen press `Ctrl+U`
(Boot from external disk), or use the developer-mode menu.

**6. Diagnose.** On the stick, with sudo:

```sh
sudo tarkin-doctor     # START HERE: one screen, every subsystem, six statuses
tarkin-hwinfo          # what is supported, and how far each thing is proven
sudo tarkin-diag       # one-screen report to paste into a bug report
sudo bash tests/test-hardware.sh   # the on-board test suite
```

`tarkin-doctor` answers "what does this machine actually have" in one command,
and it is careful about the difference between those answers: `IMPLEMENTED`
(code exists here), `BUILT` (it compiled), `DETECTED` (the kernel enumerated
it), `FUNCTIONAL` (something used it just now), `HARDWARE-VERIFIED` (a person
tested it on this model), `BLOCKED` (a named reason prevents it). It never
prints `FUNCTIONAL` without doing the work in that run, and it exits non-zero
on a machine that is not a Tarkin rather than reporting someone else's laptop.
`--section gpu`, `--short` and `--json` are there for logs and bug reports.

Before building a kernel, `tarkin-gpu-preflight --tree <kernel>` checks that the
GPU device-tree compatible, panfrost's table, its power-domain count, the
binding and the config all agree. A mismatch in any of them compiles cleanly and
boots with no render node, which is why it is checked rather than discovered.

**eMMC installation is a separate, deliberate act.** It **erases ChromeOS and
your data**, must be typed explicitly, and is never triggered by anything else.
Read [`docs/EMMC_INSTALLATION.md`](docs/EMMC_INSTALLATION.md) and
[`docs/EMMC_RECOVERY.md`](docs/EMMC_RECOVERY.md) first.

## Safety

- This project is **experimental**. It has not been boot-tested by an
  independent person on a physical CM1406.
- **USB installation erases the selected USB stick.**
- **eMMC installation erases ChromeOS and personal data.** It requires an exact
  typed confirmation, has no default target, and is never invoked
  automatically. Restoring ChromeOS afterwards needs external recovery media.
- The internal eMMC can never be selected as the USB installer's target: it is
  refused by name, by bus, and by being the running disk, independently.
- No firmware, GBB or write-protect state is ever written. The ChromeOS kernel
  recovery path runs from the Chromebook itself and is preserved.
- Signing uses the developer keys **already present in ChromeOS**. No key
  material is stored in this repository. Firmware trust and the GBB are **not**
  verified by this project, and that limitation is stated wherever signing is
  described.
- No image is published as bootable unless its boot has been verified.

## Documentation

**Start here**

| Document | What it is |
|---|---|
| [`docs/INSTALL.md`](docs/INSTALL.md) | The installation guide, in full |
| [`docs/HARDWARE-AUDIT.md`](docs/HARDWARE-AUDIT.md) | Every component: driver, kernel state, firmware, DT nodes, and the proof for each claim |
| [`docs/HARDWARE_TESTING.md`](docs/HARDWARE_TESTING.md) | How to test this board, and how to report results |
| [`docs/TROUBLESHOOTING.md`](docs/TROUBLESHOOTING.md) | When the screen stays black, the firmware refuses the stick, or Wi-Fi will not come up |

**Architecture and internals**

| Document | What it is |
|---|---|
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | How the layers fit together |
| [`docs/BOOT.md`](docs/BOOT.md) | The boot chain, step by step |
| [`docs/PHASE11-VBOOT.md`](docs/PHASE11-VBOOT.md) | What the kernel partition must be, and how that was established |
| [`docs/BOOT-SELECTION.md`](docs/BOOT-SELECTION.md) | Priority, tries and the optional experimental-kernel slot |
| [`docs/HARDWARE.md`](docs/HARDWARE.md) | Board facts with an evidence tag on each line |

**Subsystems**

| Document | What it is |
|---|---|
| [`docs/AUDIO.md`](docs/AUDIO.md) | RT5650 codec, UCM, and the DPCM gap |
| [`docs/GRAPHICS.md`](docs/GRAPHICS.md), [`docs/GRAPHICS-MATRIX.md`](docs/GRAPHICS-MATRIX.md) | What is possible on the display and GPU, and why acceleration is not |
| [`docs/GPU-PANFROST.md`](docs/GPU-PANFROST.md), [`docs/GPU-COMPATIBILITY.md`](docs/GPU-COMPATIBILITY.md) | The Mali-G57 evidence chain and what a mainline kernel would need |
| [`docs/HARDWARE-VIDEO-DECODING.md`](docs/HARDWARE-VIDEO-DECODING.md) | The MT8189 video decoder: what exists, why ChromeOS differs from mainline, and the firmware wall |
| [`docs/GPU-ACCELERATION.md`](docs/GPU-ACCELERATION.md) | The layers behind "GPU acceleration", and which one is the wall |
| [`docs/VENDOR-GPU.md`](docs/VENDOR-GPU.md) | The experimental ChromeOS-Mali path: what it needs, what it cannot do, how to undo it |
| [`docs/REFERENCE-PROJECT-AUDIT.md`](docs/REFERENCE-PROJECT-AUDIT.md) | The two reference projects, read file by file, with what transfers and what does not |
| [`docs/REFERENCE-PROJECT-COMPARISON.md`](docs/REFERENCE-PROJECT-COMPARISON.md) | Component-by-component comparison: kernel, Mali, EGL, Mesa, DRM, DMA-BUF, Wayland, video |
| [`docs/KERNEL-STRATEGY.md`](docs/KERNEL-STRATEGY.md) | Which kernel for which feature, decided by a rule rather than a preference |
| [`docs/PHASE16-REPORT.md`](docs/PHASE16-REPORT.md) | Phase 16 closing report: GPU, video, and what is actually blocked |
| [`docs/PHASE17-REPORT.md`](docs/PHASE17-REPORT.md) | Phase 17 closing report: the reference projects, and the two corrections they force |
| [`docs/SCP-FIRMWARE.md`](docs/SCP-FIRMWARE.md) | The SCP firmware: its licence, why it is a package and not a blob in Git |
| [`docs/NETWORK.md`](docs/NETWORK.md) | Wi-Fi and Bluetooth |
| [`docs/SESSIONS.md`](docs/SESSIONS.md) | The console session |
| [`docs/KERNEL.md`](docs/KERNEL.md), [`docs/KERNEL-MAINLINE.md`](docs/KERNEL-MAINLINE.md) | The kernel we boot, and the mainline experiment |

**Building, testing, recovering**

| Document | What it is |
|---|---|
| [`docs/BUILD.md`](docs/BUILD.md) | Building and testing without a Chromebook |
| [`docs/EMMC_INSTALLATION.md`](docs/EMMC_INSTALLATION.md) | Installing to the internal eMMC (destructive) |
| [`docs/EMMC_RECOVERY.md`](docs/EMMC_RECOVERY.md) | Getting ChromeOS back |
| [`docs/INSTALLATION-SANS-PC.md`](docs/INSTALLATION-SANS-PC.md) | Installing with no other computer |
| [`docs/REPORT-COMPLETE-PORT.md`](docs/REPORT-COMPLETE-PORT.md) | The latest full audit and integration report |
| [`docs/PHASE19-1-REPORT.md`](docs/PHASE19-1-REPORT.md) | Phase 19.1: the bootstrap with no git, and which desktop can actually start |
| [`docs/PHASE20-GAP-ANALYSIS.md`](docs/PHASE20-GAP-ANALYSIS.md) | Phase 20: the audit, feature by feature, against upstream source |
| [`docs/PHASE20-REPORT.md`](docs/PHASE20-REPORT.md) | Phase 20: the GPU patch that did not parse, and what is blocked upstream |
| [`docs/PHASE21-REPORT.md`](docs/PHASE21-REPORT.md) | Phase 21: the Mali-G57 Panfrost integration, and the four defects that kept a render node away |

Documents named `PHASE*` or `REPORT-PHASE*` are **historical**: they record what
was decided and built at the time. They are kept for the reasoning and the
measurements, and are labelled as such at the top. They are not the current
state of the project.

## Repository layout

```
bootstrap.sh    the one command on a bare Chromebook: no git, pinned, verified
install-usb.sh  the one command for the USB install (a thin forwarder)
install/        the installers and their entry points
  install-usb.sh      USB installation (the normal path, with the desktop choice)
  install-emmc.sh     eMMC installation (destructive, explicit)
scripts/        preflight, kernel extraction/repack, verification, recovery
  chromeos/           everything that runs on ChromeOS against the stock kernel
  build/              image assembly, offline and testable
  lib-*.sh            shared logic: target selection, modules, preflight, vboot
rootfs/         the files copied onto the stick (OpenRC services, tools, config)
device/         postmarketOS device information
packages/       package manifest and the packaging of the on-device tools
kernel/         the experimental mainline tree (not what boots by default)
tests/          the offline suite, plus the on-board hardware suite
docs/           documentation
```

The on-device tools are `tarkin-diag`, `tarkin-bootcheck`, `tarkin-hwinfo`,
`tarkin-audio`, `tarkin-touchpad`, `tarkin-wifi` and `tarkin-update`. They live
in `rootfs/usr/local/bin/` and are installed to `/usr/local/bin` on the stick,
so they work without the repository.

## Tests

```sh
bash tests/run-all.sh          # the offline suite: no hardware, no root, no network
```

The offline suite cannot and does not claim anything about the hardware — it
checks that the repository is internally consistent: that the kernel/firmware
paths agree with the installer, that the boot layout is what the firmware
expects, that the hardware inventory matches the code, that no destructive path
is reachable automatically, and that every install workflow refuses the internal
disk.

```sh
sudo bash tests/test-hardware.sh   # only meaningful ON the CM1406; skips elsewhere
```

That suite **refuses to run off the board** (exit 77) and never auto-passes.
CI cannot substitute for it, and nothing here is claimed as boot-tested.

## Contributing and reporting results

Test results are the most valuable contribution right now, because physical
verification is the main gap. If you have a CM1406:

1. Follow [`docs/HARDWARE_TESTING.md`](docs/HARDWARE_TESTING.md).
2. Run `sudo bash tests/test-hardware.sh --report /tmp/hw.json` and
   `sudo tarkin-diag > /tmp/diag.txt`.
3. Open an issue with both files and the `VERSION` of the stick.

When reporting a problem, include the output of `tarkin-diag`; it covers the
kernel, the display, the input devices, the network, the audio card and the
services in one screen. Do not include your Wi-Fi passphrase — it is not in
`tarkin-diag`, and it should not be added.

See [`CONTRIBUTING.md`](CONTRIBUTING.md) for the development workflow and the
rules the tests enforce.

## Credits and licence

The approach — booting a foreign root filesystem under the ChromeOS kernel —
follows the Arch Linux ARM work by
[codebutnotnerd](https://github.com/codebutnotnerd/boot-arch-linux-on-CM1406-asus-without-using-ssh)
on the same machine. This project replaces the Arch rootfs with postmarketOS and
adds the tooling described above.

Licence: see [`LICENSE`](LICENSE).

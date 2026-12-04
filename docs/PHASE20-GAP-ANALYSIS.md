# Phase 20A — gap analysis

> **Historical document.** This records the audit done at the start of phase 20,
> against `0d1f71a` (the GPU patch fix is `f5867d6`). Every claim below was produced by reading a file at the path
> given. Where a fact could not be checked from this sandbox it says so instead
> of guessing. The current state of the project is the README.

What the repository already had, what it was missing, and — for each gap —
whether phase 20 could close it, and what closing it would actually require.

The method was the same for every row: read the source, not the README, and
name the file. Where a claim rests on a document rather than code, it is marked
with the document, because those age differently.

Legend for **Verdict**:

- **closed** — implemented in this phase, with tests.
- **blocked upstream** — the missing piece is in a patch series that is posted
  and not merged, and no local workaround is legitimate.
- **blocked packaging** — the kernel side exists but the distro does not ship
  what userspace needs.
- **not our hardware** — the feature is out of scope for this model.

---

## 1. Kernel patches and their order

| | |
|---|---|
| Before | 11 local patches in `kernel/mainline/patches/quigon/`, 10 upstream series slots in `kernel/mainline/series/`, order and file-level dependencies documented in `patches/ORDER.md` (21 rows). |
| Finding | **`mainline-mt8189-gpu.patch` was corrupt.** `git apply` reported `corrupt patch at line 23`; `patch` reported `malformed patch at line 18` and skipped the file. The Kconfig hunk header claimed `-883,6 +883,12` against a body of 17 added lines; the `dt_match` hunk claimed `-1152,7 +1163,7` against 8 on each side. |
| Why it matters | The GPU compatible is added by that patch. A build that tolerated the failure produces a kernel whose MT8189 GPU node binds to nothing useful — the "compiles, boots, no render node" failure this project has spent three phases learning to refuse. |
| Fix | Two hunk headers corrected, the change itself untouched. `reference/` now holds the verbatim copies whose sha256 `PROVENANCE.txt` lists, and the divergence is recorded in `PROVENANCE.txt` with the reason. |
| New guard | `tests/test-phase20.sh` asserts every patch parses and that every patch is named in `ORDER.md`. |
| Verdict | **closed** |

| | |
|---|---|
| Remaining | The 10 `series/*.series` files still hold no URLs. They are the upstream submissions (mt8189 dtsi, clocks, pinctrl, display, scp clock, scp data, vcodec, pcie, smi, suspend) and phase 20 cannot fabricate them: each is a kernel patch that does not exist in a release tree yet. `kernel/mainline/scripts/mainline-patch.sh --plan` prints them as `NOT FILLED`, which is the honest state. |
| Verdict | **blocked upstream** (by design; filling them is a build-time action for whoever builds) |

## 2. Device tree and overlays

| | |
|---|---|
| Before | `kernel/mainline/dts/mt8189-tarkin.dts` (819 lines), plus the ChromeOS tree and the quigon port kept under `dts/reference/`. |
| Finding — GPU | The node is complete and matches the firmware's own numbers: `reg = <0 0x13000000 0 0x4000>`, interrupts `<GIC_SPI 271/270/269>`, `interrupt-names = "job","mmu","gpu"`, `power-domains = <&spm MT8189_POWER_DOMAIN_MFG2>, <&spm …MFG3>`, `power-domain-names = "core0","core1"`, `mali-supply = <&mt6359_vproc1_buck_reg>`, OPP table 390–1100 MHz. It carries the second compatible `arm,mali-valhall-jm`. |
| Finding — audio | The RT5650 node and the wiring are right; the **machine driver is not in the tree** (§6). |
| Finding — keyboard | The EC node is present but `linux,keymap` is deliberately absent, because quigon's keymap is a different matrix. |
| Verdict | no change needed in the DT for GPU; **blocked upstream** for audio |

## 3. postmarketOS device configuration

| | |
|---|---|
| Before | `device/deviceinfo` documents the board, the boot method and every hardware string. |
| Finding | Accurate, including the honest entries `deviceinfo_touchscreen="none"` and `deviceinfo_gpu="Mali-G57 MC2 (vendor KBase driver, no panfrost)"`. |
| Verdict | no gap |

## 4. Kernel modules and firmware

| | |
|---|---|
| Before | `kernel/mainline/config/tarkin-mainline.fragment` (≈180 lines, every block with its reason); modules for the *running* ChromeOS kernel copied by the installer. |
| Finding | The video block is three dependencies and the fragment says so. The Kconfig chain was verified against upstream and is correct: `VIDEO_MEDIATEK_VCODEC` `depends on V4L_MEM2MEM_DRIVERS`, `MTK_IOMMU`, `MTK_SMI`, and `VIDEO_MEDIATEK_VPU || MTK_SCP`. |
| Finding | `CONFIG_SND_SOC_MT8189_RT5650` was **not** in the fragment — correctly, since that driver does not exist. The comment beside it said the wiring "is still to be written", which is true. |
| Verdict | **closed** for the fragment audit; nothing to add that upstream does not provide |

## 5. GPU and video stacks

| | |
|---|---|
| Before | `docs/GPU-PANFROST.md`, `docs/GRAPHICS.md`, `docs/HARDWARE-VIDEO-DECODING.md`, `tarkin-gpu-report`, `tarkin-video`, `tarkin-gpu-check`, `tarkin-gpu-mali`. |
| Finding — GPU | Verified against `torvalds/master` `drivers/gpu/drm/panfrost/panfrost_drv.c`: panfrost declares `DRIVER_RENDER | DRIVER_GEM | DRIVER_SYNCOBJ`, so **the render node comes from panfrost binding, not from `mediatek-drm`** (which declares `DRIVER_MODESET | DRIVER_GEM | DRIVER_ATOMIC` and no `DRIVER_RENDER`). MT8189 is not in the upstream `dt_match[]`; `mediatek_mt8370_data` exists there with 2 power domains. |
| Finding — GPU, the trap | Falling back to `arm,mali-valhall-jm` would work by accident: it maps to `default_data`, whose `.num_pm_domains = 1` and whose domain names are NULL. It probes, and it sequences the wrong rails. A binding that "works" is not a binding that is right. |
| Finding — video | Verified against `torvalds/master`: `mtk_vcodec_dec_drv.c` stops at mt8188; there is no `mediatek,mt8189-vcodec-dec` entry, and `mtk_scp.c` has no MT8189 platform data. |
| Gap | Nothing in the repository checked any of this **before** a build. |
| Fix | `tarkin-gpu-preflight` reads a prepared source tree and refuses when the DT compatible, the panfrost data, the power-domain count, the binding and the config disagree. |
| Verdict | **closed** (the check), **blocked upstream** (the driver entries) |

## 6. Audio

| | |
|---|---|
| Before | UCM profile `mt8189_rt5650` (DPCM two-back-end), `tarkin-audio`, `docs/AUDIO.md`. |
| Finding | **`realtek,rt5650` is bound by `sound/soc/codecs/rt5645.c`** — verified in upstream source, `rt5645_of_match[]` lists it. So the codec half is real and upstream. |
| Finding | **There is no machine driver.** Upstream `sound/soc/mediatek/mt8189/` contains `mt8189-nau8825.c` and nothing for RT5650; `mt8189-rt5650.c` is a 404 in the tree. The ChromeOS device tree's `compatible = "mediatek,mt8189-rt5650-sound"` therefore binds to nothing on mainline. |
| Gap | Nothing wrong in the repository; the gap is upstream. |
| Fix | Documented precisely; no invented driver. Writing one would be exactly the "invent a patch to bypass missing upstream functionality" the phase forbids. |
| Verdict | **blocked upstream** |

## 7. Wi-Fi and Bluetooth

| | |
|---|---|
| Before | `docs/NETWORK.md`, `tarkin-wifi`, MT7925 firmware handling, `linux-firmware-mediatek` in the opt-in set. |
| Finding | The driver symbol chain in the fragment is right (`MT7925E=m`, `BT_HCIBTUSB_MTK=y`). Bluetooth on this board is a USB function of the same combo chip, which is why it needs `BT_HCIBTUSB` rather than an SDIO path. |
| Verdict | no gap found |

## 8. Suspend, resume and power management

| | |
|---|---|
| Before | `mainline-mt8189-suspend.patch`, `mainline-panfrost-mt8189-suspend.patch`, the watchdog patches, `docs/` entries. |
| Finding | The panfrost patch adds `mediatek_mt8189_data` with `.pm_features = 0` — deliberately **no** clock/regulator switching in system sleep, because the MFG gate sits inside the GPU domains and re-enabling it on resume faulted. That is a measured decision recorded in the patch, not a guess. |
| Verdict | no gap |

## 9. Desktop packages and session startup

| | |
|---|---|
| Before | Phase 19.1's `desktop_session_can_start()`, bounded `respawn_max`, first-boot console fallback, `desktop-cannot-start` explanation. |
| Finding | All intact. The GL-only verdicts still hold and now follow from a named upstream fact (§5). |
| Gap | The tools could say "cannot start" but not *why the kernel cannot give it a renderer*. |
| Fix | `tarkin-doctor` reports the desktop decision and its cause from the same `/etc/tarkin/desktop` the installer wrote. |
| Verdict | **closed**, **blocked upstream** for Plasma/GNOME on the ChromeOS kernel |

## 10. USB installer and eMMC installer

| | |
|---|---|
| Before | `bootstrap.sh` (no git), `install/install-usb.sh`, `install/install-emmc.sh` (independent, explicit confirmation, refuses a bare `Image`). |
| Finding | No change needed. `cp -R "$REPO_ROOT/rootfs/." "$MNT/"` means new tools under `rootfs/` reach the stick without touching the installer. |
| Verdict | no gap; compatibility preserved |

## 11. Hardware diagnostics

| | |
|---|---|
| Before | `tarkin-hwinfo` (reads `hardware.json`, six cumulative states), `tarkin-diag`, `tarkin-gpu-report`, `tarkin-video`, `tarkin-audio`, `tarkin-device-test`, `tarkin-bootcheck`. |
| Gap | Nine tools, no single answer. A person with the laptop had to know which one to run, and a bug report had to attach four logs. |
| Fix | `tarkin-doctor`: one screen, six defined statuses, `--section`/`--json`/`--short`. |
| Finding during implementation | Two defects in the new tool, caught by its own tests: a `case` glob written as `"[Tt]arkin"` (a glob has no character classes, so it matched the literal text) and hand-built JSON that was invalid the moment a device-tree string contained anything but a plain word. Both fixed; the JSON path now goes through python3 and says so if python3 is absent. |
| Verdict | **closed** |

---

## What phase 20 deliberately did not do

- **No new kernel patch.** Every missing driver is missing upstream, and a
  locally invented one would be unverifiable on hardware nobody has here.
- **No firmware redistribution.** `mediatek/mt8189/scp.img` is installed from the
  distribution's `linux-firmware-mediatek`, never re-shipped from this repo.
- **No claimed acceleration.** A render node is necessary and not sufficient;
  `tarkin-doctor` asks the renderer for its name instead of inferring it.
- **No eMMC work.** Unchanged from phase 19.1 and still unclaimed.

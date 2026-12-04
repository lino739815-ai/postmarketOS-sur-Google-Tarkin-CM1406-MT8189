# Report — phase 6: preparing real hardware testing

> **Historical document.** This records what was decided and built during
> phase 6. It is kept because the reasoning and the measurements are still
> worth reading, but it is **not** the current state of the project and its
> instructions may no longer work. For the current documentation start at
> [../README.md](../README.md) and [INSTALL.md](INSTALL.md).


Date: 2026-11-29. Branch: `arena/928e7073-postmarketos-sur-google-tarkin`.
Base: `8ed7cb7` (phase 4). Phase 5 built a kernel but is **not** committed; this
phase commits only what it created.

## A. Static — what exists after this phase

| Path | Role | Lines |
| --- | --- | --- |
| `scripts/hardware/inventory.sh` | read-only board inventory, human + JSON | 300 |
| `scripts/validate/kernel.sh` | arm64 Image / vmlinux / config checks, with `--self-test` | 260 |
| `scripts/validate/dtb.sh` | FDT walker + board identity + phandle integrity, with `--self-test` | 340 |
| `tests/test-phase6.sh` | 14 offline cases, registered in `tests/run-all.sh` | 210 |
| `docs/HARDWARE_TESTING.md` | the procedure, the commands, the interpretation | — |
| `docs/BOOT_COMPATIBILITY.md` | file / kernel / hardware compatibility, separated | — |
| `docs/REPORT-PHASE6.md` | this file | — |

`bash tests/run-all.sh` → **14 suites, 0 failed**.

## B. Build — what was verified against the phase-5 artefacts

The phase-5 `Image` was still present in the sandbox and was used as a real
input, not a synthetic one:

```text
$ bash scripts/validate/kernel.sh /tmp/kb7/arch/arm64/boot/Image \
      --vmlinux /tmp/kb7/vmlinux --config /tmp/kb7/.config
  [ok]   magic ARM\x64 at offset 56
  [ok]   text_offset = 0 (as emitted by arch/arm64/kernel/head.S)
  [ok]   image_size = 34406400 bytes, flags = 0xa
  [ok]   size 34351176 bytes (> 1 MiB)
  [ok]   vmlinux is ELF64, e_machine 183 (AArch64)
  [ok]   kernel config gate: 20/20 required symbols present
  [info] absent from Linux 6.6 (no such driver yet): CONFIG_ARCH_MEDIATEK_MT8189
         CONFIG_PINCTRL_MT8189 CONFIG_COMMON_CLK_MT8189 CONFIG_PHY_MTK_EDP
  [info] CONFIG_DRM_PANFROST is '=m', CONFIG_DRM_MEDIATEK is '=m'
== 4 passed, 0 failed, 0 skipped
```

Two **real defects in the first draft of the checker** were found this way and
are worth recording, because they are the kind of thing that silently turns a
checker into a rubber stamp:

1. it demanded `text_offset == 0x80000`. `arch/arm64/kernel/head.S` writes
   `.quad 0`; the field is deprecated and 0 is correct. The check would have
   failed every real kernel.
2. its config gate listed four symbols that **do not exist** in Linux 6.6
   (`ARCH_MEDIATEK_MT8189`, `PINCTRL_MT8189`, `COMMON_CLK_MT8189`,
   `PHY_MTK_EDP`). They are now reported as `[info] absent from Linux 6.6`,
   which is the actual finding: this kernel has no MT8189 pinctrl, clock or
   eDP-PHY driver.

No DTB was validated against a real board tree: see §D.

## C. Packaging — not in this phase

No postmarketOS package was created or modified in phase 6. The APKBUILDs and
the initramfs question belong to phase 5's `docs/PHASE5-POSTMARKETOS.md`, which
is not committed yet.

## D. Done on the CM1406 — nothing

**Zero commands have been run on a physical Chromebook. Nothing was booted,
mounted, flashed or modified.** No file in this repository contains a hardware
result, and `tests/test-phase6.sh` has a case that fails the suite if a
documentation file starts claiming one.

## E. Not done

| Item | Why | What would unblock it |
| --- | --- | --- |
| Run `inventory.sh` on the board | no physical access from this environment | the user runs it; the JSON comes back |
| Firmware capability (`cbfstool`, `crossystem`) | same | same |
| Boot test | same, plus a signed kernel | the ladder in `BOOT_COMPATIBILITY.md` §4 |
| DTB built from the mainline `.dtsi` | the Genio 520/720 series is not reachable from here (lore, patchwork blocked) | network access to the patch archive |
| Any peripheral validation | needs the board | rungs 3–6 |

## The commands for the user

On the CM1406, in ChromeOS Developer Mode:

```bash
cd /path/to/postmarketOS-sur-Google-Tarkin-CM1406-MT8189
sh scripts/hardware/inventory.sh --out /tmp/tarkin-inventory
crossystem fwid ro_fwid mainfw_type mainfw_act
sudo cat /proc/device-tree/compatible | tr '\0' '\n'
```

On the laptop, against the artefacts built in phase 5:

```bash
bash scripts/validate/kernel.sh Image --vmlinux vmlinux --config .config
bash scripts/validate/dtb.sh mt8189-tarkin.dtb --source kernel/mainline/dts/mt8189-tarkin.dts
bash scripts/validate/kernel.sh --self-test
bash scripts/validate/dtb.sh --self-test
```

Nothing else. Everything past those commands is rung 3 or higher and needs
evidence from rung 2 first.

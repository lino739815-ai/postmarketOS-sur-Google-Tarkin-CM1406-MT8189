# Kernel, modules and firmware — reproducibility

This document answers one question: **how do you update the kernel of a Tarkin
stick reproducibly and verifiably, without ever losing the machine?**

The kernel is not built by this project. It comes from ChromeOS, is signed with
the developer keys, and is started by depthcharge. What this project makes
reproducible is **the set of files that must travel with it** — modules,
firmware, version, checksums — so that a ChromeOS update can be followed by a
deterministic update of the stick instead of a reinstall.

> **No alternative kernel is offered here.** Replacing the ChromeOS kernel with a
> mainline one has not been proven bootable on the CM1406: the condition set in
> phase 1 still stands. See "Mainline direction" at the end — it is a documented
> avenue, not a recipe that has been applied.

## 1. What is checked, and why

| Item | Location on the stick | Why it must match |
|---|---|---|
| Modules | `/lib/modules/<version>/` | A module from another version does not load (`Unknown symbol`, or worse: silent loading of an incompatible module). The version must match `uname -r` **exactly**. |
| Firmware | `/lib/firmware/updates/` | The kernel looks in `updates/` first, then in the `linux-firmware` package directory. Writing to `updates/` guarantees the ChromeOS blobs win over Alpine's. |
| FIT image | partition 1 of the stick | Contains the kernel **and** the board DTB **and** the DTBOs. Changing the kernel without re-signing this image changes nothing about booting. |
| Version | `/etc/tarkin/kernel-release` | Lets a boot be refused when the modules do not match. |
| Manifest | `/etc/tarkin/kernel-manifest` | The `<sha256>  <size>  <path>` list that makes comparison between two machines possible. |

The manifest is sorted with `LC_ALL=C` and its paths are **relative to the root**:
two sticks prepared on two different Chromebooks produce byte-for-byte comparable
files.

## 2. Required modules

The list lives in `scripts/lib-kernel.sh` (`TARKIN_KERNEL_MODULES_REQUIRED`), so it
is shared by the sync script and by the tests:

| Module | Role | Without it |
|---|---|---|
| `mt7925e` | MediaTek MT7925 Wi-Fi (PCIe) | no network |
| `mtk_drm` | MediaTek DRM/KMS | no display after the kernel |
| `mtk_dsi` | DSI output to the panel | black screen |
| `mtk_mutex` | display plane arbitration | artefacts, frozen screen |
| `cros_ec_spi` | ChromeOS EC bus | no keyboard, no sensors |
| `cros_ec_keyb` | keyboard through the EC | no internal keyboard |
| `i2c_hid` | I²C HID devices | no touchpad |
| `hid_multitouch` | Elan touchpad | no gestures |
| `snd_soc_rt5650` | Realtek RT5650 codec | no sound |
| `snd_soc_mt8189` | platform sound card | no ALSA card |

Modules are checked as *present*, not *loaded*: many are compiled in (`=y`) to the
ChromeOS kernel and therefore have no `.ko`. The check accepts all three cases: a
`.ko` present, `builtin` in the kernel's list, or a `/sys/module/<name>` entry on
the board.

## 3. Required firmware

Three MT7925 blobs, without which neither Wi-Fi nor Bluetooth works:

```
mediatek/mt7925/WIFI_MT7925_PATCH_MCU_1_1_hdr.bin
mediatek/mt7925/WIFI_RAM_CODE_MT7925_1_1.bin
mediatek/mt7925/BT_RAM_CODE_MT7925_1_1_hdr.bin
```

They come from ChromeOS (`/lib/firmware/`). A version shipped by `linux-firmware`
may be older; that is precisely why the installer and `kernel-sync.sh` write to
`updates/`, which takes priority.

## 4. The update cycle

### 4.1 After a ChromeOS update

ChromeOS updates its kernel; the stick still holds the old version's modules. The
stick boots (the kernel is the one in partition 1, re-signed when it was
prepared), but it can end up with no network or no display if a module's ABI
changed.

From ChromeOS, on the Chromebook:

```sh
sudo bash scripts/kernel-sync.sh --diff      # what would --update do?
sudo bash scripts/kernel-sync.sh --update    # copy modules + firmware, re-sign
```

`--update`:

1. removes `/lib/modules/*` trees whose version is not the running one — a stale
   tree makes `depmod` believe in modules that no kernel can load;
2. copies `/lib/modules/<version>` **verbatim**;
3. copies `/lib/firmware/` into `/lib/firmware/updates/`;
4. writes `/etc/tarkin/kernel-release` and regenerates the manifest **from the
   stick**, not from the host machine: the manifest therefore describes what
   actually went onto the stick;
5. calls `scripts/repair-boot.sh --kernel-only`, which re-signs the FIT image with
   `--flags 0` and rewrites it, verifying the read-back.

No step formats, repartitions, or writes to the internal disk. Installed packages
and the user's files are preserved.

### 4.2 Verification

On the stick, after rebooting:

```sh
sudo bash scripts/kernel-sync.sh --verify
```

Four checks, in this order:

1. the modules directory for the manifest's version exists;
2. `uname -r` matches the manifest's version;
3. the **required** modules and firmware are present (§2, §3);
4. every file in the manifest is present and its SHA-256 is identical.

Exit code `0` if everything agrees, `1` otherwise, with the list of differences.

From ChromeOS, on a stick that is not mounted:

```sh
sudo bash scripts/kernel-sync.sh --verify --stick /dev/sdX
```

Partition 2 is mounted **read-only** and unmounted automatically.

### 4.3 Recovery when an update breaks the stick

Two cases, two actions:

| Symptom | Cause | Action |
|---|---|---|
| The stick boots, but no Wi-Fi / no display | modules no longer match | `kernel-sync.sh --update` |
| The stick refuses to boot ("missing OS" screen) | FIT image not re-signed, or priority lost | `scripts/repair-boot.sh` |

`repair-boot.sh` redoes the whole chain: it re-signs the running kernel, copies the
modules, runs `cgpt add -i 1 -S 1 -T 1 -P 15`, and re-enables USB boot. It then
verifies the read-back (`cmp` + `vbutil_kernel --verify`): if the stick lies, it
stops rather than leaving an unbootable machine.

## 5. What this mechanism does not prove

It makes the **content** identical and auditable. It does not prove that the kernel
boots on the CM1406: that proof can only come from the board. After every
`--update`, the mandatory sequence is:

1. boot the stick (Ctrl+U) and log in;
2. `sudo bash tests/test-hardware.sh --report /tmp/hw.json`;
3. `sudo bash scripts/kernel-sync.sh --verify`.

A kernel update is **finished** only once those three steps have run on the board.
Results are kept in `/var/log/tarkin/` and the JSON report allows two updates to be
compared.

## 6. Mainline direction (documented, not applied)

Replacing the ChromeOS kernel with a mainline kernel is the only route to GPU
acceleration (see [GRAPHICS.md](GRAPHICS.md)), and it is also the only one that
would remove the current safety net. The factual state:

- the mainline tree does not yet contain an `mt8189.dtsi` or a `mediatek,mt8189`
  compatible; the series is under review;
- the sibling MT8189 board ("quigon", Lenovo IdeaPad Slim 3 Chromebook) runs
  `linux-next` according to the ALSA UCM thread; it is the best existing
  reference;
- on MediaTek, depthcharge cannot boot a UEFI binary: there is no MrChromebox
  path. A mainline kernel must therefore be packaged as a FIT image and signed
  with the developer keys, exactly like the ChromeOS kernel;
- rollback is only possible if the backup USB stick (ChromeOS recovery) is ready
  **before** the attempt.

Practical consequence: a mainline kernel would be tried **on the stick**, never on
the internal disk, and only after verifying the rollback procedure. This document
provides no recipe, because none has been validated on a CM1406.

## 7. Files involved

| File | Role |
|---|---|
| `scripts/lib-modules.sh` | module and firmware layout, identity verification |
| `scripts/lib-kernel.sh` | shared definitions: required modules, firmware, manifest |
| `scripts/kernel-sync.sh` | `--manifest`, `--verify`, `--diff`, `--update` |
| `scripts/repair-boot.sh` | full re-signing; `--kernel-only` for `kernel-sync` |
| `scripts/check-usb.sh` | stick diagnosis (`--full`) |
| `tests/test-kernel.sh` | 10 offline tests: manifest determinism, detection of a modified file, no writes to the internal disk |
| `tests/test-hardware.sh` | the on-board suite, including `modules` and `firmware` |

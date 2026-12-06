# Phase 11 — what the kernel partition actually has to be

> **Historical document.** This records what was decided and built during one
> phase of the project. It is kept because the reasoning and the measurements
> are still worth reading, but it is **not** the current state of the project
> and its instructions may no longer work. For the current documentation start
> at [../README.md](../README.md) and [INSTALL.md](INSTALL.md).

This document exists because phase 9 and 10 were building an image around a
kernel payload that the firmware would never have loaded, and the tests could
not tell. It states the format, cites how it was established, and says plainly
what still cannot be produced here.

---

## 1. What depthcharge loads, and in what order

On a ChromeOS device the firmware does not load "a kernel". It loads a
**ChromeOS kernel partition**, which is two structures one after the other:

```
+---------------------------------------------------------------+
| keyblock      "CHROMEOS", v2.1, signed by the kernel subkey    |  <- vblock
|               carries the data key                             |
+---------------------------------------------------------------+
| preamble      v2.2, signed by the data key                     |  <- vblock
|               carries the body signature, load address, flags  |
+---------------------------------------------------------------+
| kernel blob   kernel | config | params | bootloader            |  <- body,
|               signed by the data key (body signature)          |     what the
+---------------------------------------------------------------+     firmware runs
```

The order of trust, as implemented in `firmware/2lib/`:

1. The firmware verifies the **keyblock** with a key it already has — the root
   key from its GBB, or the kernel subkey under ChromeOS's usual two-level
   scheme. The keyblock's own data key is *not* used for this; it is only
   trusted once the keyblock verifies.
2. The **preamble** is verified with the data key from the keyblock.
3. The **kernel blob** is verified against the body signature in the preamble.
4. Only then does the firmware read the config (the kernel command line), find
   the DTB in the blob, and jump to the kernel.

Two consequences that phase 9 and 10 got wrong:

* **A bare arm64 `Image` is not a kernel partition.** It has no keyblock, so
  step 1 has nothing to verify and the partition is rejected before the magic
  at offset 56 is ever looked at. An image whose p1 holds a bare `Image` cannot
  boot, whatever the GPT says.
* **The blob contains the device tree.** The kernel blob of a real ChromeOS
  kernel partition is a FIT holding `mt8189-skywalker-tarkin.dtb` and the
  Tarkin overlays. Booting our kernel without that blob would produce a kernel
  with no display, no keyboard and no eMMC.

---

## 2. How that was established, rather than assumed

Reading the reference project
(`codebutnotnerd/boot-arch-linux-on-CM1406-asus-without-using-ssh`, v1.60) and
the vboot source, then checking the two against each other:

| Claim | Where it comes from |
| --- | --- |
| the format is keyblock + preamble + blob | `firmware/2lib/include/2struct.h`, `host/lib/host_common.c`, `futility/cmd_vbutil_kernel.c` |
| the key used is `/usr/share/vboot/devkeys/` | the reference project's `scripts/set-cmdline.sh` and `scripts/preflight-tarkin.sh` |
| the blob is a repack, not a construction | same scripts: `vbutil_kernel --repack --oldblob "$T/stock.bin"` — the input is the stock partition read off the device |
| `--flags 0` and never `0x1` | the reference project's `notes/tarkin-findings.md`: with `--flags 0x1` the board froze silently right after *"jumping to kernel"*; with `--flags 0` it booted |
| the stock blob holds the DTB and five overlays | same notes: `mt8189-skywalker-tarkin.dtb`, `tarkin-touchscreen`, `tarkin-kb-cm1406`, `tarkin-kb-cm1406-backlight`, `tarkin-ca-kb-cm1406`, `tarkin-ca-kb-cm1406-backlight` |
| the kernel partition is 32 MB on this board, p1 on a stick is laid out by us | the notes' partition table, and `scripts/lib-tarkin.sh` here |

The interpretation in `scripts/vboot/vboot_blob.py` is checked against
coreboot/vboot's **own test data**, not only against its documentation:
`tests/futility/data/kernel_part.bin` is a real signed ChromeOS kernel
partition, and the verifier parses it, verifies its keyblock against
`kernel_subkey.vbpubk`, verifies its preamble and body, and reads back its
command line (`hi there`). Four of the field offsets in this module were wrong
until that test disagreed with them — see `docs/REPORT-PHASE11.md`.

---

## 3. What this repository can and cannot produce

| Thing | Can CI produce it? | Why |
| --- | --- | --- |
| the FIT description (`.its`) | yes | it is text; `fit-prepare.sh --its` writes it and the validator checks every reference resolves |
| a FIT payload (`.itb`) | not yet | it needs the MT8189 DTB, which is not in this tree (the series was posted 2026-11-28 and tested on a CM1405) |
| the Alpine rootfs | yes | it is ordinary `apk` |
| a **signed kernel partition** | **no** | it must be signed with the board's devkeys. They are on the Chromebook, at `/usr/share/vboot/devkeys/`, and are not in, and must not be in, this repository |

So the pipeline's job is to **carry and check** a kernel partition produced on
the device, not to manufacture one. `scripts/vboot/vboot_kernel.py` is the
check; `assemble-usb-image.sh` and `install-emmc.sh` both refuse to proceed
without it.

### Producing the blob on the Chromebook

The reference project's method, which is the one that is known to boot this
board:

```sh
# on the Chromebook, in Developer Mode, from VT2
sudo dd if=/dev/mmcblk0p2 of=/var/tmp/stock.bin bs=1M        # active KERN slot
sudo bash scripts/set-cmdline.sh /dev/sdX --normal           # repack + re-sign
```

`set-cmdline.sh` runs:

```
futility vbutil_kernel --repack out.bin --oldblob stock.bin \
    --keyblock /usr/share/vboot/devkeys/kernel.keyblock \
    --signprivate /usr/share/vboot/devkeys/kernel_data_key.vbprivk \
    --config cmdline --flags 0
```

and verifies the result before writing it. `--flags 0` is not a detail: it is
the difference between a boot and a freeze.

Then attach that file to the workflow run as `kernel_blob`. CI verifies it and,
if and only if it verifies, builds an image.

---

## 4. What is verified now

| Check | Where | Real? |
| --- | --- | --- |
| keyblock signature against the kernel subkey | `vboot_kernel.py verify --key` | yes, when the subkey is supplied |
| keyblock's own SHA-512 | always | yes |
| preamble signature, body signature | always | yes, RSA PKCS#1 v1.5 |
| the data key is inside the signed region | always | yes |
| `preamble.flags == 0` | always | yes |
| kernel is an arm64 `Image` inside the blob | always | yes |
| the command line names a root and uses `PARTNROFF` only with a `PARTUUID` | always | yes |
| p1 on the finished image holds that format | `assemble-usb-image.sh --verify-only` | yes, reads the image back |
| the same format is what goes to the eMMC | `install-emmc.sh`, before copying | yes |

Each of those has a negative test in `tests/test-phase11-vboot.sh` (20 tests;
18 of them assert a refusal).

---

## 5. What is still not verified

* **Nothing has booted.** This document does not change that sentence and this
  phase did not test it.
* **The GBB root key.** No tool run off the device can check that the
  Chromebook's root key trusts the subkey that signed the blob. That is a
  property of the firmware on the machine. If the blob was signed with a key
  the firmware does not trust, every check here passes and the board still
  refuses to boot it.
* **The real devkeys.** The signatures in this repository's tests are made with
  throwaway keys and with vboot's published test devkeys. Neither proves
  anything about the keys on a particular CM1406.
* **`crossystem`.** The firmware flags (`dev_boot_usb`/`dev_boot_external` = 1,
  `dev_boot_signed_only` = 0) are read and set on the Chromebook. Which Alpine
  package would provide `crossystem` has not been established.
* **The DTB.** Without it the FIT is valid and incomplete; `mkimage` is skipped
  rather than faked.

The physical procedure is `docs/PHASE9-BOOT.md`. The one-line summary of this
phase: **the boot chain is now checked against the format the firmware
actually reads, and the part that cannot be produced here is named instead of
imitated.**

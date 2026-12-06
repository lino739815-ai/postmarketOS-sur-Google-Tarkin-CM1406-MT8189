# Hardware testing the CM1406

This document is the procedure for the **first physical test** of the mainline
kernel on an ASUS Chromebook CM1406 (Google Tarkin, MediaTek MT8189).

Nothing in this repository has ever run on that machine. Every statement below
about the board comes from the ChromeOS device trees, from quigon's notes, or
from MediaTek's published documentation — not from a boot log, because there is
no boot log yet. Where a value is unknown it is marked **unknown**.

What is known, and with what evidence, is in
[`TARKIN-DT-VALIDATION.md`](TARKIN-DT-VALIDATION.md) and
[`QUIGON-ANALYSIS.md`](QUIGON-ANALYSIS.md).

---

## 0. Ground rules

Run in this order. Do not skip a step because the previous one "looked fine".

| Rule | Why |
| --- | --- |
| The inventory steps are **read-only**. | They must be safe to run on the only machine you have. |
| Nothing in this document writes to `mmcblk0` (the internal eMMC). | A wrong write there is a brick, and the firmware is not recoverable without a Suzy-Q cable. |
| Never `flashrom`, `cgpt repair`, `mkfs`, `dd if=… of=/dev/mmcblk0`. | Same reason. |
| Booting a test kernel is done **from USB or from the free kernel partition only**. | See [`BOOT-SELECTION.md`](BOOT-SELECTION.md). |
| Keep the ChromeOS kernel untouched. | It is the only known-good way back. |
| Record the output of every command, verbatim, in a file. | A result you cannot show is a result that did not happen. |

Three states are distinct and must not be conflated:

1. **Read** — a script read a value from `/proc` or `/sys`. Safe.
2. **Built** — an artefact exists on disk and passed the validators. Says nothing about the board.
3. **Booted** — the board ran the code. Only this is a hardware result, and nothing here has reached it.

---

## 1. Collect the inventory (read-only)

Run this **in ChromeOS, with Developer Mode on**, from a shell (`Ctrl+Alt+T`,
then `shell`), with the repository available (a USB stick is fine).

```bash
cd /path/to/postmarketOS-sur-Google-Tarkin-CM1406-MT8189
sh scripts/hardware/inventory.sh
```

That prints a human-readable dump. To keep it, and to get machine-readable
output for the next step:

```bash
cd /path/to/postmarketOS-sur-Google-Tarkin-CM1406-MT8189
sh scripts/hardware/inventory.sh --out /tmp/tarkin-inventory
ls -l /tmp/tarkin-inventory
```

`--out DIR` writes `DIR/inventory.json`. Nothing else is written anywhere.
The exit code is `0` on a `google,tarkin` board and `3` anywhere else; both
are normal, and `3` still prints the full dump.

Copy the JSON somewhere you keep (a USB stick, a pastebin, an e-mail to
yourself). It is the only record of what the machine was before you touched it.

### What to look at

| Field in the dump | Expected on a CM1406 | If it differs |
| --- | --- | --- |
| `compatible` | `google,tarkin` `mediatek,mt8189` | You are not on the board this project targets. Stop and say so. |
| `model` | something like `Google Tarkin board` | Report the exact string; the DT `model` matters for matching. |
| `chromeos-sku` | a number | Record it; SKU differences change the keyboard, panel and touchscreen. |
| `cpu-model`, `cpu-cores` | 2× Cortex-A78 + 6× Cortex-A55, 8 cores | A different core count means a different SoC revision. |
| `cpu-implementer` / `cpu-part` | `0x41` / `0xd42` (A78), `0xd05` (A55) | These identify the cores exactly, unlike the marketing name. |
| `memtotal` | 4 GiB or 8 GiB | The CM1406 ships in two configurations. |
| `mmc-host`, `internal-size-bytes` | one eMMC host, `mmcblk0` | If there is no `mmcblk0`, stop: the storage layout is not what the installer assumes. |
| `dri-nodes` | `card0` and one `renderD*` under ChromeOS | Absence here is a fact about the *ChromeOS* kernel, not about mainline. |
| `input-names` | an `elan`/`goodix` touchscreen, an AT keyboard, a trackpad | Record the exact names: the DT `compatible` strings must match them. |
| `iface`, `rfkill` | one `wlan0`, one Bluetooth HCI | The Wi-Fi chip is **not yet supported** by mainline; see [`GPU-COMPATIBILITY.md`](GPU-COMPATIBILITY.md) for the same reasoning applied to the GPU. |
| `battery.*` | a `Battery` and a `Mains` supply | The charger IC binding is unresolved upstream (**unknown**). |
| `uname-r` | a `6.6.x` ChromeOS kernel | Record it: it is the kernel that *does* work, and your fallback. |
| `fwid`, `mainfw_act` | coreboot version strings | Needed to know if the firmware can be updated back. |

Also collect, from the same shell, the two things the script cannot decide for
you:

```bash
# the exact firmware version, so you can prove what you ran
crossystem fwid ro_fwid mainfw_type mainfw_act

# the device tree the firmware actually hands to the kernel
sudo cat /proc/device-tree/compatible | tr '\0' '\n'
sudo cat /proc/device-tree/model | tr '\0' '\n'
```

### What to interpret

* If `compatible` does **not** contain `google,tarkin`, the rest of the plan does not apply. Note the value and stop.
* If `memtotal` is 8 GiB but every boot log you later see says 4 GiB, the `/memory` node is wrong — a real and common porting bug.
* If `input-names` mentions a part number (e.g. `Elan ...`, `GT...`), write it down. The device tree in this repository names the touchscreen from the ChromeOS reference; a different SKU may have a different panel.

---

## 2. Audit the artefacts you are about to boot (read-only)

Do this on your laptop, before the USB stick ever goes near the Chromebook. It
is a pure file check.

```bash
# the kernel Image
bash scripts/validate/kernel.sh Image --vmlinux vmlinux --config .config

# the device tree
bash scripts/validate/dtb.sh mt8189-tarkin.dtb --source kernel/mainline/dts/mt8189-tarkin.dts
```

Both scripts have a `--self-test` mode that proves they still detect a broken
artefact:

```bash
bash scripts/validate/kernel.sh --self-test
bash scripts/validate/dtb.sh --self-test
```

### What the results mean

| Result | Meaning | What to do |
| --- | --- | --- |
| `magic ARM\x64 at offset 56` | the file is an arm64 `Image`, not a `vmlinux` or a zImage | — |
| `text_offset = 0` | correct for Linux ≥ 5.x; a non-zero value means a hand-edited header | reject the file |
| `e_machine 183 (AArch64)` | the ELF inside `vmlinux` is aarch64 | — |
| `kernel config gate: 20/20` | the drivers this board needs are compiled in | — |
| `absent from Linux 6.6 (no such driver yet)` | a driver the board needs **does not exist** in this tree | expected today; it is why the port is partial |
| `compatible contains google,tarkin` | the DTB says it is for this board | — |
| `phandle integrity` | every phandle reference resolves | a failure means a node was deleted without its users |
| `no /memory node` | the kernel cannot size RAM | the DTB is not bootable |

**A passing DTB check does not mean the firmware will accept the DTB.** See
[`BOOT_COMPATIBILITY.md`](BOOT_COMPATIBILITY.md).

---

## 2b. The six claim levels

These are separate claims, and a test that establishes one says nothing about
the next. Only levels 1–5 have any evidence at all.

| level | what it means | status |
|---|---|---|
| 1. build | the tree is consistent and the suite passes | **verified**, every run |
| 2. extraction | the running ChromeOS kernel partition was found and read | **verified against a mock**, never on hardware |
| 3. signing | a repacked blob was produced with the developer keys | **format verified**; firmware trust **unchecked** |
| 4. FIT validation | a payload without the Tarkin DTB or an overlay is refused | **verified** |
| 5. USB install | a stick was partitioned, written and read back | **verified against fixtures**, never on a real stick |
| 6. physical boot | the stick booted postmarketOS on a CM1406 | **NOT TESTED. NOT CLAIMED.** |

Level 6 is the only one the hardware can settle, and it has not been attempted.
When §4's `verdict:` line says `booted`, this table changes; not before.

---

## 2c. The first five commands of the session

Phase 20 added one tool that replaces the "which one do I run first" question.
On the stick, in this order:

```sh
sudo tarkin-doctor                  # the whole machine, one screen, six statuses
sudo tarkin-doctor --json > doctor.json
sudo tarkin-video                   # decoder node, SCP, and what userspace can drive
sudo tarkin-gpu-report              # renderer string and whether a render node exists
sudo tarkin-audio                   # card, PCMs, mixer controls, UCM verbs
```

`tarkin-doctor` is careful about words on purpose. `DETECTED` means the kernel
enumerated the device. `FUNCTIONAL` means something used it **in that run**.
`HARDWARE-VERIFIED` is never printed by the tool — it is a claim only a person
who ran a test on this model may make, and it goes in this document's §4 record,
not in a script's output.

Two results are worth checking specifically, because past phases got them wrong:

- **`/dev/mali0` is not a render node.** It is the vendor kbase device the
  ChromeOS kernel provides. `tarkin-doctor` says so in those words. A render
  node is `/dev/dri/renderD*` and nothing else.
- **A render node is not acceleration.** If one exists, run `tarkin-gpu-report`
  and read the renderer string: `llvmpipe` is software, `Mali`/`Panfrost` is
  hardware, and "no tool to ask" is neither.

---

## 3. What may be tested now, and what may not

### Safe now (read-only, on the running ChromeOS)

* `scripts/hardware/inventory.sh` — the whole of §1.
* `crossystem`, `lsblk`, `mmc extcsd read /dev/mmcblk0` (read-only variant only).
* `dmesg` after a normal ChromeOS boot.
* Copying files **to** a USB stick.
* `sudo bash install/install-usb.sh --select-only` — lists every disk, marks each
  unusable one with the reason, and stops. Writes nothing, so it is the safe way
  to see what the installer would make of your machine before trusting it.
* `sudo bash install/install-usb.sh --dry-run` — the whole plan including the
  kernel extraction, repack and FIT validation, with no disk write.

### Safe once a kernel and DTB are signed and installed in the free kernel slot

* Booting the test kernel with the serial console attached.
* Reading `dmesg` from that boot.
* Rebooting back into ChromeOS.

These are not done by any script here yet, and the checklist for them is in
[`BOOT_COMPATIBILITY.md`](BOOT_COMPATIBILITY.md) §4.

### NOT to be done yet

* Writing anything to `/dev/mmcblk0`.
* `flashrom` in any form — it touches the firmware that holds your recovery.
* Changing the GPT (`cgpt add`, `cgpt repair`, `sgdisk`).
* Erasing the ChromeOS kernel partition. It is your only known-good boot.
* Enabling `dev_boot_signed_only=0` **and** wiping the TPM in the same session; you lose the ability to return to a verified boot state.
* `flashrom`, `gbb_set`, `wp_screen` — the installer refuses to use any of them,
  and so should you. `dev_boot_usb=1` and `dev_boot_signed_only=0` are ChromeOS
  **NVRAM developer-mode switches**, not firmware: they are the only thing
  outside the stick that the installer writes.
* Running the GPU render tests expecting a result: the Panfrost verdict is **B** (bound, not proven functional) and no render test has ever been run on this SoC.

---

## 4. Recording the results

Use one file per session, named `tarkin-<YYYYMMDD>-<what>.txt`, and paste the
raw output — not a summary. The repository's own reports only ever quote raw
output, so a result without its log cannot be merged into them.

Minimum to record per session:

```text
board:            <compatible>
firmware:         <fwid> / <ro_fwid>
kernel:           <uname -r>
artefact:         <sha256 of Image> <sha256 of dtb>
commands run:     <copy of the command line>
raw output:       <verbatim>
verdict:          read | built | booted
```

The last line is the one that matters. Until something says `booted`, this
project has not tested any hardware.

---

## 5. If something goes wrong

1. Power off by holding the power button.
2. Reboot into ChromeOS (it will, unless you erased its kernel).
3. If the machine does not reach ChromeOS, the recovery path is a USB recovery
   image made with the ChromeOS Recovery Utility, and — for a bricked firmware
   — a Suzy-Q cable. **Have the recovery USB made before the first test.**
4. Do not run any repair script from this repository until the machine boots
   again on its own.

The scripts in `scripts/repair-boot.sh` are for a machine that already boots
something. They are not a recovery for a machine that does not boot at all.

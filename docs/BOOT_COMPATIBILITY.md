# Boot compatibility of a mainline kernel on the CM1406

This document answers one question: **what has to be true for a mainline
`Image` + `mt8189-tarkin.dtb` to actually boot on an ASUS Chromebook CM1406?**

It separates three compatibilities that are routinely confused:

| Compatibility | Between | Known? |
| --- | --- | --- |
| **A. File** | the DTB and the board identity | yes, checkable offline |
| **B. Kernel** | the kernel and the firmware's boot protocol | partly, from documentation |
| **C. Hardware** | the kernel's drivers and the silicon | no, and today mostly *not available* |

A green result in A says nothing about B. A green result in B says nothing
about C.

---

## 1. A — file-level compatibility

`scripts/validate/dtb.sh` checks exactly this and nothing more:

* the blob is a well-formed FDT (magic, `totalsize`, structure block, strings),
* `/memory`, `/cpus`, the GIC and `/soc` exist,
* `compatible` contains `google,tarkin` and `mediatek,mt8189`,
* every phandle-like reference resolves to a defined phandle.

Those are necessary conditions. They are not sufficient, and the script says so
in its own output.

### The DT source problem (unresolved, and honestly so)

The board DTS in this repository, `kernel/mainline/dts/mt8189-tarkin.dts`,
inherits from **two different trees** that do not agree:

| Source | Provides | Status |
| --- | --- | --- |
| ChromeOS `chromeos-6.6` (`mt8189.dtsi`, `mt8189-skywalker.dtsi`) | the SoC description as the firmware knows it, with `mt8189-clk.h`, `mt8189-power.h` | **retrievable** — a mirror exists, verified byte-identical on `mt8189-pinfunc.h` |
| mainline Genio 520/720 series (`mediatek,mt8189-clk.h`, …) | the bindings the mainline drivers expect | **not retrievable from this sandbox**; lore.kernel.org and patchwork are unreachable here |

Concretely:

* the mainline tree at 6.6 has **no MT8189 driver at all** — no pinctrl, no
  clock, no eDP PHY (`drivers/clk/mediatek/` stops at mt8188/mt8195,
  `drivers/pinctrl/mediatek/` likewise). `scripts/validate/kernel.sh` reports
  those four symbols as *absent from Linux 6.6*, not as a build failure.
* so a DTB built against the mainline bindings can pass every file check and
  still describe blocks the kernel has no driver for. That is the current state,
  and it is why this port is documented as **partial**.

What would resolve it: applying the Genio series to the base and rebuilding the
DTS against *its* `.dtsi`. That is a phase-5 build question, not a phase-6
hardware question, and it cannot be done from here without network access to
the patch archive.

**No binding in this repository was invented, and none will be.** Where a value
is unknown it is marked unknown in the DT and in the validation table.

---

## 2. B — kernel / firmware compatibility

### 2.1 What the CM1406 firmware expects

ChromeOS devices of this generation boot through **coreboot + depthcharge**
(or the newer `vboot2` payload), not through UEFI. The firmware:

1. reads the kernel partition whose type GUID is `fe3a2a5d-4f32-41a7-b725-accc3285a309`,
2. verifies the vboot2 keyblock + preamble that wraps the kernel payload,
3. looks at the payload's own header to decide *how* to jump into it.

That third step is where an arm64 `Image` differs from ChromeOS' usual kernel.
Depthcharge supports a **`16` (kern)`/`50` arm64 Linux Image** payload — the same
path used by other arm64 Chromebooks — but whether *this* firmware build has it
enabled is **not something this repository can determine offline**. It has to be
read from the board.

The command that answers it, on the CM1406, is read-only:

```bash
# the firmware's own strings, no write, no flash access
sudo cbfstool /dev/mmcblk0 read 2>/dev/null | head
sudo crossystem fwid ro_fwid mainfw_type
```

and, more directly, the presence of the arm64 payload support in the payload
itself:

```bash
sudo cbfstool /dev/mmcblk0 layout 2>/dev/null
```

If `cbfstool` is unavailable, record that fact — it is a data point, not a
failure. `docs/HARDWARE.md` records the firmware strings already known.

### 2.2 What is already known

* The `TARKIN_CMDLINE` in `scripts/lib-tarkin.sh` uses `root=PARTUUID=%U/PARTNROFF=1`,
  which is the form vboot rewrites; a plain `root=/dev/mmcblk0pX` would not
  survive verification.
* The repo already installs into a **free** kernel partition (`TARKIN_KPART_START`),
  never over the ChromeOS kernel.
* `dev_boot_signed_only=0` is required for a developer-signed kernel; that is a
  `crossystem` write, and it is out of scope for this phase.

### 2.3 What is unknown

| Question | Why it matters | How to answer it (read-only) |
| --- | --- | --- |
| Does the payload accept an arm64 `Image`? | if not, the kernel can never be booted, whatever its quality | `cbfstool` on the firmware, or the depthcharge version in `fwid` |
| Does it accept a DTB from the kernel partition? | otherwise the DTB must come from the firmware | same |
| What is the maximum kernel partition size this firmware accepts? | a 34 MB `Image` plus a DTB must fit in 64 MiB | `cgpt show /dev/mmcblk0` |
| Is the boot path `vboot2` or `vboot1`? | changes the signing step | `crossystem` output |

None of these are answered by anything in this repository. They are answered on
the board, by the commands above, and the answers belong in a new
`docs/REPORT-PHASE6.md` once you have them.

---

## 3. C — hardware compatibility (the honest table)

| Block | Driver in Linux 6.6? | Can it work today? | Evidence |
| --- | --- | --- | --- |
| CPU, GIC, timer | yes, generic arm64 | expected yes | kernel builds, DT has the nodes |
| UART (console) | `8250_mtk` | expected yes | DT node from ChromeOS reference |
| eMMC | `mmc-mtk` | probably | DT node exists in the reference; **no eMMC node by design** in the port, see `lib-dtcompare.py` FORBIDDEN list |
| PMIC / regulators | `mt6359` regulator + pwrap | probably | DT nodes present, driver present |
| pinctrl / clocks | **no MT8189 driver** | **no** | `drivers/pinctrl/mediatek`, `drivers/clk/mediatek` have no 8189 |
| Display (eDP) | `mediatek-drm` needs MT8189 mmsys | **no** | mmsys driver has no MT8189 data |
| GPU (Mali-G57) | Panfrost, with quigon's `dt_match` patch | **unproven** | verdict **B**, no render test ever run |
| Touchscreen | generic I²C HID / elan | unknown | binding name not confirmed for this SKU |
| Trackpad | generic I²C HID | unknown | same |
| Keyboard | EC-based; needs `cros_ec` | unknown | EC binding not confirmed |
| Wi-Fi / Bluetooth | **no** MT8189/MT79xx driver in 6.6 | **no** | — |
| Audio | `mt8189` ASoC machine driver absent | **no** | — |
| Battery / charger | `mt6359` fuel gauge may bind | unknown | charger IC unknown |
| Suspend | needs SPM + PM domains for MT8189 | **no** | SPM driver has no MT8189 data |

"Expected yes" means the driver is generic and the DT node is plausible. It is
still not a hardware result.

---

## 4. The test ladder, in order

Each rung is only attempted if the previous one produced evidence.

**Rung 0 — inventory.** `scripts/hardware/inventory.sh`. Produces the JSON.
No risk.

**Rung 1 — artefact audit.** `scripts/validate/kernel.sh`,
`scripts/validate/dtb.sh` on your laptop. No board involved.

**Rung 2 — firmware capability.** The `cbfstool`/`crossystem` reads of §2.1.
Read-only. This is the rung that decides whether rung 3 is even possible.

**Rung 3 — boot to console.** Signed kernel + DTB installed in the free kernel
partition, serial console attached, `earlycon` on the command line. Success
criterion: **one line of kernel output on the console**. Not a desktop, not a
login prompt. One line.

**Rung 4 — storage and regulators.** Kernel reaches `mmc0` and the PMIC probes.

**Rung 5 — display.** Only after `mmsys` for MT8189 exists.

**Rung 6 — GPU.** Only after rung 5, and only with a real render test. Until
then the verdict stays **B** and no document may upgrade it.

Rungs 3–6 require hardware that this project has never had. They are written
down so that the first person who does have it runs the same ladder and reports
against the same criteria.

---

## 4b. The six claim levels

| level | what it means | status |
|---|---|---|
| 1. build | the tree is consistent and the suite passes | **verified**, every run |
| 2. extraction | the running ChromeOS kernel partition was found and read | **verified against a mock**, never on hardware |
| 3. signing | a repacked blob was produced with the developer keys | **format verified**; firmware trust **unchecked** |
| 4. FIT validation | a payload without the Tarkin DTB or an overlay is refused | **verified** |
| 5. USB install | a stick was partitioned, written and read back | **verified against fixtures**, never on a real stick |
| 6. physical boot | the stick booted postmarketOS on a CM1406 | **NOT TESTED. NOT CLAIMED.** |

Rungs 3–6 above are all attempts at level 6. Levels 1–5 were established by
tests, against fixtures, offline; see [`REPORT-PHASE13.md`](REPORT-PHASE13.md).

The USB installer occupies levels 2–5. It reads the running kernel (2), repacks
it with the developer subkey (3), validates the FIT's board DTB and five
overlays (4), and partitions, writes and reads back a stick (5). It does not
boot anything.

---

## 5. Summary of what is and is not claimed

* **Claimed:** the `Image` is a valid arm64 kernel image; the DTB passes
  structural validation and names this board; the kernel configuration contains
  the drivers that exist.
* **Not claimed:** that the firmware accepts the image; that the kernel boots
  the board; that any peripheral works; that the GPU renders.
* **Not claimed:** that the developer subkey is trusted by the GBB root key on
  any particular machine. That is a property of the machine, set at the factory
  and in firmware, and it cannot be read or verified off the machine. A stick
  this project builds correctly may still be rejected by the firmware.
* **Not done:** anything on a physical CM1406. Not one byte has been written to
  a Chromebook by this repository, and no stick built here has been booted.

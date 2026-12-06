# Installing onto the internal eMMC

Two installation modes exist, and the difference between them is what happens to
ChromeOS.

| Mode | What is written | ChromeOS | Boot selection |
| --- | --- | --- | --- |
| **USB only** (`install/install-usb.sh`) | a USB stick, and nothing else | untouched, boots first | Ctrl+U → stick, otherwise ChromeOS |
| **eMMC** (`install/install-emmc.sh`) | the internal eMMC, replacing the ChromeOS partition table | **destroyed** | Ctrl+D → internal in developer mode; Ctrl+U still reaches a stick |

The USB mode is the default and the safe one: it can be undone by unplugging a
stick. The eMMC mode cannot be undone without external media, because it erases
the recovery partition it would need. Read
[EMMC_RECOVERY.md](EMMC_RECOVERY.md) *before* running it, not after.

The eMMC installer is **manual by construction**. It is not reachable from
`install.sh`, from `install-usb.sh`, from any other script, or from CI; a test
asserts this (`tests/test-phase9-emmc.sh`, "nothing invokes the eMMC installer"
and "no CI workflow runs the eMMC installer"). It only runs when a person types
its name.

---

## When to use it

Use it when:

- the USB system already boots and works well enough that you want it permanent;
- you have a ChromeOS recovery image on a second stick, made for **this** model;
- you accept losing ChromeOS on this machine, including the Play Store, Android
  apps and automatic updates;
- you have read `docs/EMMC_RECOVERY.md` and know exactly how you would get back.

Do **not** use it when:

- the USB system has not booted yet — install it first, prove it works, then
  consider making it permanent. Installing an unproven system onto internal
  storage destroys the only thing that was working;
- you are unsure which device is which. The installer refuses to guess, and so
  should you;
- you have not made the recovery stick.

---

## The steps

The installer prints each one as it reaches it. The blocking checks all happen
before the first write; the last section of the script is marked

```sh
# Write. Everything below is irreversible.
```

and only the confirmation gate stands between the two.

| # | Step (as printed) | What it does |
| --- | --- | --- |
| 1 | `Checking the running system` | root, Tarkin board, and which disk the running system lives on — the target may not be that disk |
| 2 | `Looking for the internal eMMC` | resolve the internal disk: exactly one, or `--target` names it. Two internal disks is an error, not a choice. No device is an error |
| 3 | `Checking the installation artefacts` | the kernel set, the FIT/command line and the rootfs payload must be present; the kernel blob must verify |
| 4 | `Checking space` | the payload must fit the space the target will have |
| 5 | `Plan for <disk>` | prints the disk, its size, its model, its transport and the intended layout, so the plan can be read before anything is done |
| — | `DRY RUN: stopping here` | with `--dry-run`, this is where it ends |
| 6 | `Confirmation required` | a warning naming the disk and its size, then the typed phrase `ERASE mmcblk0` (the exact name of the target). `--yes` must match exactly; interactively the phrase must be typed and input must be a terminal |
| 7 | `Writing the partition table` | recreates the GPT with `cgpt`, then refreshes the partition nodes and shows the result. **ChromeOS is gone at this point** |
| 8 | `Installing the boot components` | copies the kernel blob into p1 from the running system's own p1, verifies it with `futility`, then marks p1 bootable (`-S 1 -T 1 -P 15`) |
| 9 | `Installing the root filesystem` | `mkfs.ext4` on p2, then unpacks the payload |
| 10 | `Configuring boot parameters` | writes `/etc/fstab` with the **PARTUUID** of the new p2 (never `/dev/mmcblk0p2`, which is not stable), records `/etc/tarkin/install-target`, enables the account and the services |
| 11 | `Verifying the installation` | init exists; the module tree matches the kernel release; firmware directories exist; fstab uses a PARTUUID; the layout is the intended one; the disk identity matches what was confirmed; `e2fsck` passes. A failure here exits non-zero and says which check failed |
| 12 | `Done` | prints the `crossystem` commands for you to run. It does not run them — that is the boundary between installing a system and changing firmware behaviour |

Steps 1–6 write nothing at all. Everything before step 7 can be re-run freely;
the installer says so itself (`Nothing was written`, in the message for the
confirmation re-check).

### What is saved before the erase

Before the GPT is recreated, the existing one is written to
`chromeos-gpt-before.txt` and `chromeos-gpt-before.bin` beside the payload. They
are a record, not a backup: they record where the ChromeOS partitions were and
cannot bring them back. See [EMMC_RECOVERY.md](EMMC_RECOVERY.md), "Does the saved
GPT help?".

## Commands

Check first, write nothing:

```sh
sudo bash install/install-emmc.sh --dry-run
```

This runs steps 1–5 and stops before the copy. It prints the target it resolved,
its size, what is currently mounted from it, and the phrase that would be needed.
If the target is not what you think it is, stop here — nothing has been written.

Then the real thing:

```sh
sudo bash install/install-emmc.sh --target /dev/mmcblk0
# ...prints the warning, asks for: ERASE mmcblk0
```

Options:

| Option | Meaning |
| --- | --- |
| `--dry-run` | checks only, no writes |
| `--target <dev>` | the disk to write; without it the installer requires exactly one internal disk |
| `--yes '<ERASE ...>'` | the typed confirmation, for scripted use by you; must match exactly |
| `--source <dev>` | where to take the payload from, if not the running stick |
| `--keep-stock-kernel` | proceed even when the copied kernel blob's command line does not use `PARTNROFF=1`, i.e. when you know the line already finds the eMMC root |

---

## Why an eMMC install changes what the firmware does

ChromeOS boots whichever kernel its firmware verification accepts. With
`dev_boot_signed_only=1` (the default in developer mode), only Google-signed
kernels are accepted, and only on the internal disk in verified mode. To boot a
postmarketOS kernel from the internal disk, `dev_boot_signed_only=0` is needed —
that is what accepts the developer-signed kernel. `dev_boot_internal=1` makes
the internal disk a valid developer-mode boot target.

Step 9 checks the copied kernel blob's command line for `PARTNROFF=1` before it
claims success. The blob comes from the USB stick, so it carries the stick's
command line; on the eMMC the root is "the partition after me", which nothing
but `PARTNROFF=1` expresses. A blob built for a different root installs cleanly
and then hangs at boot, which is the failure mode this project exists to avoid,
so the installer refuses and tells you to run `scripts/set-cmdline.sh --reset` on
the stick. `--keep-stock-kernel` overrides it, for a line you have checked
yourself.

Both are `crossystem` flags. They are visible, reversible, and the only firmware
state this project ever suggests changing.

`crossystem` is the ChromeOS tool (`vboot-utils` on a ChromeOS/Debian host). It
is **not** part of the postmarketOS image this project builds, and no Alpine
package for it has been verified here — the installer prints the commands and
says so rather than assuming the tool is present. Run them from the ChromeOS
developer shell (Ctrl+Alt+T, then `shell`) or from any Linux that has
`vboot-utils`; the flags are stored in firmware NVRAM, so they are set once and
survive reboots, and they do not have to be set from the machine's own disk. See
[BOOT-SELECTION.md](BOOT-SELECTION.md) for the flag-by-flag reasoning.

---

## What this does not do

- It does not flash firmware, modify the bootloader, or touch the ChromeOS
  firmware image in SPI. There is no `flashrom`, no `cbfstool`, no
  `futility write`. A test asserts that no such command appears in executable
  code, only in printed instructions.
- It does not install onto a USB disk. `--target /dev/sda` is refused by name.
- It does not run on a machine that is not a Tarkin board.
- It does not proceed when the target hosts `/` or `/usr`, has mounted
  partitions, has holders, or carries swap.
- It does not guess. No target means no install; two internal disks means no
  install.
- It does not promise that the result boots. Step 13 verifies the *installation*,
  not the boot. That test has not been run on hardware.

---

## Testing the installer without a Chromebook

`tests/test-phase10-emmc-runtime.sh` runs the real `install/install-emmc.sh`
against disposable disks. It creates its own loop devices, gives the installer a
fake sysfs that describes the disks it just made, and checks four things:

1. a target that is not the internal eMMC is refused, and the refusal is
   explained;
2. a wrong confirmation phrase stops the install, and the disk is byte-identical
   afterwards;
3. a missing partition table tool stops the install **before** the disk is
   touched (the table is built after the start of the disk is zeroed, so a
   missing `cgpt`/`sgdisk` found later would leave a machine with no table);
4. with `sgdisk` present, a full install completes, and the table it produced is
   read back independently and compared with the layout in `scripts/lib-tarkin.sh`.

It is **not** part of `tests/run-all.sh` and it is not run by any workflow. The
installer must stay unreachable from automation, and this suite executes it; a
test asserting exactly that ("the runtime installer suite is manual by design")
would fail if either changed.

Run it by hand, as root, ideally in a virtual machine with no real internal disk:

```sh
sudo bash tests/test-phase10-emmc-runtime.sh
```

It skips, with a reason, rather than pretending:

| Condition | Result |
|---|---|
| not root, or no loop device, or no `mkfs.ext4` | skipped (`exit 77`) |
| no `cgpt` and no `sgdisk` | the install cases skip; the refusal cases still run |
| no `/sys` writable fake tree possible | skipped |

The suite stages a module layout under `/lib/modules`, `/lib/firmware/updates`
and `/etc/tarkin` so the installer's artefact checks can pass. It refuses to
start if those paths already hold content that is not its own, and it removes
only what it put there.

### What this still does not prove

The loop devices are not an eMMC and the fake sysfs is not an `mtk-sd` driver.
What is proven is that the script's logic, its refusals and its on-disk result on
a block device are correct. Whether the *board*'s kernel exposes `mmcblk0`,
whether the firmware accepts the resulting kernel partition, and whether the
installed system boots are all unverified.

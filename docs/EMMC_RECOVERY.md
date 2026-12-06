# Recovering a machine after an eMMC install

Read this before running `install/install-emmc.sh`. It describes what is and is
not recoverable, and what has to exist **before** the install for recovery to be
possible at all.

The honest summary: **an eMMC install is reversible, but only with external
media, and nothing in this repository has been through that procedure on real
hardware.** Everything below marked *standard ChromeOS behaviour* is documented
by Google and is not something this project has verified on a CM1406.

---

## What an eMMC install destroys, and what it leaves alone

| Thing | After an eMMC install |
| --- | --- |
| The ChromeOS partition table on the internal eMMC | **destroyed** by step 8 |
| Every ChromeOS partition: kernel slots, rootfs slots, and the stateful partition (your files in ChromeOS) | **destroyed** |
| The ChromeOS firmware in SPI | **untouched** |
| The developer-mode flag and the boot flags | **untouched** |
| Your USB stick with postmarketOS | **untouched**, and still bootable |
| A ChromeOS recovery stick made earlier | **untouched**, and it is the way back |

The firmware is not part of the disk. That is why the machine can still run its
boot screens, still enter recovery mode, and still be restored: it is the same
situation as a Chromebook whose disk failed, which is a case ChromeOS is
designed to handle.

---

## What you must have before starting

1. **A ChromeOS recovery image for the exact model**, on a separate USB stick.
   Made with the [Chromebook Recovery Utility](https://support.google.com/chromebook/answer/1080595)
   (a Chrome app, runs on any computer — it does not need this Chromebook).
   Choose the model **ASUS Chromebook Detachable CM14 (CM1406)** from the list,
   or let the utility identify it while the Chromebook still works.
2. **A second USB stick** with the postmarketOS image, so that a machine whose
   internal disk now holds a broken install can still boot something.
3. **The two reference files**, taken before any change:

   ```sh
   crossystem | sort > crossystem.before
   sudo cgpt show /dev/mmcblk0 > cgpt.before
   sudo dd if=/dev/mmcblk0 bs=1M count=64 of=mbr-and-gpt.bin   # small, optional
   ```

   Copy them somewhere that is not the machine — email, another stick, another
   computer. `cgpt.before` describes the layout your machine had; it is a
   record, not a backup of the data.
4. **Your ChromeOS files, copied off.** Nothing recovers the stateful partition.

If item 1 does not exist, do not run the installer. After the eMMC is erased,
the recovery stick can still be made on another computer, but the model has to
be chosen by hand, and getting it wrong produces a stick that will not restore
this machine.

---

## Failure behaviour: what the installer does when something goes wrong

The installer is written so that the destructive steps come after every check
that can be made without writing, and so that a failure after them is reported
rather than hidden.

| When it fails | State of the machine | What to do |
| --- | --- | --- |
| Any check before `Confirmation required` | **nothing written**. The eMMC still holds ChromeOS, intact | read the message, fix the cause, retry. ChromeOS still boots |
| `Writing the partition table` fails while saving the old table | nothing written to the eMMC | retry; the save is best-effort and does not stop the install |
| `Writing the partition table` fails during `cgpt create` / `cgpt add` | the old table is gone; the disk may have no usable layout | restore from the recovery stick. Nothing else on the disk is intact either way |
| `Installing the boot components` fails | a postmarketOS layout with an unverified or absent kernel: it will not boot | re-run the installer, or restore |
| `Installing the root filesystem` fails | a formatted p2 with a partial tree: it will not boot | re-run the installer (each step from the partition table onward is idempotent), or restore |
| `Verifying the installation` fails | the install is present but failed its own checks | the exit code is non-zero and the failing check is printed. **Do not reboot expecting it to work**; re-run and read the report |

There is no state in which the firmware is modified, so there is no state in
which the machine cannot reach its boot screens or recovery mode.

---

## Returning to ChromeOS

*Standard ChromeOS behaviour; not verified on this machine by this project.*

1. Make sure the recovery stick is inserted.
2. Hold **Esc + Refresh (⟳)** and tap **Power**. The machine boots to the
   recovery screen with "ChromeOS is missing or damaged".
3. The recovery tool restores the original firmware, the original disk layout,
   and a fresh ChromeOS. Your files are gone — they were in the partition that
   was erased.

This works because the recovery image contains the same signed ChromeOS the
machine shipped with, and because the firmware in SPI was never touched.

If the machine does not offer the recovery screen, it is still not the disk:
power it off completely (hold Power for 10 s), then repeat the key combination
from a cold start.

---

## Restoring the original boot configuration

Whatever the outcome, the boot flags can be returned to their defaults from the
ChromeOS developer shell — but note that on a freshly recovered ChromeOS, the
developer mode may itself need re-enabling, which wipes the disk again:

```sh
sudo crossystem dev_boot_signed_only=1
sudo crossystem dev_boot_internal=0
sudo crossystem dev_boot_usb=0
crossystem dev_boot_signed_only dev_boot_internal dev_boot_usb
```

All three are flags, not firmware writes. Setting them back does not restore the
disk — nothing does except the recovery image.

### Does the saved GPT help?

The installer saves two files next to the payload, immediately before it
recreates the partition table:

```
chromeos-gpt-before.txt   cgpt show output: where the ChromeOS partitions were
chromeos-gpt-before.bin   the protective MBR and the primary GPT (34 sectors)
README-before-install.txt what the two files are, and are not
```

They are useful for answering "what did this machine look like" afterwards, and
the `.txt` can be read with `cgpt show -i 2 chromeos-gpt-before.bin`. They are
**not** a way to restore ChromeOS: they describe where partitions *were*, not
what they contained, and ChromeOS will refuse to boot from a partition table it
did not create. Do not present them as a backup, and the installer's own README
file says the same thing at the moment they are written.

---

## Returning to the postmarketOS stick instead

If the eMMC install went wrong but the USB system works, the machine is not
lost: Ctrl+U boots the stick. From there:

```sh
sudo bash install/install-emmc.sh --dry-run     # see the current state
```

Re-running the installer is the normal repair path, because every step is
idempotent from step 8 onward.

---

## What cannot be recovered

- **ChromeOS data** in the erased partitions. There is no partial recovery; the
  encryption keys in the stateful partition went with it.
- **The Android/Play Store state**, for the same reason.
- **Anything that depended on the original partition UUIDs.** A Linux install on
  another partition referring to them by PARTUUID will no longer find them. The
  postmarketOS image uses its own PARTUUIDs, written at install time, so this
  does not affect it.

---

## If the machine does not come back

Then the situation has gone beyond what this project has documented, and it
should not be described as "probably fine". The remaining options are Google's
own recovery support and, at the hardware level, a USB-C debug interface that is
outside the scope of this document and has not been attempted here.

Record what happened — the exact messages, the point of failure, the recovery
stick's behaviour — before trying anything else. That record is the only way the
next person learns something.

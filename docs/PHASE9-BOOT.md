# Physical boot test procedure (phase 9)

> **Historical document.** This records what was decided and built during
> phase 9 (the first boot procedure). It is kept because the reasoning and the measurements are still
> worth reading, but it is **not** the current state of the project and its
> instructions may no longer work. For the current documentation start at
> [../README.md](../README.md) and [INSTALL.md](INSTALL.md).


This is the procedure for taking the artefacts a green CI run produced and
finding out the only thing nobody has found out yet: **whether it boots.**

Nothing in this repository has been booted on a CM1406 running postmarketOS.
Every claim below is either sourced or marked *unverified*. Do not skip the
"Before you start" section: the first steps are what make a failure recoverable.

---

## Before you start

You need:

1. The **CM1406 in Developer Mode**, booting ChromeOS normally.
2. A **USB stick, 8 GB or more**. It will be erased.
3. A **second USB stick with a ChromeOS recovery image** on it, made with the
   [Chromebook Recovery Utility](https://support.google.com/chromebook/answer/1080595)
   for model *ASUS Chromebook Detachable CM14 (CM1406)*. This is the way back if
   the internal storage is ever involved. For a USB-only test it is not needed,
   but make it anyway: it costs ten minutes and the day it is needed it cannot
   be made.
4. The `usb-image` artefact from a CI run that had a **kernel partition
   supplied and verified** (`docs/PHASE9-BUILD.md`, "The kernel blob"). If the
   run published only `boot-chain`, there is no image: that run had no kernel
   partition, and an image cannot be built without one. Read
   `NO-IMAGE.txt` there for what to supply.

Record, before touching anything:

```sh
crossystem | sort > /home/chronos/user/crossystem.before
sudo cgpt show /dev/mmcblk0 > /home/chronos/user/cgpt.before
```

Those two files are the restore reference for `docs/EMMC_RECOVERY.md`.

---

## Step 1 — write the image

On a Linux machine, or from the ChromeOS developer shell with the image copied
to Downloads:

```sh
lsblk -o NAME,SIZE,TRAN,MODEL          # confirm the stick: TRAN must be usb
sudo dd if=tarkin-usb.img of=/dev/sdX bs=4M status=progress conv=fsync
sync
bash scripts/build/assemble-usb-image.sh --verify-only --out /dev/sdX
```

The last command reads the stick back. It must report the protective MBR, the
GPT header, the arm64 kernel header and the ext4 superblock. If it does not,
the write was truncated; rewrite and check again.

---

## Step 2 — tell the firmware to allow it

In the ChromeOS developer shell:

```sh
sudo crossystem dev_boot_signed_only=0
sudo crossystem dev_boot_usb=1
crossystem dev_boot_signed_only dev_boot_usb
```

`dev_boot_signed_only=0` accepts a kernel signed with the developer key instead
of Google's release key — that is the whole point of the architecture, and it is
also a real reduction in boot-chain security. Set it back to `1` when you are
done testing. `dev_boot_usb=1` allows Ctrl+U to boot from the stick.

Neither is a firmware write: `crossystem` sets flags in the firmware's
non-volatile storage, and both are reversible with the same command. Nothing
here flashes anything.

---

## Step 3 — boot it

Shut down. Insert the stick. Power on and press **Ctrl+U** at the
"OS verification is OFF" screen (or choose *Boot from external disk* in the
developer menu).

What each outcome means:

| What you see | Reading | Next |
| --- | --- | --- |
| Nothing changes; ChromeOS boots | the firmware did not accept the stick as bootable. The kernel partition is probably not a valid signed blob, or `dev_boot_usb` is 0 | re-check `crossystem`, and `futility vbutil_kernel --verify` the blob |
| The screen stays black past the firmware screen | the kernel was loaded and did not get to the console. Most likely a wrong command line, a missing `console=`, or the DTB not matching | attach a USB keyboard if the internal one is not up; try `earlycon`; see step 5 |
| "OS verification is OFF" loops back to the developer screen | the kernel signature was rejected | the blob was signed with a key the firmware does not trust |
| A text console appears | **this is the interesting case**: the userspace is starting | go to step 4 |

There is no expectation to meet here. This is the first time it has been tried.

---

## Step 4 — if a console appears

Log in as the user the rootfs was staged with (`--user`, default `tarkin`) on
the physical keyboard. Then, in order:

```sh
cat /etc/tarkin/rootfs-status 2>/dev/null          # should not say INCOMPLETE
cat /proc/cmdline                                   # what the kernel actually got
ls /lib/modules/                                    # the running release
uname -r
dmesg | grep -iE 'mmc|panel|elan|rt5650|mt7925'     # did the hardware appear
cat /etc/fstab                                      # PARTUUID, not /dev/...
mount | grep ' / '                                  # is the root the stick
```

Save the output:

```sh
sudo tarkin-diag > /tmp/diag.txt
dmesg > /tmp/dmesg.txt
```

Copy both to the stick's writable area or to another stick:

```sh
sudo mount /dev/sda1 /mnt && sudo cp /tmp/*.txt /mnt/ && sudo umount /mnt
```

The point of this step is **evidence**, not success. `tarkin-diag` reports what
it finds and labels what it cannot determine; a screenshot of a black screen is
not evidence, a `dmesg` is.

---

## Step 5 — expected failures, and what they mean

These are the parts of the architecture that are plausible but unproven. Each
one has a signature, so a failure can be identified rather than guessed at.

| Symptom | Probable cause | What to try / what it would prove |
| --- | --- | --- |
| Console appears, then `Kernel panic - not syncing: VFS: Unable to mount root fs` | the root `PARTUUID` does not match the disk actually booted (the stick was re-written, so its PARTUUID changed) | the image's fstab must be regenerated after any rewrite; `assemble-usb-image.sh` writes the fstab at build time from the image it just created, so a mismatch means an older image |
| Panic: `no working init found` | root mounted, `/sbin/init` missing or not executable | check the rootfs was staged with `--base`; `ls /sbin/init` on the stick from another machine |
| Boots, but the keyboard does nothing | the CM1406 keyboard overlay is not applied, or the input modules are not loaded | `dmesg | grep -i elan`; `modprobe` the module named in `rootfs/etc/modules-load.d/tarkin-input.conf` |
| Boots to a black panel but the system is alive (write activity, Wi-Fi connects) | the panel is not brought up by the stock kernel's driver in this configuration | `tarkin-console` writes to `/var/log/tarkin/console.log`; `cat` it over Wi-Fi or from another stick |
| Wi-Fi does not appear | MT7925 firmware missing from `/lib/firmware` | `dmesg | grep -i mt7925`; `ls /lib/firmware/mediatek`; phase 8's validator checks the firmware references the modules ask for |
| It boots to ChromeOS even though the stick is in | `dev_boot_usb` reset, or the stick is not seen as bootable | `crossystem dev_boot_usb` |

None of these has been observed. They are the plausible ones, listed so that the
first real failure is diagnosed instead of described.

---

## Step 6 — put the machine back

Whatever happened:

```sh
sudo crossystem dev_boot_signed_only=1
sudo crossystem dev_boot_usb=0        # only if you no longer want Ctrl+U
crossystem dev_boot_signed_only dev_boot_usb
```

Remove the stick, reboot, confirm ChromeOS starts normally. If it does not, you
have not modified the internal storage — the USB-only procedure never writes to
it — so the recovery image is the way back.

---

## Report what happened

A boot test produces facts, not a verdict. When reporting, include:

- the CI run id and the `SHA256SUMS` of the artefacts;
- whether the image carried a real kernel blob or the test payload;
- `dmesg`, `cat /proc/cmdline`, `crossystem`, `cgpt show /dev/mmcblk0`;
- the exact point it stopped, quoted, not paraphrased.

Until that report exists, the status of this project is: **build pipeline
verified, boot unverified.** That is the honest sentence, and it stays that way
until a machine says otherwise.

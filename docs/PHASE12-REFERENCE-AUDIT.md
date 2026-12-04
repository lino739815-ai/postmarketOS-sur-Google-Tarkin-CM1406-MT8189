# Phase 12 — audit of the reference implementation, and what we took from it

> **Historical document.** This records what was decided and built during one
> phase of the project. It is kept because the reasoning and the measurements
> are still worth reading, but it is **not** the current state of the project
> and its instructions may no longer work. For the current documentation start
> at [../README.md](../README.md) and [INSTALL.md](INSTALL.md).

Reference: `codebutnotnerd/boot-arch-linux-on-CM1406-asus-without-using-ssh`
at commit `f2dbc48` ("Update supported board name in README").
All line numbers below are from that commit. Nothing here is inferred from a
file name: every claim cites the script and the line that does it.

---

## 1. The architecture, in one paragraph

The reference does not build a bootable image anywhere except on the
Chromebook. There is no Linux PC in the loop and no kernel in the repository.
`install/install-usb.sh` runs **on the device**, from VT2, as root; it reads the
kernel partition the machine booted from, re-signs it with the ChromeOS
developer keys that ship inside ChromeOS, writes a ChromeOS-style GPT on a USB
stick, copies the modules and firmware **of the running kernel** onto the
stick's root, and is done. ChromeOS on the internal eMMC is never touched.

Our phase 11 half-finished this: it built and verified the format, but the only
way to obtain the blob was a `workflow_dispatch` input, which means a human with
a Linux PC had to carry the file back. Phase 12 removes that step.

---

## 2. Where each piece lives in the reference

| What | File:line | What it actually does |
| --- | --- | --- |
| entry point | `install/go.sh` (153 lines) | the "no SSH" path: runs on the Chromebook, drives the installer |
| the installer | `install/install-usb.sh` (1124 lines) | everything below |
| board check | `install/install-usb.sh:200-203` | `tr '\0' ' ' < /proc/device-tree/compatible`, requires `google,tarkin`, overridable with `FORCE_BOARD=1` |
| USB-only guard | `install/install-usb.sh:206-214` | rejects `mmcblk`, requires `/sys/block/$name`, requires the sysfs path to contain `/usb`, requires it is not `rootdev -s -d` |
| target is not in use | `install/install-usb.sh:214` → `lib-chromeos.sh:49` `tarkin_is_safe_usb_disk` | holders, swap, mounts in every mount namespace, open file descriptors |
| devkeys | `install/install-usb.sh:217-218` | `KB=/usr/share/vboot/devkeys/kernel.keyblock`, `SK=…/kernel_data_key.vbprivk` |
| **which partition is the kernel** | `install/install-usb.sh:221-227` | `rootdev -s -d` + `rootdev -s`; the last digit of the root decides: `root_num` must be 3 or 5, and the kernel is `root_num - 1` |
| modules of the running kernel | `install/install-usb.sh:230` | `[[ -d "/lib/modules/$KVER" ]]` with `KVER=$(uname -r)` |
| **the repack** | `install/install-usb.sh:716-725` | `dd` the kernel partition to `stock.bin`, `futility vbutil_kernel --repack … --oldblob stock.bin --keyblock $KB --signprivate $SK --config cmdline --flags 0`, then `--verify` |
| size bound | `install/install-usb.sh:725` | the signed result must be ≤ 64 MiB |
| firmware flags | `install/install-usb.sh:724` → `lib-chromeos.sh:22` `tarkin_enable_usb_boot` | `crossystem dev_boot_external=1` **or** `dev_boot_usb=1` (whichever the firmware knows), then `dev_boot_signed_only=0`, then reads both back and fails if they did not stick |
| the GPT | `install/install-usb.sh:785-788` | `cgpt create`, `cgpt boot -p`, `cgpt add -i 1 -t kernel -b 8192 -s 131072 -l KERN-A -S 1 -T 1 -P 15`, `cgpt add -i 2 -t data …` |
| table re-read | `install/install-usb.sh:792-806` | after `cgpt`, the kernel may still see the old table; re-reads `blockdev --getsz` up to 5 times and refuses with "unplug and replug" rather than writing into a stale view |
| modules and firmware | `install/install-usb.sh:890-893` | `cp -a "/lib/modules/$KVER" "$MNT/usr/lib/modules/"`, `cp -a /lib/firmware/. "$MNT/usr/lib/firmware/updates/"` |
| write + read-back | `install/install-usb.sh:1066-1073` | `dd` the blob to p1, read it back, `md5sum` compare, `futility --verify` the read-back, then `cgpt add -i 1 -S 1 -T 1 -P 15` |
| boot instructions | `install/install-usb.sh:1105-1124` | Ctrl+U at the "OS verification is OFF" screen |
| command line changes | `scripts/set-cmdline.sh:34-43` | four modes (`--debug`, `--probe`, `--same`, `--normal`) that exist to bisect a boot failure |
| module guard on a re-sign | `scripts/set-cmdline.sh:53-68` | refuses to write the running kernel if the stick lacks `/usr/lib/modules/$(uname -r)` |
| diagnosis | `scripts/check-usb.sh` (119 lines) | GPT, type GUID, priority/tries/successful, `futility --verify`, fstab PARTUUID against the actual partition UUID, modules, pstore |
| the evidence for all of it | `notes/tarkin-findings.md` | the author's device observations, including "flags 0 (0x1 froze the boot on this board)" and "ChromeOS tools present: cgpt, futility, bsdtar, dtc, mkfs.ext4, chroot, curl. **Absent: python3**" |

---

## 3. The five details that decide whether it boots

These are the ones that are not obvious and that a reimplementation gets wrong.

### 3.1 The kernel partition is derived, never assumed

`install/install-usb.sh:221-227`:

```sh
running_disk="$(rootdev -s -d)"
running_root="$(rootdev -s)"
root_num="${running_root##*[!0-9]}"
[[ "$root_num" == 3 || "$root_num" == 5 ]] || die "Unexpected ChromeOS root partition"
kern_num=$((root_num - 1))
part_kern="$(tarkin_part "$running_disk" "$kern_num")"
```

On the internal eMMC of this machine **partition 1 is the stateful partition**
(`notes/tarkin-findings.md`: "p1 STATE (encrypted), p2/p4 kernels, p3/p5 roots").
Any implementation that starts from "the kernel is on p1" copies the stateful
partition and calls it a kernel. `p1` is only the kernel on a *stick this
installer made*, which is why `check-usb.sh` and `set-cmdline.sh` look at p1
while the installer looks at `kern_num`.

Our phase 12 turned this into `tarkin_kernel_partition_for_root` in
`scripts/lib-kernel-recovery.sh`, with the root-number pairing and a `cgpt`
type-GUID cross-check that the reference does not do.

### 3.2 `--oldblob` is what preserves the DTB and the overlays

`--repack --oldblob stock.bin` (`install/install-usb.sh:718`) copies the body
byte for byte and rebuilds only the vblock and the config. The device tree, the
five CM1406 overlays and the kernel Image reach the stick because they were
already inside the stock blob, never because anything rebuilt them.

`notes/tarkin-findings.md`: the stock kernel is "~14 MB FIT containing
`mt8189-skywalker-tarkin.dtb` and the overlays `tarkin-touchscreen`,
`tarkin-kb-cm1406`, `tarkin-kb-cm1406-backlight`, `tarkin-ca-kb-cm1406`,
`tarkin-ca-kb-cm1406-backlight`".

### 3.3 `--flags 0`

`install/install-usb.sh:722`, `scripts/set-cmdline.sh:78`,
`scripts/preflight-tarkin.sh:62`. `notes/tarkin-findings.md`:
"flags 0 (0x1 froze the boot on this board)". This is not a default: it is the
difference between a boot and a machine that hangs after "jumping to kernel"
with nothing on screen and nothing in pstore.

### 3.4 The command line depends on the firmware's own expansion

`scripts/set-cmdline.sh:24`:

```
console= loglevel=7 init=/sbin/init root=PARTUUID=%U/PARTNROFF=1 rootwait rw
noinitrd net.ifnames=0 lsm=capability,landlock,yama,bpf cpuidle.governor=teo
irqchip.gicv3_pseudo_nmi=1
```

`%U` is expanded by vboot to the PARTUUID of the partition the kernel came
from; `PARTNROFF=1` means "the next one". So the root is found without any
hardcoded UUID, and the stick can be built on any machine. `init=/sbin/init` is
Alpine's OpenRC.

### 3.5 The modules must be the *running* kernel's

`install/install-usb.sh:230` and `scripts/set-cmdline.sh:53-68`. Because the
blob is the running kernel, its vermagic is fixed. The stick must carry
`/lib/modules/$(uname -r)` of the machine, not of any postmarketOS or Alpine
kernel package. The reference goes further and refuses to re-sign later if the
stick's modules no longer match.

---

## 4. What the reference does that we deliberately do not

| Reference behaviour | Ours | Why |
| --- | --- | --- |
| `crossystem dev_boot_external=1` inside the installer (`install-usb.sh:724`) | not done by `install-usb.sh`; reported and instructed | The user's constraint for this project is that firmware state is not modified automatically. `check-usb.sh` prints the required values and `scripts/lib-chromeos.sh` has `tarkin_enable_usb_boot` available, but the installer only reports. |
| validates only with `futility --verify` | validates with the phase 11 verifier, and says which one ran | `futility --verify` answers "the signature parses". It does not answer "the preamble flags are 0", "the body still has the Tarkin DTB", or "the command line names a root". |
| `cgpt` for the stick's GPT | `cgpt` (unchanged) | On the device `cgpt` exists; only CI lacked it, which is why the *image builder* uses `sgdisk`. |
| writes to the stick with `md5sum` for the read-back | `sha256sum` + the full verifier | no reason to keep MD5 in a new script. |
| no dry-run for the USB path | `install-usb.sh` has `--dry-run` | a USB path that cannot be rehearsed is a path that gets rehearsed on a real stick. |

---

## 5. Where our implementation is the same, and where it differs

Same, because it is the procedure that is known to work on this board:

* the blob comes from `dd if=<running kernel partition>` and nothing else;
* the repack is `--repack --oldblob` with `--flags 0`;
* the keys are `/usr/share/vboot/devkeys/kernel.keyblock` and
  `kernel_data_key.vbprivk`;
* the command line is the reference's, byte for byte, including `%U`;
* p1 is a ChromeOS kernel partition with `-t kernel -S 1 -T 1 -P 15`;
* the modules and firmware copied onto the stick are the running kernel's;
* the diagnosis is the GPT, the signature, the modules and pstore.

Different:

* the repack lives in one function (`scripts/lib-kernel-recovery.sh`) that four
  callers share, instead of being written out in four scripts;
* the kernel partition is cross-checked against its GPT type GUID, not only its
  number;
* the body is inspected before signing (`scripts/chromeos/inspect-fit.sh`):
  if the FIT lacks the Tarkin DTB or one of the five overlays, nothing is
  signed. A repack cannot add them, so signing would only produce a stick that
  boots without a display, a keyboard or eMMC;
* the result is verified twice, and the command line is read back out of the
  signed blob and compared to what was asked for;
* verification falls back to `futility` only when there is no `python3`, and
  says so in the report — ChromeOS on this machine has no `python3`
  (`notes/tarkin-findings.md`).

---

## 6. What this audit establishes, and what it does not

**Established by reading the reference** (`A` for this project, `B` in the
report's three categories): the procedure above, with the line numbers given.

**Established by the reference's own device notes, not by us**: that the
procedure boots *that* machine; that `--flags 0x1` freezes it; that the stock
blob is a ~14 MB FIT with those five overlays; that ChromeOS on this board has
no `python3`.

**Not established by anyone**: that our stick boots. Nothing in this phase
changes that sentence.

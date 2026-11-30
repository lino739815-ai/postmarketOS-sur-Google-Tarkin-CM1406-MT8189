# Building the image in CI (phase 9)

This document is the operating manual for
`.github/workflows/build.yml`. It exists because the project no longer has a
Linux PC: everything that can be computed is computed on a GitHub-hosted
runner, and the Chromebook is reserved for the things only it can do.

The workflow has three jobs, each blocking the next:

| Job | Runner does | Takes |
| --- | --- | --- |
| `static` | syntax of every script, the offline test suite, a check that no key material is committed, a check that nothing can reach the eMMC installer | ~1 min |
| `rootfs` | downloads an Alpine aarch64 minirootfs, stages the rootfs, installs the package set, validates the tree, publishes it as a tar | ~5 min |
| `image` | validates the FIT description, assembles a GPT disk image, reads it back and verifies it, publishes image + checksums | ~3 min |

Artefacts, kept 30 days:

- `rootfs` — `tarkin-rootfs.tar.gz`, its sha256, and the exact Alpine
  minirootfs filename and digest the build used.
- `usb-image` — `tarkin-usb.img`, `tarkin.its` (the FIT source), the
  verification report, `SHA256SUMS`, and `TEST-IMAGE-README.txt` when the image
  carries a synthetic kernel.
- `build-logs` — the FIT and image verification reports, even on failure.

---

## What a green run does and does not mean

**It means** the tree is complete and internally consistent; the rootfs
assembles from a real Alpine release; the FIT description names a kernel, the
Tarkin DTB and all five CM1406 overlays; the image it produced has a protective
MBR, a GPT header at LBA 1, an arm64 kernel blob in p1 and an ext4 superblock in
p2; and 273 offline tests pass.

**It does not mean the system boots.** Nothing in CI boots anything. The one
thing CI cannot produce is the kernel blob, because it is Google-signed and
device-bound — see the next section. When that blob is missing, the image is
built with a synthetic 4 MiB payload and shipped with `TEST-IMAGE-README.txt`
saying so. That image proves the *layout*. It will not boot, and the project
treats any reading of "CI green" as "bootable" as a defect.

---

## The kernel blob

The boot architecture is unchanged from phase 7: the **stock ChromeOS kernel**
for this board, with a modified command line, re-signed with the developer keys
already present on the Chromebook. It is not built here, and it cannot be
downloaded: it is extracted from the machine.

On the Chromebook, in the ChromeOS developer shell:

```sh
# The running kernel partition. "-b 2" reads the main (not the backup) copy.
sudo dd if=/dev/mmcblk0p2 of=/home/chronos/user/Downloads/kernel.bin bs=1M
sha256sum /home/chronos/user/Downloads/kernel.bin
```

> The exact partition number depends on the slot ChromeOS booted from. Confirm
> before trusting it:
>
> ```sh
> rootdev -s            # e.g. /dev/mmcblk0p3 (the rootfs slot)
> # the kernel slot is the slot one less: p2 for p3, p4 for p5
> crossystem mainfw_type
> ```
>
> A kernel blob taken from the wrong slot boots nothing. If unsure, stop.

Then download that file from ChromeOS to your computer, and either

- **attach it to the run** — Actions → *build* → *Run workflow* → put the
  artifact name containing `kernel.bin` in `kernel_blob`, or
- **keep it local** and assemble the image yourself (below), which needs no
  runner at all for this step.

The blob is never committed. A workflow check fails the build if key material
appears in the tree.

> **A kernel partition from `dd` is not enough.** Running `dd` on `/dev/mmcblk0p2`
> gives you the 64 MiB partition, most of it padding and a **vboot-signed FIT**
> (the stock kernel partition holds the kernel Image *and* the device tree, plus
> overlays, inside that signed blob). What p1 on the stick must contain is a
> blob that `futility vbutil_kernel --verify` accepts. Without a signature it is
> not a ChromeOS kernel partition, whatever the arm64 magic at offset 56 says,
> and depthcharge refuses it before it looks for a root filesystem.
>
> So the sequence is: take the partition contents, **repack** them with the
> developer keys and the new command line (`scripts/set-cmdline.sh`, which runs
> `futility vbutil_kernel --repack ... --flags 0`), verify the result, and use
> *that* file as `--kernel`. Flags must be `0`: `--flags 0x1` froze this board
> (see the reference project's notes, and `docs/BOOT.md`).
>
> The image verifier enforces this. A bare arm64 `Image` in p1 is refused unless
> `--allow-unsigned` is given, and that flag exists only for the CI test image.

### If the blob needs re-signing

The command line is what makes the stock kernel boot a postmarketOS rootfs, so
the blob that goes into p1 is the one **with the modified command line**, signed
with the Chromebook's developer key. That step happens on the Chromebook and is
described in `docs/PHASE9-BOOT.md`; the FIT description produced by
`scripts/build/fit-prepare.sh --its` is the input to it. CI validates that
description and never signs anything.

---

## Assembling an image locally (no runner needed)

The workflow is convenient, not mandatory. With a Linux machine and root:

```sh
apt install vboot-utils u-boot-tools device-tree-compiler e2fsprogs

# 1. rootfs from the Alpine minirootfs for this release
curl -LO https://dl-cdn.alpinelinux.org/alpine/v3.22/releases/aarch64/alpine-minirootfs-3.22.2-aarch64.tar.gz
sudo bash scripts/build/rootfs-stage.sh --base alpine-minirootfs-3.22.2-aarch64.tar.gz \
     --out dist/rootfs --keymap fr --user tarkin

# 2. the FIT description, and its validation
bash scripts/build/fit-prepare.sh --its --out dist/tarkin.its
bash scripts/build/fit-prepare.sh --validate dist/tarkin.its

# 3. the image (kernel.bin is the re-signed blob from the Chromebook)
sudo bash scripts/build/assemble-usb-image.sh \
     --rootfs dist/rootfs --kernel kernel.bin --out dist/tarkin-usb.img

# 4. read it back
bash scripts/build/assemble-usb-image.sh --verify-only --out dist/tarkin-usb.img
```

Without a Linux machine, the same four commands are what the workflow runs.

---

## Writing the image to a stick

This is the one step that writes a device, and it is deliberately not in any
script here: `assemble-usb-image.sh` only ever writes `--out`.

```sh
lsblk -o NAME,SIZE,TRAN,MODEL        # find the stick; check TRAN=usb
sudo dd if=dist/tarkin-usb.img of=/dev/sdX bs=4M status=progress conv=fsync
sync
```

Then `bash scripts/build/assemble-usb-image.sh --verify-only --out /dev/sdX`
reads the stick back and checks it, which is the fastest way to catch a truncated
write. Use `docs/PHASE9-BOOT.md` for the boot procedure.

Alternatively use `install/install-usb.sh` on the Chromebook, which builds the
stick in place and refuses anything that is not a USB disk (phase 8).

---

## Reproducibility

| Pinned | Where |
| --- | --- |
| Alpine release | `ALPINE_VERSION` / `ALPINE_BRANCH` in the workflow; the exact minirootfs filename **and** its sha256 are published with the rootfs artefact |
| runner image | `ubuntu-24.04` |
| kernel partition geometry | `scripts/lib-tarkin.sh` (`TARKIN_KPART_START`, `TARKIN_KPART_SECTORS`, `TARKIN_ROOT_START`) |
| package set | `packages/manifest.sh`, resolved to `dist/rootfs/etc/tarkin/packages.list` |

**Measured, not assumed.** Two builds of the same rootfs and kernel blob in the
development sandbox produced images that differ in **1398 bytes**, every one of
them inside p2's ext4 metadata:

| Region | Two builds |
| --- | --- |
| bytes 0 .. p2 start (MBR, GPT, whole 64 MiB kernel partition) | **identical** |
| file data blocks inside p2 | identical |
| ext4 superblock `s_wtime`/`s_mtime`/`s_lastcheck`, inode timestamps, and per-group block/inode bitmaps | differ |

The causes are the build second (inode and superblock timestamps) and
`mke2fs`'s randomly seeded directory hash. `tests/test-phase9-build.sh` checks
the partition table and the kernel partition byte for byte, and says in its
comment that the whole image is *not* reproducible rather than pretending
otherwise:

```
cmp -l img1 img2 | wc -l   →   1398
```

To narrow this further one would pass `-U`, `-E hash_seed=…` and
`SOURCE_DATE_EPOCH` to `mke2fs`, and set the timestamps of the staged tree.
That is not done, because the build's own timestamps are not what makes a boot
fail, and a half-pinned build that still differs is worse than one documented
as differing. Not reproducible, and known to be: APT tool versions and the ext4
UUID/timestamps. The rootfs *tree* is identical; the image is not.

---

## Failure modes worth recognising

| Symptom | Cause |
| --- | --- |
| `p1 holds a bare arm64 Image with no vboot signature` | the blob is a raw `Image`, not a repacked/signed kernel partition. depthcharge refuses it. See "The kernel blob" above |
| `refusing an unverifiable kernel partition` | `futility` is absent *and* `--allow-unsigned` was not given, so nothing could verify p1. Correct for a real build; the test build passes the flag explicitly |
| `no /sbin/init` in the rootfs job | the minirootfs download failed and an empty tree was staged — the job fails rather than publishing it |
| `package installation incomplete` | the Alpine mirror moved; re-run, and pin `ALPINE_VERSION` if it persists. The build continues, but the rootfs is *not* complete: check the log before using the artefact |

Any of these means the artefact is not to be written to a stick.

---

## What was verified where

| Check | Where it runs | Real? |
| --- | --- | --- |
| `bash -n` on every script | CI `static` | yes |
| offline suite, 18 suites / 273 tests | CI `static`, and locally | yes |
| image verification (MBR, GPT, arm64 magic, ext4 superblock) | CI `image`, against the image just built | yes — byte reads, no assumptions |
| image verification | locally, in this development sandbox, on images built here | **yes** — `mke2fs` is present, `cgpt` was replaced by the `sgdisk` backend through a shim, and a 6.1 GiB image was assembled and read back. The `cgpt` backend itself has still never executed anywhere |
| anything involving boot | nowhere | no |

The last row is the important one, and it applies to everything after this
document: no image described here has been booted. The assembler has now been
run for real locally (sgdisk backend, real `mke2fs`, real ext4, verifier reading
the result back), so the layout logic is no longer untested — but the `cgpt`
backend and everything the firmware does with the result remain unexecuted.

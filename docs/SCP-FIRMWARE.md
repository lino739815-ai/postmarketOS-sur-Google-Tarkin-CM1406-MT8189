# The MT8189 SCP firmware: what it is, who may redistribute it, and how it gets installed

> **Status: resolved, and it is not a blocker.** Phase 15 recorded this firmware
> as "not redistributable, therefore the decoder cannot be finished". That was
> **wrong**, and this page replaces that conclusion with the licence text and a
> package name. What is still blocked is the *kernel* side (§5), and that is a
> different problem with a different owner.

---

## 1. What the file is

`mediatek/mt8189/scp.img` is the firmware for the MT8189 **SCP** (System
Companion Processor), a RISC-V core inside the SoC. The MT8189 video decoder is
not standalone hardware: it is driven by this co-processor over IPI, so the
decoder cannot bind until the SCP is running. That is why the file is on this
page and not somewhere in a Wi-Fi footnote.

- **Size:** 6 588 300 bytes.
- **Version:** v1.0.0, built 2025-08-04 (internal tags `scp at 9a0dfa3`,
  `common at 2b79cd6`, `kernel at 0a152c2`).
- **Installed path:** `/lib/firmware/mediatek/mt8189/scp.img`.
- **Loaded by:** `drivers/remoteproc/mtk_scp.c` when the `mediatek,mt8189-scp`
  node probes.

**[SRC]** the linux-firmware submission and the `WHENCE` delta, quoted in §2.

## 2. The licence, and what it actually permits

Phase 15 said "redistribution terms are not established". They are established,
and they are favourable. `WHENCE` in linux-firmware carries:

```
File: mediatek/mt8189/scp.img
Version: v1.0.0

Licence: Redistributable. See LICENCE.mediatek for details.
```

**[SRC]** `WHENCE`, linux-firmware; the entry was added by Huayu Zong
`<huayu.zong@mediatek.com>` in *"[PATCH] mediatek: Add MT8189 SCP firmware"*
(2025-08-12) and merged by Josh Boyer on 2025-08-13.

`LICENCE.mediatek` reads, in full:

> MediaTek Inc. grants permission to use and redistribute aforementioned firmware
> files for the use with devices containing MediaTek chipsets, but not as part of
> the Linux kernel or in any other form which would require these files
> themselves to be covered by the terms of the GNU General Public License or the
> GNU Lesser General Public License.

Read that carefully, because it grants one thing and withholds another:

| Question | Answer from the licence |
|---|---|
| May we redistribute it? | **Yes** — "use and redistribute" |
| For what? | **This device** — "devices containing MediaTek chipsets" |
| Inside the kernel tree? | **No** — "not as part of the Linux kernel" |
| Under the GPL? | **No** — explicitly excluded from GPL/LGPL coverage |
| May we modify it? | Not granted. We do not. |

So the correct handling is the one every distribution already uses: the blob
ships **as a firmware package**, next to the kernel, never inside it, and always
with the licence text. This project does exactly that and no more.

## 3. How it gets installed, and why not by us

The file is already in the distribution. Alpine's `linux-firmware` APKBUILD
splits `/lib/firmware/*` by vendor folder, and `mediatek` is one of them:

```sh
_folders="... mediatek ..."
for i in $_folders; do
        subpackages="$pkgname-$i:_folder $subpackages"
done
```

which produces **`linux-firmware-mediatek`**, containing
`/usr/lib/firmware/mediatek/mt8189/scp.img`. (Debian/Ubuntu ship the same file
in their own `linux-firmware-mediatek`, and Arch in `linux-firmware-mediatek`.)

So the instruction is a package name, not a download:

```sh
apk add linux-firmware-mediatek
```

That is what `install-usb.sh --hwvideo` does, and what
`kernel/mainline/scripts/mainline-firmware.sh` checks for.

### Why the blob is not vendored here, and never will be

Even though redistribution is allowed, three rules of this repository say no:

1. **"No unverified blobs."** A copy in Git would be a copy nobody audits against
   upstream. The package is the audit trail: its version, its source and its
   signature are the distribution's problem, correctly delegated.
2. **"No proprietary firmware unless redistribution is verified."** It is
   verified now, but the verification is *by the distribution*. Re-hosting it
   would make this project a distributor of MediaTek firmware, with obligations
   (licence text alongside, unmodified binary, no GPL boundary) that add nothing.
3. **The licence forbids it being "part of the Linux kernel"**, and this
   repository builds kernels.

`tests/test-video.sh` enforces the first two: no `scp.img` may exist anywhere in
the tree, and the installer must not try to fetch one.

## 4. What the user has to do, exactly

Nothing, if the rootfs was built with `--hwvideo` on a distribution that packages
the file, which Alpine does.

If the file is missing, the diagnosis is one command:

```sh
ls -l /lib/firmware/mediatek/mt8189/scp.img
```

and the fix is one command:

```sh
apk add linux-firmware-mediatek
```

If a user is on a rootfs built without that package and wants to supply the file
by hand, the legitimate routes are all ordinary ones: install the package, or
copy the file out of the ChromeOS image already on the machine (it is the same
blob, and it is on hardware they own). **No bypass is involved and none is
offered**: this project does not extract anything from a locked device, does not
touch firmware write protection, and does not write to eMMC.

## 5. What this changes, and what it does not

**Resolved:** the firmware is available, legally redistributable, packaged, and
installable with one command. Phase 15's "firmware wall" does not exist.

**Not resolved:** the kernel cannot bind the SCP yet. That is
`kernel/mainline/series/75-scp.series`, blocked on a maintainer-requested rename
of shared helpers (`mt8192_*`/`mt8195_*` → generic names) before it lands. The
decoder series (`50-vcodec.series`) is at v13 with an open devicetree-binding
objection.

So the honest ordering of the remaining blockers is now:

1. `mtk_scp.c` platform data — **kernel**, maintainer change requested.
2. `mtk_vcodec_dec` compatible — **kernel**, binding objection open.
3. the firmware — **done**, `apk add linux-firmware-mediatek`.

Phase 15 had 3 as the largest and least tractable. It is now the smallest.

## 6. Reproducing the verification

```sh
# the upstream licence record
curl -s https://gitlab.com/kernel-firmware/linux-firmware/-/raw/main/WHENCE \
  | grep -A3 'mediatek/mt8189/scp.img'

# the package that carries it
apk search -x linux-firmware-mediatek

# what the repo promises
bash scripts/hardware/verify-upstream.sh --firmware
```

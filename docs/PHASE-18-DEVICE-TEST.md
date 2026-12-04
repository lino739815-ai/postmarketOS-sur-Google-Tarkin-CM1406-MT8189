# Physical test on the CM1406 — what to run, and what you should see

For someone holding the Chromebook, with **no Linux PC**. Every command is typed
on the Chromebook itself. Nothing here writes to the eMMC, the firmware, the
ChromeOS partitions or the boot flags.

There are four parts. **A** is read-only on the Chromebook's own ChromeOS and
takes two minutes. **B** is the main test, on our postmarketOS stick. **C** and
**D** are the optional experimental ones and may simply not work — that is a
useful result, not a failure of the test.

> **Do this first:** part A. It settles a question the whole project has been
> guessing at, and it needs no stick at all.

---

## Before anything: what you need

| Thing | Why |
|---|---|
| The Chromebook, powered on | — |
| The postmarketOS USB stick | parts B, C, D |
| A way to get the report back to me | see "Sending the report" at the end |

You do **not** need: a second computer, a Linux PC, an internet connection on the
stick, or any package installed permanently anywhere.

### Getting to a terminal on ChromeOS (part A)

1. Press `Ctrl` + `Alt` + `→` (right arrow) if you are on a normal window —
   or `Ctrl` + `Alt` + `F2` on some keyboards. A black screen with
   `localhost login:` appears.
2. Log in as `chronos` (no password).
3. You are in the shell for part A. Nothing you type here changes the system;
   the commands only read files.

If `Ctrl`+`Alt`+`F2` shows a login for a different user, `chronos` is the one
without a password.

---

## Part A — read-only checks on stock ChromeOS

Run these **one at a time** and keep the output. They are all reads.

### A1. Is there a real hardware video decoder node?

```sh
ls /dev/video* 2>/dev/null; echo "---"
for d in /sys/class/video4linux/*; do
  echo "$d: $(cat $d/name 2>/dev/null)"
done
```

**What you should see:** a list like `/dev/video0 ... /dev/video5`. The decoder
is the one whose name contains **MT8189 video decoder** or **mtk-vcodec-dec**.
Any number is fine — it changes between boots.

**What it means:** this is the single most valuable line in the whole test. If a
`mtk-vcodec-dec` node exists, the decoder is present on the kernel we boot and
the remaining work is only userspace. If it does not, we were wrong about the
device tree and I need the output.

### A2. Is the co-processor it needs running?

```sh
cat /sys/class/remoteproc/*/state 2>/dev/null
dmesg | grep -i -e scp -e vcodec -e remoteproc | tail -20
```

**Expect:** `running`. The decoder talks to the SCP, so `offline` means nothing
decodes whatever else is installed.

### A3. Is there a GPU render node, or only the vendor device?

```sh
ls -l /dev/mali0 /dev/dri/ 2>&1
for c in /sys/class/drm/*; do
  echo "$c -> $(readlink -f $c/device/driver 2>/dev/null | xargs basename 2>/dev/null)"
done
```

**Expect:** `/dev/mali0` present. A `renderD*` node may or may not be there — I
could not verify this from source, and **either answer is useful**. Write down
whether `renderD128` appears.

### A4. Which Mali userspace does ChromeOS ship? (optional, read-only)

```sh
ls -l /opt/google/chrome/libmali* /usr/lib64/libmali* 2>/dev/null
```

If a file appears, note its name (usually `libmali.so.0.54.1`). You do **not**
need to copy it for part A.

### A5. Is ChromeOS already decoding in hardware?

This uses ChromeOS's own browser — nothing to install:

1. Open Chrome, go to `chrome://media-internals`.
2. Play any YouTube video for ~15 seconds.
3. Go back to the `media-internals` tab and click the newest player entry.
4. Look for a line starting with `kVideoDecoderName` and `video_decoder`.

**Expect** something like `GpuVideoDecoder` or `VDAVideoDecoder` for hardware, or
`FFmpegVideoDecoder` for software. **Copy that line.**

Record the answers to A1–A5 in a text file or on paper. Then come back to
ChromeOS normally (`Ctrl`+`Alt`+`F1`).

---

## Part B — the postmarketOS stick, main diagnostics

### B1. Boot from the stick

1. Turn the Chromebook off.
2. Put the stick in a USB port. **Use a port on the same side you used before**;
   the stick is found there.
3. Hold `Esc` + `F2`(or `Esc` + `Reload` on some models) while pressing Power, to
   get the developer boot menu. If it does not appear, the machine may already
   be in developer mode — then just power on with the stick inserted.
4. At the boot menu choose the **USB** entry. If you see several, choose the one
   mentioning `USB` or `Tarkin`.
5. If it boots to ChromeOS instead, power off and repeat; on some units the menu
   appears only for a moment.

You will land on a console login or straight on the postmarketOS shell.

### B2. Log in

User: `tarkin` (the installer creates it). If a password was set at install
time, use it; otherwise just press Enter.

### B3. Are the diagnostics there?

```sh
tarkin-device-test
```

**Expect** a short usage text listing `gpu`, `video`, `report`. If you get
"command not found", the stick was built from a commit before phase 18; stop and
tell me.

### B4. The GPU test (read-only)

```sh
tarkin-device-test gpu
```

**Expect** something like:

```
== 1. Mali kernel driver
   /dev/mali0: present
== 2. DRM nodes (facts, not a verdict)
   card:        /dev/dri/card0
   render node: none
...
== verdict
   NONE
   no GPU path on this machine
```

`NONE` is the **expected** answer on a fresh stick: we have not installed the
vendor library, so nothing can use the GPU. That is not a failure. What matters
is that steps 1 and 2 report `/dev/mali0: present` and describe the DRM nodes
truthfully.

If `/dev/mali0` says **ABSENT**, that is important: the kernel does not have the
Mali driver and part C cannot work. Tell me.

### B5. The video test (read-only)

```sh
tarkin-device-test video
```

**Expect** a report with seven numbered sections. The interesting lines:

```
== 1. decoder node
   /dev/video5: MT8189 video decoder (driver: mtk-vcodec-dec)
== 3. SCP
   yes
== 5. profiles the driver claims
   none queried
   A PROFILE LIST IS NOT A DECODE. ...
```

A decoder node here that matches part A1 means the kernel side is confirmed on
both systems. `none queried` for profiles is correct until part D is done.

### B6. Collect everything into one bundle

```sh
tarkin-device-test report
```

**Expect** a directory named like `./tarkin-phase18-tarkin-20261204T140000Z/`
and a list of files. That directory is the report — see the end of this page for
how to send it.

---

## Part C — optional: the experimental vendor GPU

**Read this first.** This is the path that *might* put a compositor on the Mali
GPU. Both reference projects did it on **glibc** systems. Our root filesystem is
**musl**, and nobody has tried this library on musl. It may fail at step 3, at
step 4, or work completely. Every outcome is a result I can use.

It is isolated: everything it builds goes into
`/usr/local/lib/tarkin-vendor-gpu/`, and `tarkin-gpu-mali remove` deletes that
directory and nothing else. Removing it returns the machine to exactly its
current state.

### C1. Install the build tools (on the stick, this session only)

```sh
sudo apk add gcc musl-dev libdrm-dev mesa-dev
```

If `apk add` fails because there is no network: **stop here** and tell me. These
packages are not on the stick by default (they are behind the installer's
`--experimental-gpu` flag), and without them the shim and probe cannot be
compiled. Do not work around it.

### C2. Build the shim and the probe

```sh
sudo tarkin-gpu-mali install
```

**Expect:** two build lines and a message about whether libmali was found. If it
says libmali is not there, that is expected — go to C3.

### C3. Supply the vendor library

The library is ChromeOS's own, and it stays where it is. Find its path from part
A4, then either copy it read-only (the mount is a read) or point the tool at it:

```sh
# Option 1: it is already mounted somewhere readable (check first!)
ls -l /opt/google/chrome/libmali*
```

If you cannot see it from the stick, this path **cannot proceed without an
external source**, because we deliberately do not mount the ChromeOS partition.
In that case write down "C3: no accessible libmali" and skip to part D. That
answer is genuinely useful: it means this stack needs a copy supplied on the
stick, which is a decision for me and not something to improvise.

If you do have a readable copy:

```sh
sudo mkdir -p /usr/local/lib/tarkin-vendor-gpu/mali
sudo cp /path/to/libmali.so.0.54.1 /usr/local/lib/tarkin-vendor-gpu/mali/
sudo ln -sf libmali.so.0.54.1 /usr/local/lib/tarkin-vendor-gpu/mali/libmali.so.0
sudo ldconfig 2>/dev/null || true
```

### C4. The eight-step probe

```sh
sudo tarkin-gpu-mali probe
```

This is the one that matters. Reading the result:

| What you see at step 5 | What it means |
|---|---|
| `FAILED ... software renderer` | the library loaded but the GPU is **not** being used; the musl/ABI question is answered "no" for now |
| `ABSENT ... cannot open shared object file` | the library will not load at all; note the exact message |
| `PASS ... GL_RENDERER=Mali-G57` | **this is the result everyone has been waiting for** |
| step 1 `ABSENT` | no `/dev/mali0`; nothing further can work |

Then:

```sh
tarkin-gpu-report
```

which prints the same findings as a summary and exits with a code that says
whether scanout was verified (0), unverified (3), or the compositor would need
the shim (4).

### C5. A compositor (only if C4 step 5 passed)

```sh
eval "$(tarkin-gpu-mali session labwc)"
labwc
```

**Expect one of:** a working desktop (rare and excellent), a crash, or a black
screen. Get out with `Ctrl`+`Alt`+`F2` and log in again.

If a desktop appears: is it smooth? Open a terminal and run
`cat /proc/loadavg`. On llvmpipe an idle desktop usually sits well above 0.5; on
a working GPU it is closer to 0.1.

**This is the only test that can say "the compositor is on the GPU".** Even then,
applications are still on the CPU — that is what `libmali` supports, and it is
what both reference projects report too.

### C6. Undo

```sh
sudo tarkin-gpu-mali remove
```

---

## Part D — optional: hardware video decoding

This is the path with the strongest evidence behind it: the reference project
measured **bit-exact** decoding with it on this SoC, on the ChromeOS kernel —
which is the kernel this stick boots.

### D1. The firmware

```sh
sudo apk add linux-firmware-mediatek
tarkin-firmware
```

**Expect** `tarkin-firmware` to report the SCP image present. If the package is
not available (no network), note it and skip to D4.

### D2. The build prerequisites

```sh
sudo apk add gcc musl-dev meson ninja pkgconf libdrm-dev libva-dev libva-utils ffmpeg
scripts/hardware/build-libva-mtk.sh --check
```

**Expect** a list of ok/missing lines. `libc: musl` is expected and is the
untested case — it says so. `--check` exits 2 if a tool is missing.

Read what it says about **libva's version**. That number must match what the
driver is built against, or libva will refuse to load it silently.

### D3. Build the driver

```sh
scripts/hardware/build-libva-mtk.sh --explain     # the musl question, in full
scripts/hardware/build-libva-mtk.sh --build --patch /path/to/libva-v4l2-request-mtk-mm21.patch
```

The patch file is **not** on the stick (it is third-party work pinned by hash,
not vendored). If you do not have it, this is where part D stops: send me the
`--check` output and say "D3: no patch file". Do not substitute a different one —
the script refuses any patch whose SHA-256 is not the audited one, on purpose.

**If the build fails on musl**, copy the whole error and stop. That error is the
answer to the biggest open question in the project, and it is worth more than a
workaround.

### D4. Does it load and bind?

```sh
scripts/hardware/build-libva-mtk.sh --test
```

**Expect** either a list containing `VAProfileH264...` (the driver loaded and
bound the node) or an error naming why it did not.

### D5. Decode a real file

You need a short H.264 or VP9 file. ChromeOS has sample videos, but the stick
cannot read the ChromeOS partition. Easiest: put a 10-second clip on the same
USB stick before you start, or record one with the Chromebook's camera app
before rebooting.

```sh
tarkin-device-test video --decode /path/to/clip.mp4
```

(`--decode` is an option of `video`, not of `tarkin-device-test` itself.)

**Expect** at step 6:

```
   decoded N frames, bit-identical to software decode
```

That is the only sentence that proves hardware decoding. Anything else —
`node present`, a list of profiles, a library that loaded — is a step on the
way, not the result.

### D6. The full bundle, with the decode

```sh
tarkin-device-test report --decode /path/to/clip.mp4
```

The collector prints the exact bundle name it created and the exact `tar`
command for it. Use the command it prints.

---

## Sending the report

The bundle is one directory. Pick whichever works:

**If the stick has network:** the collector already printed a line like

```
  tar czf /tmp/phase18.tgz -C . tarkin-phase18-<host>-<timestamp>
```

Run that line, then attach `/tmp/phase18.tgz` however you normally send files.

**With no network at all:**

```sh
cd ./tarkin-phase18-*/
cat PRIVACY.txt
cat identity.txt gpu.txt video.txt kernel-view.txt packages.txt
```

Photograph the screen, or type the lines. `PRIVACY.txt` lists exactly what is and
is not in the bundle — read it before sending.

---

## What to tell me afterwards

Six answers, in whatever words are easiest:

1. **A1:** is there a `mtk-vcodec-dec` node on ChromeOS? (number or "none")
2. **A3:** is there a `/dev/dri/renderD*` node? (yes/no)
3. **A5:** what does `kVideoDecoderName` say?
4. **B4:** does step 1 of the GPU test say `present`?
5. **B5:** does step 1 of the video test find the decoder, and does step 3 say
   `yes`?
6. **C and D:** how far did each get? The step number is enough.

Everything else is in the bundle.

## Safety, stated plainly

- No command here writes to `/dev/emmc*`, `/dev/mmcblk*`, the firmware or the
  GBB. The device scripts contain no `dd`, `mkfs`, `sgdisk`, `cgpt`, `flashrom`
  or `mount`, and `tests/test-phase18.sh` fails if one is added.
- Parts A and B are read-only.
- Part C writes only under `/usr/local/lib/tarkin-vendor-gpu/` and is undone by
  `tarkin-gpu-mali remove`.
- Part D writes only under `/usr/local/lib/tarkin-vendor-video/` and is undone by
  `rm -rf` on that directory.
- Nothing is installed permanently on the eMMC. The stick is the system.

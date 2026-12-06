# Which kernel, for what: the ChromeOS 6.6 and mainline comparison, decided

> **This page exists to answer one question with a rule, not a preference:**
> which of the two kernels should a given feature be chased on? Phase 15 left
> that implicit ("mainline for GPU, mainline for video"), and Phase 16 found
> that the answer differs by feature and that one of the two paths is much
> closer than the other.

## 1. The two trees, as they actually stand

| | ChromeOS 6.6 (the stable path) | Mainline (`kernel/mainline/`) |
|---|---|---|
| Where it comes from | ChromeOS kernel, extracted from the machine's own image | built from upstream + a 21-row patch stack |
| Boot path | **stable, in use**: FIT repack into the USB stick's kernel partition | **experimental**, separate slot, isolated (see `docs/BOOT-SELECTION.md`) |
| Board DTS | complete: Google's own `mt8189-skywalker-tarkin` | ours: `dts/mt8189-tarkin.dts`, 21 rows of dependencies |
| Display | working | in progress (series 40 + 4 local patches) |
| GPU | KBase, `/dev/mali0`, **no render node** | panfrost: needs mfgcfg clock + our one-line compatible |
| Video decode | works (SCP enabled by the board, driver `=y`) | needs 2 unmerged series + 1 queued series + firmware |
| Wi-Fi / BT / keyboard / touchpad / audio | working | not yet, and not this project's next priority |

The ChromeOS path is not "the old one". It is the one that boots, and Part F of
the brief is explicit that it must stay. So every decision below is about where
to spend effort, never about replacing it.

## 2. The rule

A feature is chased on the **ChromeOS kernel** when the kernel already does what
the feature needs and the gap is userspace-only. It is chased on **mainline**
when the missing piece is a kernel interface — a driver, a binding, or a
subsystem that does not exist in the ChromeOS tree at all.

Applied honestly, that gives:

| Feature | Which kernel | Why |
|---|---|---|
| Display / console / XFCE | ChromeOS | it already works; mainline display is unfinished and adding risk for no gain |
| Wi-Fi, BT, audio, keyboard | ChromeOS | all working; re-porting them to mainline is a large project with regressions and no benefit |
| **Hardware video decode** | **ChromeOS** | the decoder binds there today. Mainline needs two unmerged series and a third queued one. **This is the reversal of Phase 15's framing.** |
| **GPU via Mesa** | **mainline** | ChromeOS physically cannot: KBase has no DRM render node, and no amount of userspace fixes a missing ioctl contract |
| GPU via vendor blob | neither | glibc-only, needs an EGL shim, and `libmali.so` is not redistributable here — out of scope |

## 3. The three strategies for the GPU, scored

The brief asked for at least three, with compatibility, risk, maintenance burden
and feasibility for each. "Feasibility" here means *reachable by work in this
repository without hardware*, because that is the constraint under which all of
this is written.

### Strategy A — keep the ChromeOS kernel and find a userspace route

- **Compatibility:** impossible, and worth stating precisely once. Mesa talks to
  a DRM render node (`/dev/dri/renderD128` + panfrost ioctls). KBase exposes
  `/dev/mali0` with private ioctls that only ARM's `libmali.so` speaks. These
  are not two paths to one API; they are different kernel ABIs. No Mesa
  configuration, environment variable or library rename bridges them.
- **Risk:** zero, because it cannot proceed.
- **Maintenance burden:** zero, same reason.
- **Feasibility:** **rejected.** It is not "hard", it is not a thing that
  exists. The only genuine userspace route is the vendor blob, which is
  glibc-linked, unshippable here, and would bypass Mesa entirely.

### Strategy B — a dedicated mainline kernel with the DRM driver

- **Compatibility:** panfrost already supports Mali-G57 (Valhall JM, pre-CSF)
  and already carries `mediatek_mt8370_data` for a chip with the same two GPU
  power domains and the same AArch64-only page-table quirk. What is missing is
  one compatible string, which `patches/quigon/mainline-mt8189-gpu.patch`
  supplies, next to the mfgcfg clock driver that must exist before the GPU can
  be powered.
- **Risk:** real and specific, not vague. The MFG power domain must be up before
  the mfgcfg gate is read (that driver sets `.need_runtime_pm`), and
  `vsram_proc1` is pinned at 900 mV by the regulator coupler. Either can fail in
  a way that looks like a panfrost bug.
- **Maintenance burden:** moderate — one local patch to rebase, plus the display
  stack it depends on.
- **Feasibility:** **this is the chosen strategy.** It is the only one where the
  missing piece is known, small, and inside this repository's control.
- **Not yet proven:** whether panfrost's G57 support handles *this* MC2 part's
  revision. `GPU-COMPATIBILITY.md` verdict **B** stands; nothing here raises it.

### Strategy C — integrate the patches into the existing ChromeOS workflow

- **Compatibility:** requires re-adding `CONFIG_DRM_PANFROST` to a vendor kernel
  that also has KBase claiming the same hardware. Two drivers, one DT node.
- **Risk:** **high**, and disqualifying: the ChromeOS kernel is not ours to
  rebuild, its KBase and panfrost would contend for the GPU, and the stable boot
  path (Part F) depends on that exact kernel image. Rebuilding it puts the
  working configuration at risk to gain a driver that still would not accelerate
  without a render node.
- **Maintenance burden:** unbounded — a vendor tree with no upstream future.
- **Feasibility:** **rejected on safety grounds**, not on difficulty. This is the
  strategy that would break the thing the brief says not to break.

## 4. What this means for video, and why it is a reversal

Phase 15 chased video on mainline. That was the wrong direction, and the reason
is now visible in one table:

| Path | What it needs | State |
|---|---|---|
| ChromeOS | nothing — SCP enabled by the board, driver `=y` | **works today** |
| Mainline | `50-vcodec` (v13, binding objected to) + `75-scp` (v3, maintainer-requested rename) + `24-scp-clock` (in linux-next only) + firmware | **three series, none merged** |

So the project's own tooling now says so: `tarkin-video` reports a decoder node
as **expected** on ChromeOS and its absence as a genuine anomaly, while on
mainline its absence is expected. The mainline stack still carries the three
series — they are the long-term path and cost nothing to keep named — but the
feature is no longer *blocked on* them, because it was never blocked at all on
the kernel the board runs.

What is genuinely missing for video is now only: **a physical test** that runs
`tarkin-video --probe` on a CM1406 booted into ChromeOS with
`linux-firmware-mediatek` installed.

## 5. What would make us revisit this

- A CM1406 test showing no decoder node on ChromeOS (then §4's table is wrong
  and something is broken in the board firmware path).
- `mt8189-scp` or `mt8189-vcodec-dec` landing upstream (then mainline video
  stops costing anything, and `scripts/hardware/verify-upstream.sh` will say so).
- A mainline boot that reaches a session, which is the gate for every GPU claim
  and which no amount of source work can substitute for.

`scripts/hardware/verify-upstream.sh` checks the middle one mechanically, so
this page cannot quietly go stale.

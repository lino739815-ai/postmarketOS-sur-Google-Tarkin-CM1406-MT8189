# GPU acceleration (Mesa): the layers, the current state, and what would have to change

> **Status: not available.** No CM1406 runs this project's software with a Mesa
> driver open on this GPU. Nothing on this page is a promise; the far end of it
> is a list of conditions, not a date.
>
> This page is the *operational* companion to two others and deliberately does
> not repeat them:
>
> | For | Read |
> |---|---|
> | is the GPU compatible at all, and with what evidence | [`GPU-COMPATIBILITY.md`](GPU-COMPATIBILITY.md) — verdict **B** |
> | what a mainline kernel would need | [`GPU-PANFROST.md`](GPU-PANFROST.md) |
> | what works on which kernel, at which level | [`GRAPHICS-MATRIX.md`](GRAPHICS-MATRIX.md) |
>
> What is here instead: the seven layers that "GPU acceleration" hides, the
> command that settles each one, and the honest state of each.

---

## 1. Seven layers, seven different answers

The phrase "GPU acceleration" collapses a chain of seven conditions. Each is
independently falsifiable on the machine, and the failure of any one of them
produces the same user-visible symptom — a slow desktop — which is exactly why
they get conflated. A GPU detected is not a GPU accelerated; `/dev/mali0` proves
nothing.

| # | Layer | Question | Mesa path (panfrost) | Vendor path (libmali) |
|---|---|---|---|---|
| 1 | silicon | is there a GPU, and which one | yes — Mali-G57 MC2, Valhall JM **[REF]** | same |
| 2 | kernel driver | is a driver bound to it | panfrost: **unmerged** | **KBase: present today** |
| 3 | DRM device | does a DRM card expose it | `card0` (KMS only) | not needed |
| 4 | render node | can an off-screen client open it | **no** — this is the wall | **not used by this path** |
| 5 | userspace driver | what talks to layer 2 | Mesa `panfrost_dri.so` | `libmali.so` (vendor) |
| 6 | EGL | does `eglGetDisplay` return a renderer | falls back to llvmpipe | **ARM's EGL 1.5, measured elsewhere** |
| 7 | rendering | do frames actually come out right | never tested | **300/300 frames pixel-exact** (reference, glibc) |

**Two corrections to phase 15, both from reading the reference projects
(`docs/REFERENCE-PROJECT-AUDIT.md`).**

First: the seven layers are not one chain. There are **two independent paths**,
and phase 15 described only the Mesa one — which is why it concluded that
acceleration was unreachable. The Mesa path needs a DRM render node. The vendor
path does not: `libmali` speaks KBase's private ioctl interface through
`/dev/mali0`, and both reference projects run a compositor on it. The wall on
layer 4 is a **Mesa** wall, not a GPU wall.

Second: the render node in the reference's result list is not a kernel fact.
Their EGL shim **returns the string** `/dev/dri/renderD128` when asked, and their
own notes say buffers are allocated by Mesa's `kms_swrast` under
`GBM_ALWAYS_SOFTWARE=1`. The rendering is Mali; the *allocation* is software;
and no render-capable DRM driver is involved. Upstream `mediatek-drm` declares
`DRIVER_MODESET | DRIVER_GEM | DRIVER_ATOMIC` with no `DRIVER_RENDER`, so on a
mainline-style kernel that node does not exist at all.

What neither correction establishes is that the vendor path works **here**: both
references are glibc, and this root filesystem is musl (§ "The musl question"
below, which phase 16 got wrong in our favour and which is now a measurement, not
an argument).

### Layer 2: why Valhall JM means Panfrost and never Panthor

The G57 here is **Valhall JM** (job manager), pre-CSF. Mesa's newer `panthor`
driver targets CSF-only hardware. A G57 cannot be driven by panthor, and
`panfrost` is the correct and only userland option — a point worth stating
because "use the newer driver" is a natural and wrong instinct.

**[SRC]** Mesa's own device tables; **[REF]** the GPU model is established by the
board, see `GPU-COMPATIBILITY.md` §2.

### Layer 4: why the ChromeOS kernel cannot get there

KBase is a vendor driver. It exposes `/dev/mali0`, a private ioctl interface that
only ARM's `libmali.so` speaks. Mesa speaks the **DRM render-node** interface
(`/dev/dri/renderD128` plus the panfrost ioctls). These are not two ways of
reaching the same API; they are two incompatible contracts. So for Mesa on
ChromeOS:

- `ls /dev/dri` shows `card0` — a KMS node for the display, no 3D;
- there is no node for Mesa to open, because `CONFIG_DRM_PANFROST` is not set;
- `eglinfo` therefore initialises on llvmpipe, and is **correct** to do so.

Phase 15 also said "no `renderD*` exists" as a flat statement. That is stronger
than the evidence: whether ChromeOS's out-of-tree `mediatek-drm` sets
`DRIVER_RENDER` (which would create a node that supports dumb buffers and
`PRIME` but **no 3D**) is not verifiable from this repository, and the ChromeOS
kernel source is not reachable from the build sandbox. It is a one-line check on
the machine, and `tarkin-gpu-mali probe` performs it and reports "absent" rather
than "missing" when it cannot tell.

`tarkin-gpu-check` prints the layers separately for this reason. If it ever
prints a panfrost renderer on a ChromeOS kernel, something has changed and the
output should be kept — it would be a genuinely new result.

### The musl question, in two halves — one settled, one not

**For Mesa, settled:** musl is not the cause. Mesa on musl is routine and Alpine
ships `mesa-panfrost` for aarch64. The Mesa blocker is the kernel interface, and
`tests/test-gpu.sh` enforces that the documentation keeps saying so.

**For the vendor DDK, not settled, and phase 16 overstated it.** `libmali.so` is
a glibc build. Both reference projects run it on glibc and had to work around one
glibc-specific problem (`GLIBC_ABI_DT_RELR`, §2.2 of the audit). That workaround
is a symbol-versioning fix and musl has no symbol versioning, so:

- the documented failure mode **cannot** be what goes wrong here;
- whether the library loads at all is a different question, and it has not been
  answered by anyone on musl;
- if it loads, `libc++` has to be the right one, and Alpine's is not Arch's.

So the vendor path is **untested on this root filesystem**, and "the blocker is
the kernel, not the C library" is true for Mesa and unknown for libmali. The
installer refuses to guess: it runs the probe and reports what happened. See
`docs/VENDOR-GPU.md`.

---

## 2. What was done in this phase, and what it is worth

| Change | What it buys |
|---|---|
| `tarkin-gpu-check` gained an **EGL layer** | the tool used to report "libEGL installed", which is a package fact. It now runs `eglinfo -B` and distinguishes a software renderer from a panfrost one, and still refuses to call a renderer a *render* |
| `hardware.json` `gpu` entry corrected | `would_need` names panfrost **and** a mainline kernel, rather than implying a userspace fix |
| `test-gpu.sh` gained a renderer test | pins the software/hardware distinction so it cannot silently merge |
| `docs/GRAPHICS-MATRIX.md` video row | not a GPU change, but the same class of claim — see the video page |

None of this accelerates anything. It makes the *diagnosis* correct and
repeatable, which is the only honest deliverable available without the hardware.

## 3. What would move the state forward

In dependency order, each strictly blocking the next:

1. **A mainline kernel that boots on this board.** Everything else is downstream
   of `docs/KERNEL-MAINLINE.md` and the display work; without KMS the machine
   does not reach a session to accelerate.
2. **`CONFIG_DRM_PANFROST=y` plus the MT8189 GPU binding.** The compatible lives
   in `kernel/mainline/patches/quigon/mainline-mt8189-gpu.patch`, next to the
   mfgcfg clock driver it depends on; `patches/gpu-mt8189-compatible.patch` is a
   one-hunk reference copy of the same change for reviewers, and applying both
   used to duplicate the hunk (`fetch-series.sh` now detects it). The node is
   written against panfrost's actual `mediatek_mt8370_data` contract, and
   `tests/test-gpu.sh` checks the four things that contract matches **by name**:

   | what panfrost asks for | what the DTS must say |
   |---|---|
   | one supply called `mali` | `mali-supply = <&...>` |
   | two power domains, matched by name | `power-domain-names = "core0", "core1"` |
   | AArch64-only page tables (a quirk, not a DT property) | nothing — it is in the platform data |
   | interrupt order | `interrupt-names = "job", "mmu", "gpu"` |

   Get any of the names wrong and panfrost either fails to probe or binds the
   wrong domains, and the symptom is "no render node" — indistinguishable from
   "panfrost is not in the kernel at all". That is why the test exists.

   It is still *not* proof of anything. The two open risks remain the MFG clock
   gate living inside the MFG power domain (reading it domain-off is an SError),
   and `vsram_proc1` being pinned at 900 mV.
3. **A read-back `GPU_ID`.** This is the single observation that would raise the
   verdict from B to A: `dmesg | grep panfrost` printing a G57 identity means the
   silicon answered. Nothing in this repository can produce that line.
4. **A render.** Only a correct frame — not a probe, not a renderer string —
   demonstrates layer 7. `glmark2-es2` or a single `kmscube` run with
   `MESA_LOADER_DRIVER_OVERRIDE=panfrost` would do it, and the artifacts must be
   kept because "it rendered" without a picture is a claim, not evidence.

Vulkan is out of scope for the same chain: `panvk` requires the render node too,
and on a Valhall JM part it is experimental enough that the matrix marks it
unavailable on both kernels.

## 4. For the physical tester

```sh
sudo tarkin-gpu-check                  # the layers, separately, with a verdict per layer
cat /sys/kernel/debug/dri/0/name       # which driver owns the card
ls -l /dev/dri/                        # is there a renderD* at all
dmesg | grep -i -e panfrost -e mali    # did anything bind, and did it print an ID
eglinfo -B                             # which renderer EGL actually initialises
```

Report the output of all five, plus `uname -r`. The interesting cases are:

- **a `renderD128` with no panfrost dmesg line** — Mesa will fail to open it;
- **a panfrost line without a `GPU_ID`** — the probe may be silently skipping;
- **an llvmpipe renderer** — expected everywhere today, and not a defect.

What would *not* be acceptable evidence: `glxinfo` reporting a Mesa version.
That is a library fact, not a rendering fact.

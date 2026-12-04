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

| # | Layer | Question | State on this project |
|---|---|---|---|
| 1 | silicon | is there a GPU, and which one | **yes** — Mali-G57 MC2, Valhall JM **[REF]** |
| 2 | kernel driver | is there a driver bound to it | ChromeOS: **KBase**, yes. Mainline: **panfrost, unmerged** |
| 3 | DRM device | does a DRM card expose it | ChromeOS: `card0` only (KMS). Mainline: **in progress** |
| 4 | render node | can an off-screen client open it | **no** on ChromeOS — this is the wall |
| 5 | Mesa driver | does Mesa load `panfrost_dri.so` | **no**, because layer 4 fails |
| 6 | EGL | does `eglGetDisplay` return a renderer | **no**, falls back to llvmpipe |
| 7 | rendering | do frames actually come out right | **never tested** |

Layers 5-7 are not "not yet done". They are **unreachable** while layer 4 fails,
and layer 4 is decided by layer 2, which is decided by the kernel choice. That
chain is the whole architecture of this limitation, and it is why the project
spends its effort on the kernel rather than on Mesa configuration files.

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
reaching the same API; they are two incompatible contracts. So on ChromeOS:

- `ls /dev/dri` shows `card0` — a KMS node for the display, no 3D;
- no `renderD*` exists, because `CONFIG_DRM_PANFROST` is not set;
- `eglinfo` therefore initialises on llvmpipe, and is **correct** to do so.

`tarkin-gpu-check` prints all three facts separately for this reason. If it ever
prints a panfrost renderer on a ChromeOS kernel, something has changed and the
output should be kept — it would be a genuinely new result.

### The musl question, settled

It is tempting to blame Alpine's musl libc for the graphics situation. It is not
the cause. A glibc-linked `libmali.so` is a real obstacle for the *vendor blob*
path, but Mesa on musl is routine and Alpine ships `mesa-panfrost` for armv7 and
aarch64. **The blocker is the kernel interface, not the C library**, and
`tests/test-gpu.sh` enforces that the documentation keeps saying so.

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

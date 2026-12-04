# Phase 19.1 — self-contained bootstrap, and an honest answer about desktops

Baseline: `1a880f9`. Commit: `db50ebf`. Branch:
`arena/928e7073-postmarketos-sur-google-tarkin`.

> **Historical document.** This records what was built and measured during phase
> 19.1, against commits `1a880f9`–`db50ebf`, and no CM1406 was available: every
> statement below is about code and source, never about a running machine. It is
> kept for the audit and the numbers. The current state of the project is the
> README.

Two questions, and the first had a clean answer while the second did not.

---

## 1. Is git still required?

**No.** `bash bootstrap.sh` is the whole VT2 step.

```
bash bootstrap.sh
```

It downloads the pinned commit's archive from `codeload.github.com` over HTTPS,
checks the archive is that commit, checks the installer's files are inside,
extracts to a temporary directory, runs the real installer, and removes the
temporary directory however it exits. `git` is never invoked.

| failure | what happens |
|---|---|
| no `curl` and no `wget` | refuses **before** starting; says where to get the archive in a browser and to use `--from` |
| download fails | names the URL, says nothing was extracted and nothing was run |
| archive is not the pinned commit | refuses; the top-level directory name is the evidence |
| archive is truncated or not a tarball | refuses; says the archive is broken |
| `--sha256` given and wrong | refuses and prints the hash it computed |
| archive is missing a required file | refuses and lists what is missing |
| installer itself fails | its own exit status is returned, with a line saying the installer's messages above say why |

Revision pinning is a commit hash, not a branch: `--revision main` is rejected
as malformed. SHA-256 pinning is available and **off by default**, because
GitHub regenerates tarball bytes; the real pin is the commit hash plus HTTPS.
This is stated in the script and in the guide rather than glossed over.

Verified on this machine, not just written:

- the full chain ran against the real pinned archive and reached the
  installer's own `--help`;
- `--revision deadbeef` and `--revision main` both failed cleanly, leaving no
  `/tmp/tarkin-bootstrap.*` behind (counted before and after: 0 and 0);
- a wrong sha256, a truncated archive and an incomplete archive each refused.

**One correction to phase 19:** `bootstrap.sh` used to run the repository's
root `install-usb.sh` forwarder. It now runs `install/install-usb.sh` directly,
with the extracted tree as the working directory — the same thing the forwarder
does, with one less process between a failure and the person reading it.

---

## 2. Which desktop can actually start?

**On the kernel this board currently runs: XFCE or Minimal X11. Not Plasma.
Not GNOME.** And "can start" is the strongest claim made here — see the caveat.

This was decided by reading the compositors' source, not by checking that the
packages exist.

### KWin 6 / Plasma — cannot start

`src/compositor.cpp`, `Compositor::createRenderer()` (branch `Plasma/6.8`): the
candidate loop has three cases. `OpenGLCompositing` calls
`attemptOpenGLCompositing()`, which is the only place `ItemRendererOpenGL` is
attached. `QPainterCompositing` is an **empty branch** that sets `stop = true`,
and so is `NoCompositing`. The XRender/CPU backend that Plasma 5 had is gone in
KWin 6. No EGL device means no renderer, which means no frame.

### Mutter / GNOME — cannot start

The native backend requires a `MetaGpuKms` and a GBM render device;
`meta-render-device-gbm.c` fails with *"Missing extension for GBM renderer:
EGL_KHR_platform_gbm"* when it is absent. Mesa's software path here is
llvmpipe, which does not expose that extension.

### Is there a software-rendering path to bolt on?

Checked rather than assumed: Alpine's `main/mesa` builds
`_gallium_drivers="r300,r600,radeonsi,nouveau,llvmpipe,virgl,zink"`. **llvmpipe
is present** — it serves EGL *clients* offscreen — but **`kms_swrast` is not**,
and `kms_swrast` is the only Mesa driver that pairs with a KMS device to give a
compositor a software renderer. The path does not exist on this distribution,
so it was not invented. The named blocking dependency is:
`kms_swrast` in Alpine's Mesa, plus a kernel that exposes what it needs.

### X11 — the one honest opening

Xorg draws through its own 2D path and does not need EGL to put windows on the
panel, so XFCE and the minimal X session are the two that can plausibly start
before a render node exists.

**The caveat, stated plainly:** this has not been seen working on a CM1406. The
reference project records XFCE with SDDM as experimental and says the greeter
has never been tried on this board (GDM goes black on first keypress there).
Green CI is not a frame on a panel. What is proven is that the code refuses
what cannot work and does not claim otherwise.

### What happens if the user picks Plasma or GNOME anyway

No silent substitution — the phase 19 rule holds:

1. the packages are installed, exactly as asked;
2. the session is **not** enabled, because it cannot present a frame;
3. `/etc/tarkin/desktop` records `SESSION_STARTS=0` with the reason;
4. `/var/lib/tarkin/desktop-cannot-start` holds the plain-language explanation
   and the two ways out;
5. the console owns the screen, with rescue shells on `Ctrl+Alt+F2..F6`;
6. `sudo tarkin-desktop --kde` later switches to it, without reinstalling
   anything, once a kernel with a render node boots.

`respawn_max` was `0` (unlimited in OpenRC) in `tarkin-dm` and `tarkin-x`: a
display manager that could not start would have restarted for ever. It is 5,
and both services check the capability before starting rather than after
failing. The same one question — `tarkin-render-check` — is asked by the
installer, the first boot, `tarkin-dm` and `tarkin-desktop`; when the checker
itself is missing, the callers apply the same rule inline instead of passing
silently, because a check that disappears with its tool reads like a green
light.

---

## 3. eMMC, re-audited against the six requirements

| requirement | where it is enforced | status |
|---|---|---|
| never target the running USB | `install/install-emmc.sh` target resolution + `tests/test-phase9-emmc.sh` | enforced, unit-tested |
| identify eMMC through verified device info | same, by `mmcblk` + model, never a fixed path | enforced |
| verify all boot payloads before writing | `tarkin_verify_kernel "$tmp_src"` runs before the `dd` (asserted by line order) | enforced |
| refuse if bootability is unvalidated | line 583–596: a bare arm64 `Image` is refused; only `futility vbutil_kernel` output is written | enforced |
| never modify firmware or the GBB | no `flashrom`, `cbfstool`, `gbb_utility`, no `crossystem` setter (asserted live, comments excluded) | enforced |
| never change boot flags automatically | needs an explicit typed confirmation; priority/tries bits are only re-armed after a verified write | enforced |

**eMMC support is still not claimed.** No CM1406 has booted from eMMC. The
installer is written, refuses the cases above, and is exercised on a host that
must decline to run — that is all.

---

## 4. Tests

`tests/test-phase19-1.sh` — **27 assertions**, all passing:

the bootstrap without git; a corrupt archive; a wrong revision; a wrong
sha256; a dead URL; a missing downloader; temporary-directory cleanup (counted);
an incomplete archive; the pinned revision is a commit; KWin and mutter have no
software path (both directions); the X11 desktops do; the reason names the real
blocker; no desktop is called "working"; a GL-only desktop gets packages but no
session; the user's choice survives; services cannot respawn for ever; the
display manager refuses the impossible; the first boot falls back once and
explains; the fallback is one-shot; the render check reports both outcomes;
`tarkin-desktop` refuses what cannot start; the eMMC installer refuses here; it
verifies before writing; it touches no firmware; the guide documents the
bootstrap.

Two existing tests were amended, neither to hide a failure:

- `test-phase19.sh`'s `tarkin-desktop` test now accepts "cannot start" as a
  refusal, because the capability check correctly runs **before** the
  missing-package check — a stronger refusal, not a weaker one;
- `test-structure.sh`'s suite-registration pattern allowed only `[a-z0-9-]` in
  suite names and would have declared `test-phase19-1.sh` missing; it now allows
  a dot.

Full run at `d4375d0`: **30 suites, 575 passed, 0 failed, 6 skipped** (~150 s).
The 6 skips are the tests that need a physical Chromebook or a socket only
present on the device; they are reported as skipped, never as passed.

CI on the final HEAD `79a66eb`: run **47385239553**, `conclusion: success`, all
three jobs. (Run 47380298950 for that commit was **cancelled** by the runner
mid-suite after ~25 minutes with no failing step; the workflow's own
`cancel-in-progress` group made the later re-run supersede it. The suite it was
running had just passed on `d4375d0`, whose tree differs only in this report, and
it passed again on the re-run. Recorded rather than quietly dropped.)

CI run **47379460744** — `conclusion: success` — on `d4375d0`, all three jobs:

| job | result |
|---|---|
| offline tests and static checks | success |
| rootfs (Alpine aarch64) | success |
| FIT and USB image | success |

The Alpine job matters more than usual this time: it is a real aarch64 Alpine,
so `bootstrap.sh`, `tarkin-render-check` and the modified OpenRC services were
checked by that platform's `/bin/sh` and `shellcheck`, not only by this host.
**Green CI still does not mean a stick booted.**

---

## 5. What is still unverified, and cannot be verified from here

- **No boot.** Nothing has booted from this USB stick on a CM1406.
- **No frame drawn.** Not one desktop has put a pixel on this board's panel.
- **XFCE's startability is an inference from X11's design**, not an observation.
- **No eMMC boot.** eMMC support remains unclaimed.
- **No GPU acceleration, no hardware video decode** — unchanged from phase 19.
- The six tester answers in `docs/PHASE-18-DEVICE-TEST.md` are still outstanding.

The physical tests that would turn any of these into facts, in the order that
would tell you most per unit of effort:

1. `bash bootstrap.sh` from VT2 on a real CM1406, with Wi-Fi on — does the
   one-command path work on the machine it is written for?
2. Boot the stick, choose **XFCE**, and report whether the greeter appears.
3. Boot the stick, choose **KDE Plasma**, and confirm the machine lands on the
   console with the explanation rather than looping.
4. `sudo tarkin-device-test gpu` and the phase 18 device-test questionnaire.

Phase 20 has not been started.

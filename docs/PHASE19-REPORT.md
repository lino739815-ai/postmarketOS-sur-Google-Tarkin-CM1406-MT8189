# Phase 19 — the one-command installer

> **Historical document.** This records what was built and measured during phase
> 19, against commits `3d1da18`–`ebcd311`, and the state of the physical test as
> it stood on 2026-11-29: **not started, because it needs the machine.** It is
> kept because the audit, the defects and the test numbers are worth reading, but
> it is **not** the current state of the project. The living document is
> [`PHASE-19-INSTALLATION-GUIDE.md`](PHASE-19-INSTALLATION-GUIDE.md) — the guide
> for the person doing the install.

**Objective reached, with one bound stated up front:** one command, one stick,
one person, no Linux PC — and **no claim that anything boots**, because nothing
in this phase has run on a CM1406.

---

## 1. The command

```
bash install-usb.sh
```

from the repository root, in ChromeOS VT2 as `chronos`. It lists the USB sticks
it can see, refuses the internal eMMC and the running disk, asks which one to
erase, asks which desktop, shows the choice with what it can render on this
kernel, takes the typed confirmation, and then installs.

It was not built from nothing: `install/install-usb.sh` (1582 lines) already did
the platform checks, the kernel recovery and repack, the rootfs, the flash and
the read-back verification, with 37 of its own tests. This phase added the
desktop step and put the eMMC installer on the stick.

## 2. Desktops

| Choice | Display manager | Session service | Renders on the ChromeOS kernel |
|---|---|---|---|
| KDE Plasma (default) | sddm | tarkin-dm | **no** — GL-only, no DRM render node |
| GNOME | gdm | tarkin-dm | **no** — same |
| XFCE | lightdm | tarkin-dm | software (xorg + pixman) |
| Minimal | none | tarkin-x | software (xorg + pixman), no greeter |

All 38 package names were checked against `alpinelinux/aports`: every one exists
in **community**, and all four desktop packages carry `arch="all !armhf"`, so
aarch64 builds are published. Versions at the time: plasma-desktop 6.8.4, sddm
0.21.0, gnome-shell 51.2, gdm 48.0, xfce4 4.20, lightdm 1.33.0.

The choice is installed, not written to a config file and ignored: one apk
transaction with that desktop's list, one service enabled, `/etc/tarkin/desktop`
written for the service to read, and `.xinitrc` written for Minimal. A desktop
whose packages fail is **never replaced** by another one — the console is enabled
and the summary says `NOT INSTALLED`.

**The honesty problem, and how it is handled.** The specification asks for a
default of KDE Plasma and also forbids claiming acceleration that is not there.
Both are satisfied by keeping them separate: Plasma is the default, and the same
screen that offers it says KDE and GNOME "need a DRM render node and there is
none right now … They will be installed if you choose them, and will show
nothing until a kernel with Panfrost boots." The user's selection is never
silently changed — that was explicit — so the choice is honoured and the
limitation is stated in the menu, in the install summary and again at the end.

## 3. Defects found in existing code

Three, all of which would have failed on the machine rather than here.

**The eMMC installer wrote the kernel before verifying it.** It copied the blob
to p1 and then checked the copy. A blob that failed verification had already
been written to the single partition that decides whether the machine boots, so
"nothing was changed" would have been false exactly when it mattered. The source
is now verified first: one dd, and a bad blob leaves the eMMC bootable as it was.
A test pins the order.

**The kernel verifier resolved its own path wrongly, and hid it.** `tarkin_verify_kernel`
computed `"$(dirname "${BASH_SOURCE[0]}")/vboot/vboot_kernel.py"` *inside the
function*, where `BASH_SOURCE[0]` is the caller's script. The path therefore
became `<caller>/vboot/…`, did not exist, and the function fell back to
`futility --verify` with return code 2 — "verified by futility only, the Phase 11
checks did not run". The fallback is honest, and that is why the bug survived:
the check still passed, just more weakly than the code claimed, and the sentence
saying so is easy to miss in a long log. Resolved at source time now, with the
fallback naming whether python was missing or the verifier was. A regression test
sources the library from an unrelated directory and fails if the path does not
resolve — verified by reverting the fix and watching it fail.

**"Minimal" had no way to start a session.** No `.xinitrc`, no vt, no account.
The installer now writes the `.xinitrc`, and `tarkin-x` runs `startx -- vt1` as
the desktop account and refuses, with a reason, when the file is missing.

## 4. CI

| Run | Result |
|---|---|
| `47366022272` | **cancelled** after 25 min, log unreachable |
| `47371856896` | **failure** in ~100 s — the two `unshare -r` tests |
| `47372934104` | **success** |

The first run was the interesting one. It did not fail; it hung, and the job
timeout killed it, which says nothing about which suite was stuck. Two real
defects were fixed on the assumption that either could have caused it:

- `run-all.sh` ran each suite inside `$(bash "$file")`, which blocks until the
  child's stdout closes — so one hung suite blocks the harness forever. Each
  suite now has a 600 s bound and exit 124/137 is reported as **HUNG**, naming
  the suite, in both output paths.
- the pty helper used by the menu tests read to EOF and then called
  `waitpid(pid, 0)`, which waits as long as the child lives. It now has a read
  budget, a non-blocking reap, and SIGKILL. Verified against a child that sleeps
  300 s: returns in 25 s.

I could not prove which one hung — the job log sits behind blob storage this
sandbox cannot reach — and both are worth fixing on their own terms. The second
run proves the bound works: it failed in ~100 s and the annotations named the two
tests. Those two ran the installer under `unshare -r`, which GitHub's runners
refuse. Rather than skip them, the installer gained `TARKIN_ASSUME_ROOT=1`,
which bypasses the root gate **and nothing else**; a test asserts the installer
still stops on this non-CM1406 host with the hook set, and that the hook appears
on exactly one line.

## 5. Tests

```
tests/run-all.sh        29 suites, 548 passed, 0 failed, 6 skipped
tests/test-phase19.sh   39 tests,  39 passed
tests/test-static-lint.sh  3 passes over 106 files, clean
```

The 39 phase 19 tests cover the four desktops, the default, invalid input, the
render-node distinction in both directions, the display-manager mapping, the
one-screen-owner rule, the package lists, the `.xinitrc`, `--resume` keeping its
choice, `--desktop` validation, the eMMC installer's presence and its refusals,
the verify-before-write order, the absence of hardcoded device paths, and the
guide's own honesty.

Two of them drive the real menu through a **pty**, because `choose_desktop`
deliberately returns the default when stdin is not a terminal — a pipe would
have tested the fallback and proved nothing about the menu.

The six skips are unchanged from phase 18: things this host or CI cannot do.

## 6. What is verified, and what is merely implemented

| | |
|---|---|
| **Implemented** | the desktop choice, the session services, the eMMC installer on the stick, the root hook |
| **Tested in CI** | argument parsing, refusals, package lists, session wiring, verify-before-write, the stick layout for `install-emmc.sh` |
| **Verified on a CM1406** | **nothing** |
| **Still unverified** | that a stick boots; that any desktop draws; that the firmware accepts the signature; that the eMMC install boots |

The last two need the machine and no amount of CI produces them.

## 7. Known blockers and risks

1. **`git` on ChromeOS.** The guide tells the user to clone the repository if it
   is not already on the machine. `git` is not always present on ChromeOS, and
   nothing here ships it. This is the one remaining manual dependency and it is
   stated in the guide rather than worked around.
2. **The kernel-signature trust question.** Unchanged from phase 12: the payload
   is signed with the developer keys on the machine, and whether *this*
   Chromebook's firmware accepts it cannot be checked from a terminal.
3. **Plasma and GNOME cannot draw on this kernel.** Not a bug to fix in this
   phase; it needs a kernel with Panfrost.
4. **The eMMC boot path is unproven.** The installer verifies everything it can
   from the running system and refuses without artefacts, but the boot itself is
   the open question.

## 8. Next action

Give the person holding the Chromebook
[`PHASE-19-INSTALLATION-GUIDE.md`](PHASE-19-INSTALLATION-GUIDE.md). Six answers
decide what follows: whether the installer ran to completion, which desktop was
chosen, whether step 4 found the stick, whether the write verified, whether the
stick booted, and whether the desktop appeared.

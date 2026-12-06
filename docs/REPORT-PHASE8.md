# Report — phase 8: W1 fixed, and the kernel set verified

> **Historical document.** This records what was decided and built during
> phase 8. It is kept because the reasoning and the measurements are still
> worth reading, but it is **not** the current state of the project and its
> instructions may no longer work. For the current documentation start at
> [../README.md](../README.md) and [INSTALL.md](INSTALL.md).


Date: 2026-11-29. Branch: `arena/928e7073-postmarketos-sur-google-Tarkin`.
Previous commit: `3db4251` (phase 7).

Phase 7 documented a defect and left it to a reviewable commit. This is that
commit: the kernel set now lands where the booted system reads it, and the
project can prove it did — offline, without hardware.

**Nothing was run on a Chromebook. No firmware, internal storage or USB device
was written.**

---

## A. The defect, restated in one line

The installer put the kernel set in `/usr/lib/modules` and
`/usr/lib/firmware/updates`. Linux 6.6's firmware loader searches
`/lib/firmware/...` only, Alpine's `modprobe` searches `/lib/modules` only, and
Alpine is not `/usr`-merged — so on the stick, neither directory was read.

## B. The fix

| Path | Change |
| --- | --- |
| `scripts/lib-modules.sh` | **new** — the single definition of both paths, plus the layout, identity and firmware-reference checks and the install function |
| `install/install-usb.sh` | copies through `tarkin_install_kernel_set`; firmware path via `$TARKIN_FIRMWARE_DIR` |
| `scripts/kernel-sync.sh` | `--update` uses the same function; `--verify` and the prune loop use the real path |
| `scripts/lib-kernel.sh` | no longer defines the paths itself; sources `lib-modules.sh` |
| `kernel/mainline/scripts/install-modules.sh` | experimental kernel's modules go to `/lib/modules/<release>` too |
| `scripts/check-usb.sh` | reports and verifies the real paths instead of a hard-coded `/usr/lib`-era `ls` |
| `scripts/validate/boot-architecture.sh` | `--image`, `--tools`, `--tree-modules` added; FIT check extended to image type, data presence and config completeness |
| `tests/lib-alpine-fixture.sh` | **new** — fixtures built from Alpine's real layout |
| `tests/test-phase8.sh` | **new** — 23 cases |
| `tests/test-kernel.sh`, `tests/test-network.sh`, `tests/test-hardware.sh` | fixtures and assertions corrected (they encoded the defect) |
| `docs/*.md` | every stale `/usr/lib` path corrected; the phase-7 documents annotated as fixed |

### B.1 One definition, not four

The paths are defined once, in `scripts/lib-modules.sh`:

```bash
TARKIN_MODULES_DIR="/lib/modules"
TARKIN_FIRMWARE_DIR="/lib/firmware/updates"
TARKIN_MODULES_WRONG_DIR="/usr/lib/modules"   # never written, only detected
```

`lib-kernel.sh` sources it rather than redefining it, and a test fails if a
second definition reappears. Four copies of a path is how the first one drifted.

### B.2 The install is verified while it runs

`tarkin_install_kernel_set <root> <release> <src-modules> <src-firmware>`:

1. refuses if `/lib` under the target does not resolve to a directory;
2. refuses if the source module tree is missing or holds no `*.ko`;
3. **refuses if any module's vermagic names another release** — this is the
   "ChromeOS modules mixed with another kernel" case, caught before the copy
   rather than after the boot;
4. removes any tree under `/usr/lib/modules` (the pre-phase-8 layout);
5. prunes other releases unless `TARKIN_INSTALL_KEEP_OLD=1` (the experimental
   mainline tree is kept on purpose);
6. copies modules to `/lib/modules/<release>` and firmware into
   `/lib/firmware/updates/`, writes `/etc/tarkin/kernel-release`.

## C. The verification, in three layers

`tarkin_verify_kernel_set <root> <release>` runs all three and is called by
`check-usb.sh` on any stick it did not build.

**1. Layout** (`tarkin_layout_report`) — is every file where the loaders look?
Distinguishes a real `/lib` (Alpine), a `/lib → usr/lib` symlink (usr-merged),
and a dangling link. Reports module trees, the recorded release against the
trees present, and the firmware directory.

**2. Identity** (`tarkin_module_ident_report`) — is it the right build?
`modules.dep` present and non-empty (i.e. `depmod` ran), `modules.alias` and
`modules.order` present, every `*.ko`'s **vermagic** names this exact release,
every `*.ko`'s **ELF machine** is `aarch64` (183), and every dependency in
`modules.dep` resolves inside the tree.

**3. Firmware references** (`tarkin_firmware_refs_report`) — does each module
find what it asks for? Every `firmware=` string in the module metadata is looked
up on the kernel's search paths in the kernel's own order:
`/lib/firmware/updates/<rel>`, `/lib/firmware/updates`, `/lib/firmware/<rel>`,
`/lib/firmware`. A file present only under `/usr/lib/firmware` is reported as
**not found**, which is the truth.

These are metadata checks, not load tests. They prove the set is consistent and
reachable; they do not prove a module loads on the silicon.

## D. FIT integration

`scripts/validate/boot-architecture.sh` enforces, from a FIT description:

| Check | Rule | Source |
| --- | --- | --- |
| kernel **and** fdt per configuration | a config lacking either is skipped by depthcharge | `src/boot/fit.c` |
| compression | `none`, `lzma`, `lz4` only — **gzip is invalid** | `src/boot/fit.c` |
| ramdisk | allowed, must be uncompressed | `src/boot/fit.c`, `dt_util.c` |
| empty `data` | rejected: a config naming an image it does not carry | implied by `debug_release()` |
| image type | `kernel`, `flat_dt`, `ramdisk` accepted and named | `src/boot/fit.c` |
| arm64 `Image` header | magic `ARM\x64` at 56, `text_offset` 0, `image_size` ≤ file size, flags `0x0a` | `arch/arm64/include/asm/image.h` |
| tooling | `lzma` needs `xz`, `lz4` needs `lz4`, `none` needs nothing | build-time fact |

The boots-on-this-board configuration is preserved unchanged: stock FIT body,
`--flags 0`, `noinitrd`, `root=PARTUUID=%U/PARTNROFF=1`, the same command line
in `scripts/lib-tarkin.sh:25`. Phase 8 changed **where the userspace payload
goes**, not how the kernel is booted.

## E. Tests

`bash tests/run-all.sh` → **16 suites, 222 tests, 0 failed** (199 before this phase).

Phase 8 adds one suite, `tests/test-phase8.sh`, 23 cases:

```
constants point at /lib (single definition)               ok
installer installs the kernel set under /lib              ok
kernel-sync installs under /lib                           ok
a correct Alpine tree passes every check                  ok
the installer function places files under /lib            ok
a /usr/lib-only payload is rejected                       ok
a stale /usr/lib tree is removed on install               ok
a kernel release without a tree is detected               ok
a foreign vermagic is detected                            ok
a wrong architecture is detected                          ok
the installer refuses a foreign vermagic                  ok
a missing dependency is detected                          ok
an empty module tree is detected                          ok
missing firmware is detected                              ok
firmware at /lib/firmware is accepted                     ok
firmware under /usr/lib is NOT found                      ok
a missing depmod index is detected                        ok
FIT: bad configs are rejected                             ok
kernel image: only an arm64 Image passes                  ok
FIT: the tool for the used compression must exist         ok
check-usb reports the real paths                          ok
no flash script was added                                 ok
lib-modules.sh is read-only for devices                   ok
```

### E.1 Fixtures come from Alpine, not from our code

`tests/lib-alpine-fixture.sh` builds `lib/`, `lib/firmware`, `lib/modules` as
**real directories** with a separate `usr/lib`, exactly as
`main/alpine-baselayout` 3.8.0 `package()` does. It also provides
`alpine_fixture_chromeos_source()`, which is the *other* layout — the host's
vendor firmware at `/lib/firmware/mediatek/...`, without `updates/`. Keeping the
two distinct is what caught a doubled `updates/updates/` directory during
development.

## F. Defects found while doing this — and how they were found

Recorded because each is a lesson about test design, not just a bug list.

| Defect | How it surfaced |
| --- | --- |
| **`local a=$1 b=$a` expands all words before assigning** — the firmware-reference check built its module path from empty variables and reported "no module tree" on every input | the new check failed on a tree that was obviously correct; `set -x` showed `moddir=/lib/modules/` |
| `modules.alias` was required to be **non-empty** — it is legitimately empty when no module declares an alias | the correct fixture failed |
| the fixture wrote firmware as **zero-byte files**, and the check used `-s` | the correct fixture failed, twice: first on the alias rule, then on this |
| a test asserted the **failure** case with the success branch (`||`), so it passed when the check did *not* fire | the "firmware under /usr/lib" case passed while the check was silently broken |
| the synthetic arm64 `Image` was 28 bytes short of its own declared `image_size` | the image check correctly refused it |
| the fixture put the firmware under `updates/`, so copying `lib/firmware/.` produced `updates/updates/` | the install test's assertion on `/lib/firmware/updates/mediatek/...` failed |

Every one of these was caught by running the tests against a fixture built from
the external layout. None would have been caught by a fixture copied from the
implementation — which is precisely the phase-7 finding this phase exists to
answer.

## G. What is still not claimed

* **No hardware test.** Nothing here says a postmarketOS userspace runs on a
  CM1406. The boot chain is the reference project's proven one; the userspace on
  it remains unproven until phase 9.
* **No module load test.** The checks read metadata (vermagic, ELF machine,
  `modules.dep`, `firmware=`). Whether a module loads on this silicon is a
  hardware result.
* **No claim about LoadPin.** It is dropped from the command line by
  `lsm=capability,landlock,yama,bpf`; the effect is unverified, and
  `cat /sys/kernel/security/lsm` on a booted stick is the check.
* **No flash or install script.** `install/install-usb.sh` already existed and
  is now correct; no new script writes to a device. A test fails if one appears.
* **Architecture B remains unbootable**, unchanged from phase 7.

## H. What phase 9 needs

The path contract is now provable offline. What remains needs the board:

1. On the stick after install, **before booting**:
   `sudo bash scripts/check-usb.sh /dev/sdX` — the "Kernel set" section must
   print `ok` on every line, or the stick is not worth booting.
2. After boot: `cat /sys/kernel/security/lsm`, then
   `modprobe mt7925e` and `dmesg | grep -i firmware`, which is the only way to
   turn "the firmware is on the search path" into "the firmware loaded".
3. `depmod -n` is **not** a substitute for the checks above: it validates the
   tree, not the releases a running kernel will accept.

No byte was written to a Chromebook in the making of this document.

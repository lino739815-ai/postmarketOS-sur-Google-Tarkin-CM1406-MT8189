# Phase 12 — the installation runs on the Chromebook

> **Historical document.** This records what was decided and built during one
> phase of the project. It is kept because the reasoning and the measurements
> are still worth reading, but it is **not** the current state of the project
> and its instructions may no longer work. For the current documentation start
> at [../README.md](../README.md) and [INSTALL.md](INSTALL.md).

The procedure is stated for the user, in French, in
[INSTALLATION-SANS-PC.md](INSTALLATION-SANS-PC.md). This document is the
technical companion: what each script guarantees, what it refuses, and what has
to be true on the machine.

---

## 1. The chain, end to end

```
VT2 (root)
 │
 ├─ scripts/preflight-tarkin.sh           board, tools, keys, partition, dry repack
 ├─ scripts/chromeos/extract-kernel.sh    reads the running kernel partition
 │     └─ lib-kernel-recovery.sh          which partition, which keys, is it the FIT
 │           └─ chromeos/inspect-fit.sh   the DTB and the five overlays are really there
 │                 └─ chromeos/fdt.awk    FIT walker, no python3
 ├─ scripts/chromeos/repack-kernel.sh     repack, sign, verify, read back
 ├─ install/install-usb.sh                GPT, p1, rootfs, modules, firmware, verify
 └─ scripts/check-usb.sh                  diagnose a stick that did not boot
```

Every step that touches the kernel goes through
`scripts/lib-kernel-recovery.sh`. Before phase 12 the repack was written out in
four scripts, in four subtly different forms; the tests now assert that no
script signs a kernel on its own.

---

## 2. What each refusal means

The value of the on-device path is not that it succeeds — it is that when it
cannot, it says which file is missing and why nothing can substitute for it.

| Refusal | Where | Why it cannot be worked around |
| --- | --- | --- |
| not `google,tarkin` | `tarkin_board_is_tarkin` | a different board has a different DTB inside the stock blob; the blob would boot without a display |
| root not on p3/p5 | `tarkin_kernel_partition_for_root` | the pairing root→kernel is a firmware convention; guessing would read an unrelated partition |
| p2 is not a kernel partition | `tarkin_stock_kernel_partition` (`cgpt -t`) | the number was derived, the type confirms it; on this machine p1 is the stateful partition |
| a devkey is missing | `tarkin_signing_keys_problem` | an unsigned or self-signed blob is rejected by the firmware before it looks at the kernel; a project that signs anyway produces a stick that looks finished and hangs |
| `futility`/`cgpt` missing | `tarkin_vboot_tool_problem` | there is no pure-shell vboot signer; the honest answer is to stop |
| the body is not the Tarkin FIT | `inspect-fit.sh` | `--oldblob` copies the body; it cannot add a DTB that is not there |
| one overlay is absent | `inspect-fit.sh` | same: the overlay is inside the body |
| the cmdline has no `init=` | `tarkin_cmdline_problem` | the kernel would run ChromeOS' upstart and never reach a shell |
| `PARTNROFF` without `PARTUUID` | `tarkin_cmdline_problem` | PARTNROFF is a suffix of the root= value, not a token |
| the read-back differs | `repack-kernel.sh`, `install-usb.sh` | a good hash on a file is not a good hash on the stick |
| the cmdline did not land | `repack-kernel.sh` | futility can succeed and write the old config; only reading it back catches that |
| a devkey or a tool is missing *at extraction time* | `extract-kernel.sh` exits 2 | reading is not signing: the bytes and the recovery copy are still written and verified, because they exist nowhere else. Exit 1 means "could not even find the source", exit 2 means "read, but not signable here" |
| modules for another kernel | `check-usb.sh` | the blob is the running kernel; its vermagic is fixed |
| the target is internal | `install-usb.sh`, `lib-chromeos.sh` | the whole point is that ChromeOS is not touched |

---

### Exit codes of `extract-kernel.sh`

| Code | Meaning | What is on disk |
| --- | --- | --- |
| 0 | read, body is the Tarkin FIT, signable here | `stock.bin`, report, `RECOVERY.txt` |
| 1 | could not find or read the source (board, tools, root partition) | nothing |
| 2 | read and saved, but this machine cannot sign | `stock.bin` + report, verified against the source |

`stock.bin` is the unmodified partition. It is the only artefact in the whole
procedure that exists nowhere else, which is why it is taken before anything is
decided about signing.

---

## 3. What the scripts never do

Stated here because it is what the tests check:

* no write to a ChromeOS partition — the only device operation on the source is
  `dd if=<partition> of=<file>`;
* no `flashrom`, no GBB edit, no write-protect change, no `crossystem`
  assignment in any script that runs automatically;
* no `--allow-unsigned` anywhere in the on-device path;
* no unsigned fallback: if the keys are absent the run stops;
* no claim that a signature verified unless a verifier ran and said so — and
  when only `futility` was available, the report says `futility only`.

The last one matters because **ChromeOS on this board has no `python3`**
(reference `notes/tarkin-findings.md`, "ChromeOS tools present: … Absent:
python3"). So on the real machine the Phase 11 verifier cannot run, and
`tarkin_verify_kernel` falls back to `futility vbutil_kernel --verify` and
records that in `recovery.txt` / `repack-report.txt`. The FIT and DTB checks
still run in full, because they are shell and awk.

### The tools are busybox tools, and that is tested

"Shell and awk" is only reassuring if the shell and awk behave the same way
there. They do not always: **busybox `grep` has no `-b`**, and `inspect-fit.sh`
located the FIT with `grep -abo`. GNU grep accepts it and reports byte offsets;
busybox grep prints `unrecognized option: b` and exits 1. The result was that on
a real Chromebook the search found nothing, and a genuine kernel partition was
reported as `No FIT found in this blob` — a correct-looking, completely wrong
diagnosis.

This was found by running the script with a PATH containing busybox applets
only, not by reading it. The offset now comes from `od -An -v -tx1` and an awk
scan, which is POSIX, identical in busybox, and needs no binary-safe grep.
`tests/test-phase12-recovery.sh` ("the on-device scripts run on busybox tools
only") runs `inspect-fit.sh` that way and fails if the FIT is not found with all
five overlays.

Nothing on the on-device path requires `python3`, `git`, `dtc`, `mkimage`,
`losetup` or `readlink -f`. `python3`, when present, is used only to run the
optional Phase 11 verifier.

The check is not a grep for tool names, because the failure was not a missing
program: it was a flag busybox happens not to have. `inspect-fit.sh` is run
twice — once with the host's GNU tools, once with a PATH made of busybox
applets — and the two outputs must be identical. They are, byte for byte.

### rc_fail, and why a refusal can vanish

`scripts/lib-kernel-recovery.sh` refuses with `rc_fail "reason"`. The pattern in
every function is `[[ -s "$x" ]] || rc_fail "..."`, and most of these functions
end with `return 0`. When `rc_fail` only set `RC_MSG` and returned 1, the 1 was
the exit status of the `[[ ]]` short-circuit, and the trailing `return 0`
overwrote it. The message was printed and the blocker was ignored:
`tarkin_board_is_tarkin` announced *"this is not a google,tarkin board"* and
returned success.

There is a second half to the same trap. Even with `rc_fail` returning 1, a
caller reading it through command substitution —

```sh
p="$(tarkin_stock_kernel_partition)"
```

— runs the function in a subshell, where `RC_MSG` is set and then discarded with
the subshell. The result was `[-] cannot repack: ` with an empty reason, at
exactly the moment the reason mattered.

Both are fixed: `rc_fail` is always paired with an explicit `return 1` inside
its `{ ... }` block, and it also writes the message to a file that a subshell
cannot discard. `rc_last` reads it back. The bug was found by a test that
asserted the refusal — after the test harness itself was repaired, which is the
part worth remembering.

---

## 4. Verification, and what it is worth

`tarkin_verify_kernel` returns:

* `0` — the Phase 11 verifier accepted the blob: keyblock internal SHA-512,
  preamble and body signatures, preamble flags 0, an arm64 Image or a FIT,
  a command line with a root and an init;
* `2` — only `futility` accepted it, and the caller was told which checks did
  not run;
* `1` — refused, with the failing check in `RC_MSG`.

What none of these can check, on or off the device: whether the GBB root key in
**this** Chromebook **trusts** the subkey that signed the blob. That is a
property of the machine, and it **cannot be checked here**. Every check can
pass and the firmware can still refuse. See `docs/PHASE11-VBOOT.md` §5.

So the claim this project makes about a blob is exactly this: *it is
well formed, it was signed with the keys found on this machine, and its body is
the Tarkin FIT*. It is **not** "the firmware will accept it". Those are two
different statements, and only the first one can be made from a terminal.

---

## 5. The tests

`tests/test-phase12-recovery.sh` — 33 tests, run by `tests/run-all.sh`.

The mock Chromebook is `tests/tools/mockchrome/` (`rootdev`, `cgpt`, and a
`futility` whose behaviour is recorded so a test can assert flags, keys and
command line). A second, *real* futility built on the Phase 11 signer
(`write_real_futility`) is used for the happy path, so the verifier has a
genuinely signed partition to check and the test is not testing a mock's
opinion of itself.

Fixtures: `tests/tools/make-fit.py` writes real FDT binaries;
`tests/tools/make-signed-kernel.py` writes a genuinely vboot-signed partition
whose body is the Tarkin FIT, with a throwaway RSA key.

Nothing in this suite claims a boot. There is no test named "it boots", and
there will not be one until a terminal appears on a physical CM1406.

The eMMC path stays where it was: `install/install-emmc.sh`, manual, with
`--dry-run`, an explicit target, a typed confirmation phrase, and no caller.
Phase 12 only moved its kernel verification onto the shared function, and
`tests/test-phase9-emmc.sh` still asserts that nobody invokes it and that no CI
workflow runs it.

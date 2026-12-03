# Contributing

The most valuable contribution to this project right now is **physical test
results from an ASUS CM1406**, because that is the one thing the project cannot
produce on its own. Code contributions are welcome too. Both have rules, and
the rules exist because breaking them has already caused real problems here.

## Reporting a test result

You need a CM1406. Nothing else is a substitute.

1. Read [`docs/HARDWARE_TESTING.md`](docs/HARDWARE_TESTING.md).
2. Collect the evidence:

   ```sh
   sudo tests/test-hardware.sh --report /tmp/hw.json
   sudo tarkin-diag > /tmp/diag.txt
   cat /etc/tarkin/version
   ```

3. Open an issue with those two files attached and the stick's version.

State what you observed, not what you expected. "The panel stayed black after
the firmware logo, `tarkin-diag` shows no `/dev/dri`" is useful. "It doesn't
work" is not. **Do not paste your Wi-Fi passphrase**; it is not in `tarkin-diag`,
and it must not be added to it.

## Reporting a bug

Include `tarkin-diag` output, the exact command you ran, and what happened
instead. If the failure is in the installer, also include the full terminal
output: the installer prints the reason for every refusal, and that reason is
usually the answer.

## Coding rules

These are enforced by the test suite, so a change that breaks them will fail CI
rather than being caught by a reviewer later.

**Shell**

- `#!/bin/bash` scripts may use bash features. `#!/bin/sh` scripts are POSIX:
  they run under busybox `ash` on the stick, so no arrays, no `[[ ]]`, no
  `local`, and no `echo -n` (use `printf '%s'`).
- Every script must pass `shellcheck -S error` at minimum. The repository
  currently has **no findings at warning level** either; keep it that way.
- Anything that creates a temporary file or directory sets a `trap` that removes
  it, and the trap covers `INT TERM HUP`, not just `EXIT`. A CI timeout is a
  signal.
- Use `mktemp`, never a fixed path in `/tmp`, and never a timestamp that is only
  unique to the second.
- Test helpers must give each test its own output directory. Two tests sharing
  one is how a leftover file silently answers for the test that follows.

**ChromeOS constraints**

The on-device scripts run in ChromeOS VT2, which is a minimal environment:

- **No `python3`.** Shell and `awk` only for anything that must run there.
  Python is allowed in test fixtures and build tooling, and the scripts must
  detect its absence and say so rather than fail obscurely.
- **No GNU-only utilities.** No `sed -i`, no `grep -P`, no `readlink -f` where
  busybox lacks it, no `find -printf`.
- The tools that *are* guaranteed are listed in `TARKIN_PF_COMMANDS` in
  [`scripts/lib-preflight.sh`](scripts/lib-preflight.sh). Add to that list
  rather than assuming a tool exists.

**Safety, non-negotiable**

- The internal eMMC must never be selectable as the USB installer's target. The
  refusal is three independent checks (name, bus, running disk) and none of them
  may be relaxed.
- Nothing destructive may happen without an explicit confirmation that names the
  device.
- No test may touch a real block device, and no CI job may run the eMMC
  installer.
- No key material may be committed. The vboot signing keys live in ChromeOS and
  are used there; this repository contains none.
- Do not weaken a refusal to make a workflow more convenient. If a refusal is
  wrong, the fix is a narrower refusal with a test that shows why.

**Claims**

- Never promote a feature's state without evidence. The six states are defined
  at the top of [`rootfs/usr/share/tarkin/hardware.json`](rootfs/usr/share/tarkin/hardware.json),
  and `tests/test-hardware-matrix.sh` fails if a state is claimed while an
  earlier one is still null, or if "functional" is claimed without a hardware
  result.
- "Compiled" and "integrated" are not "works". CI cannot prove anything about
  the hardware, and no CI result may be presented as if it did.
- If you cannot verify something, write down what would verify it. `[OPEN]` with
  a procedure is worth more than a confident sentence.

## Making a change

```sh
bash tests/run-all.sh          # the offline suite: no hardware, no root, no network
```

Every suite must pass, and a new behaviour needs a test that **fails when the
fix is removed**. Verify that by reverting your fix and watching the test go red.
A test that cannot fail is worse than no test, because it reports success.

If your change touches a hardware claim, update
`rootfs/usr/share/tarkin/hardware.json` **and** the matching row in
[`docs/HARDWARE-AUDIT.md`](docs/HARDWARE-AUDIT.md); the consistency test checks
that the two agree.

Commit messages here say *what was wrong* and *why the fix is right*, not just
what file changed. Quote the observed behaviour when it is surprising.

## What CI does and does not do

CI runs the offline suite, shellcheck, a build of the rootfs and of a USB image
from fixtures, and a check that no secret is committed. It never touches a block
device and never runs the hardware suite.

**CI passing means the repository is consistent. It does not mean the port
works.** Boot is verified only by a person with the machine.

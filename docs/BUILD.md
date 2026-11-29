# Building and checking this project

Nothing here builds a kernel. "Building" means: checking the tree, packaging the
stick payload, and optionally preparing the release tarball. The real artifact —
the bootable stick — is produced **on the Chromebook**, by `install.sh`, because
that is the only place where the signed ChromeOS kernel and its modules exist.

## Requirements

| Task | Where | Needs |
|---|---|---|
| test the tree | any Linux | `bash`, `sh`, coreutils, optionally `shellcheck` |
| build the payload tarball | any Linux | `tar`, `gzip` |
| checked package names | any Linux with network | `curl` (GitHub API, aports tree) |
| make the stick | the CM1406 in ChromeOS Developer Mode | `cgpt`, `futility`, `bsdtar`, `mkfs.ext4`, `chroot`, `curl` |
| install packages on the stick | the same shell, with internet | apk repositories |

## Commands

```sh
# 1. offline checks: syntax, structure, consistency, manifest
./build.sh --check

# 2. the same, plus the test suite
./build.sh --test

# 3. package names against the real Alpine/postmarketOS trees (network)
./build.sh --check-packages

# 4. payload tarball for copying to the Chromebook (no root needed)
./build.sh --release
#   → dist/postmarketOS-CM1406-<version>.tar.gz
#   → dist/postmarketOS-CM1406-<version>.tar.gz.sha256
```

`build.sh` never needs root and never touches a disk device.

## What the checks cover

| Check | Script | Fails when |
|---|---|---|
| shell syntax of every script | `tests/test-structure.sh` | a script does not parse |
| permissions, shebangs, no CRLF, no systemd units | `tests/test-structure.sh` | a tool is not executable, an OpenRC service is malformed |
| boot constants (GUID, partition offsets, cmdline) | `tests/test-structure.sh` + `tests/test-boot.sh` | an offset changed without the others |
| package lists | `tests/test-packages.sh` + `tests/check-packages.sh` | a name does not exist, a list is empty, a kernel package is pulled in |
| rootfs tree | `tests/test-rootfs.sh` | a service references a missing tool, a config file is missing |
| GPT layout maths | `tests/test-boot.sh` | the layout does not fit a 4 GiB stick |
| audited script inventory (no internal disk writes, `--dry-run` idempotent) | `tests/test-scripts.sh` | a script could touch `mmcblk`/`nvme` |
| graphics: no acceleration claim, ladder intact | `tests/test-gpu.sh` | a doc or script promises a GPU it cannot have |
| audio: card name, UCM syntax, jack protocol | `tests/test-audio.sh` | the profile and the tools disagree |
| network: one stack only, hashed PSK, firmware paths | `tests/test-network.sh` | both stacks enabled, or a plaintext passphrase |
| kernel: manifest determinism, file-change detection | `tests/test-kernel.sh` | a manifest is not reproducible, or an internal disk is touched |
| installer phases: `@TARKIN_USER@`, new flags | `tests/test-install-phases.sh` | a placeholder is left behind, an option is unvalidated |

`tests/run-all.sh` runs all ten suites (124 tests). `tests/test-structure.sh`
fails if a `tests/test-*.sh` exists that is not registered there, so a new suite
cannot be written and forgotten.

### Software tests vs physical tests

`tests/test-hardware.sh` is **not** part of the default run and is **not** a test
with a mock: it reads `/proc/device-tree/compatible`, and exits **77** (skip) when
the board is not a `google,tarkin` or when it is not root. `run-all.sh` treats 77
as a skip and prints "nothing was tested". There is no `--force`, by design:

```sh
sudo bash tests/test-hardware.sh --list
sudo bash tests/test-hardware.sh --report /tmp/hw.json
```

## Reproducibility

- The Alpine minirootfs is pinned by SHA256 at download time, and the exact URL
  used is stored in the installer state (`ROOTFS_URL`), so a rebuild uses the same
  base unless you delete it.
- Package versions are **not** pinned: the stick follows `latest-stable` and
  pmaports `master`. A dated, reproducible system would need a local package
  repository snapshot; that is out of scope and is stated here rather than
  pretended.
- The kernel is whatever ChromeOS currently runs (`uname -r`), recorded in
  `/etc/tarkin/kernel-release` on the stick. What travels with it (modules,
  firmware, FIT image) is made reproducible by `scripts/kernel-sync.sh`, which
  writes `/etc/tarkin/kernel-manifest` — a sorted `<sha256> <size> <path>` list
  that can be verified with `--verify` on another machine. See `docs/KERNEL.md`.

## Making a release

```sh
./build.sh --test && ./build.sh --release
```

The tarball excludes `.git`, `dist/`, images and logs. On the Chromebook:

```sh
cd ~/Downloads && tar xzf postmarketOS-CM1406-*.tar.gz
cd postmarketOS-CM1406-* && sudo bash install.sh
```

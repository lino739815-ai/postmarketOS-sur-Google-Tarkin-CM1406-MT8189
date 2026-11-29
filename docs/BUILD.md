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

## Reproducibility

- The Alpine minirootfs is pinned by SHA256 at download time, and the exact URL
  used is stored in the installer state (`ROOTFS_URL`), so a rebuild uses the same
  base unless you delete it.
- Package versions are **not** pinned: the stick follows `latest-stable` and
  pmaports `master`. A dated, reproducible system would need a local package
  repository snapshot; that is out of scope and is stated here rather than
  pretended.
- The kernel is whatever ChromeOS currently runs (`uname -r`), recorded in
  `/etc/tarkin/kernel-release` on the stick.

## Making a release

```sh
./build.sh --test && ./build.sh --release
```

The tarball excludes `.git`, `dist/`, images and logs. On the Chromebook:

```sh
cd ~/Downloads && tar xzf postmarketOS-CM1406-*.tar.gz
cd postmarketOS-CM1406-* && sudo bash install.sh
```

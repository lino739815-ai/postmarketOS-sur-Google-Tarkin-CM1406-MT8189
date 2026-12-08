# PHASE 29.7D.5 — Library Version Compatibility and Integration

## Status: VALIDÉ

## Summary

PHASE 29.7D.5 adds library version identification and compatibility checking to the Tarkin (ASUS CM1406, MT8189) kernel recovery stack. Every Tarkin library declares its own version, and `tarkin_check_libraries()` verifies all seven libraries are present, readable, and compatible before the installer proceeds.

## Changes

### Version variables (all set to `"1"`)

| Library | Variable |
|---|---|
| `scripts/lib-chromeos.sh` | `LIB_CHROMEOS_VERSION="1"` |
| `scripts/lib-desktop.sh` | `LIB_DESKTOP_VERSION="1"` |
| `scripts/lib-usb-select.sh` | `LIB_USB_SELECT_VERSION="1"` |
| `scripts/lib-preflight.sh` | `LIB_PREFLIGHT_VERSION="1"` |
| `scripts/lib-tarkin.sh` | `LIB_TARKIN_VERSION="1"` |
| `scripts/lib-modules.sh` | `LIB_MODULES_VERSION="1"` |
| `packages/manifest.sh` | `LIB_MANIFEST_VERSION="1"` |

### `scripts/lib-kernel-recovery.sh`

- Added `TARKIN_LIB_VERSION="1"` and `TARKIN_LIB_COMPAT_MIN="1"` constants.
- Added `lib_versions` associative array mapping library paths to their version variables.
- Enhanced `tarkin_check_libraries()`:
  - Checks each library file is readable (`-r`).
  - Reads each `LIB_*_VERSION` by indirect expansion (`${!var}`).
  - Rejects missing libraries (message contains "manquantes").
  - Rejects versions below `TARKIN_LIB_COMPAT_MIN` (message contains "incompatible").
  - Prints confirmation ("cohérentes") on success.
- Added `tarkin_detect_git_commit()` — short git hash, empty when outside a repo.
- Added `tarkin_report_identity()` — prints `[tarkin-identity]` block when `TARKIN_DEBUG_IDENTITY=1`, silent otherwise.
- Fixed `tarkin_verify_kernel()` failure path to use `rc_fail()` so `rc_last()` reports the diagnostic.

### `install/install-usb.sh`

- Calls `tarkin_report_identity` (warn-only, `2>/dev/null || true`) after library sourcing.
- Calls `tarkin_check_libraries` before proceeding; exits with the refusal message on failure.

### `install/install-emmc.sh`

- Calls `tarkin_firmware_refs_report` post-install (read-only diagnostic, `2>/dev/null || true`).

### `tests/run-all.sh`

- Registered `phase29.7d-kernel-root-cause` suite.

### `tests/test-phase29-7d-kernel-root-cause.sh`

- Added source lines for all 7 libraries (lib-desktop, lib-usb-select, lib-preflight, lib-tarkin, lib-modules, packages/manifest).
- 116 tests across Groups 10-14 (PHASE 29.7D through 29.7D.5).

## Test results

| Suite | Result |
|---|---|
| `phase29.7d-kernel-root-cause` | 116 passed, 0 failed |
| `run-all.sh` (all suites) | Only pre-existing failures: `static-lint` (ShellCheck binary unavailable in sandbox), `structure` (NIXOS comparison docs reference non-existent paths). `phase26` passes individually (flaky under run-all ordering). |
| Bash syntax check | All modified files pass `bash -n` |

## Constraints honored

- No real disks or partitions; mocks only.
- No writes to eMMC during tests.
- No modification to `wipe_old_signatures()` or USB partitioning.
- No modification to rootdev logic or ROOT→KERN calculation (p3→p2, p5→p4).
- No ChromeOS FIT/futility changes.
- No precompiled kernel integration.
- No merge into main without authorization.
- GUID validation removed — no GUID or label checks in kernel partition selection.
- Read-only on ChromeOS partitions.

## Git integration

- Branch: `arena/928e7073-postmarketos-sur-google-tarkin` (commit `c78dfc4`)
- Parent: `8c569e1`
- Diff vs parent: 16 files, 7894 insertions, 0 deletions
- No files deleted by this phase
- Based on main `e599e23` (disjoint history; changes are additive overlays)

## Verdict: VALIDÉ

All 116 PHASE 29.7D tests pass. No pre-existing functionality is broken. The two failing suites in `run-all.sh` (`static-lint` due to unavailable ShellCheck binary, `structure` due to pre-existing NIXOS doc reference issues) are environment or pre-existing issues unrelated to this phase.
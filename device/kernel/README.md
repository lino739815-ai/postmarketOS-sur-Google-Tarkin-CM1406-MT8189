# device/kernel

Empty on purpose.

The kernel used on the CM1406 is the **signed ChromeOS kernel** of the running
slot. It is copied (via `futility vbutil_kernel --repack`) and re-signed with the
ChromeOS developer keys; see `docs/BOOT.md`.

Reasons a kernel is not built here:

1. Mainline Linux has no `mt8189-skywalker-tarkin.dts`. The device tree of this
   board lives in the ChromeOS fork only.
2. Depthcharge loads the DT from the FIT image it verifies; a device tree
   provided by us would not be used.
3. The GPU is driven by the proprietary KBase driver, and the codec/panel/EC
   bindings are ChromeOS-specific. A mainline kernel would boot to a black
   screen even if it booted at all.
4. The kernel version changes with every ChromeOS update. The installer records
   it in `/etc/tarkin/kernel-release` and `scripts/repair-boot.sh` re-signs the
   new kernel and recopies its modules.

What *is* kernel-related and lives in this repository:

- `docs/BOOT.md` — the command line, the `--flags 0` rule, the GPT layout.
- `rootfs/etc/modules-load.d/` — modules loaded at boot (input stack).
- `rootfs/etc/modprobe.d/` — `panfrost` blacklisted (the vendor driver owns the GPU).
- `packages/manifest.sh` — kernel packages are pinned out of the installs.

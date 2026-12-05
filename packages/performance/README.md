# packages/performance/ — ARM64 performance tuning for the CM1406 (MT8189)

This directory holds the performance tuning that this project ships into the
rootfs: compressed RAM (zRAM), VM tuning, CPU governor selection and I/O
scheduler choice for flash storage.

## What is tuned

| Area | Setting | Reason |
|------|---------|--------|
| Compressed RAM | zRAM `zram0`, 2048 MiB, zstd, priority 100 | 8 GB LPDDR5X + flash rootfs: swapping to compressed RAM is faster than to flash and saves flash write cycles. zstd decompresses fast on Cortex-A78/A55. |
| VM swappiness | 100 | With zRAM, swapping to RAM is cheap; prefer it over flash. |
| vfs_cache_pressure | 200 | Reclaim page cache more aggressively so applications keep their memory. |
| dirty_ratio / dirty_background_ratio | 40 / 10 | Modest dirty thresholds avoid writeback storms on slow flash. |
| CPU governor | schedutil (via cpufreq) | schedutil tracks the hardware DVFS engine on MediaTek SoCs better than ondemand/conservative. |
| I/O scheduler | mq-deadline (flash devices) | mq-deadline suits flash: no seek penalty, predictable latencies, no cfq grouping overhead. |

## What is deliberately NOT tuned

- **No CPU frequency floors/ceilings.** The MT8189 frequency table comes out of
  the SoC's LUT registers via mediatek-cpufreq-hw; inventing limits risks a
  board that cannot boost the A78 cluster or cannot idle the A55 cluster.
- **No power-profiles-daemon / tlp / tuned / thermald.** Each would own cpufreq
  or thermal policy and fight the kernel's LVTS + mediatek-cpufreq-hw stack that
  this project already enables (kernel fragment, docs/POWER.md).
- **No zswap.** zswap needs a backing swap device; there is no internal storage
  (mmc1 is disabled in the device tree). zRAM is both device and compression.
- **No userspace OOM daemon.** The kernel OOM killer is the only policy.

## Files

- `packages/` — package names (zram-init).
- `rootfs/etc/sysctl.d/99-tarkin-performance.conf` — VM tuning.
- `rootfs/etc/conf.d/tarkin-zram` — zRAM device parameters.
- `rootfs/etc/init.d/tarkin-zram` — OpenRC service: create and activate zram0.
- `rootfs/usr/local/bin/tarkin-performance-doctor` — read-only performance diagnosis.
- `rootfs/usr/local/bin/tarkin-benchmark` — non-destructive micro-benchmarks.
- `tests/test-phase28.sh` — tests for all of the above.

## Status

Integrated (configured and shipped). Detected / initialised / on_hardware /
functional depend on the board actually running this kernel, which this port
cannot prove without a CM1406.

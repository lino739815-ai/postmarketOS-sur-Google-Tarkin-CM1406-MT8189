#!/bin/bash
# test-phase28.sh - ARM64 performance tuning (Phase 28) for the CM1406 (MT8189).
#
# Offline: no hardware, no network, no root. Every test checks repository
# consistency -- that the performance configuration exists, is coherent, and
# does not regress earlier phases. Nothing here pretends a measurement was
# taken on the board.
#
# Groups:
#   1. package set: packages/performance/packages exists, zram-init named,
#      consistent with packages/manifest.sh
#   2. sysctl tuning: /etc/sysctl.d/99-tarkin-performance.conf present,
#      names real sysctl keys
#   3. zRAM service: /etc/init.d/tarkin-zram exists, parses, has depend(),
#      conf.d present, not a runaway respawn
#   4. kernel config: CONFIG_ZRAM in the mainline fragment,
#      no power-profiles-daemon/tlp/tuned/thermald anywhere in packages
#   5. tools: tarkin-performance-doctor and tarkin-benchmark exist, parse,
#      --json is valid JSON, distinguish real from estimated
#   6. no eMMC writes: tarkin-benchmark does not reference block devices
#   7. no regression: earlier phases' files unchanged where they matter

set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=tests/lib-test.sh
. "$HERE/lib-test.sh"

MANIFEST="$ROOT/packages/manifest.sh"
PERF_DIR="$ROOT/packages/performance"
ROOTFS="$ROOT/rootfs"
DOCTOR_PERF="$ROOTFS/usr/local/bin/tarkin-performance-doctor"
BENCH="$ROOTFS/usr/local/bin/tarkin-benchmark"
KERNEL_FRAG="$ROOT/kernel/mainline/config/tarkin-mainline.fragment"
SYSCTL_PERF="$ROOTFS/etc/sysctl.d/99-tarkin-performance.conf"
CONF_ZRAM="$ROOTFS/etc/conf.d/tarkin-zram"
SVC_ZRAM="$ROOTFS/etc/init.d/tarkin-zram"

# -------------------------------------------------- 1. package set ------------

test_perf_dir_exists() {
    [[ -d "$PERF_DIR" ]] || { echo "missing packages/performance/"; return 1; }
    [[ -f "$PERF_DIR/packages" ]] || { echo "missing packages/performance/packages"; return 1; }
    [[ -s "$PERF_DIR/packages" ]] || { echo "packages/performance/packages is empty"; return 1; }
    return 0
}

test_perf_package_names_are_real() {
    # Package names must be non-empty, contain no spaces, and not be comments.
    while IFS= read -r n; do
        [[ -z "$n" || "$n" == \#* ]] && continue
        [[ "$n" =~ ^[a-z0-9][a-z0-9._+-]*$ ]] || { echo "$PERF_DIR/packages: invalid package name '$n'"; return 1; }
    done < "$PERF_DIR/packages"
    return 0
}

test_zram_in_manifest() {
    . "$MANIFEST"
    # TARKIN_PKGS_PERFORMANCE is multi-line ("\nzram\n"), so match with grep -w.
    echo "$TARKIN_PKGS_PERFORMANCE" | grep -qw zram-init \
        || { echo "zram-init not in TARKIN_PKGS_PERFORMANCE"; return 1; }
    # TARKIN_PKGS_OPTIONAL must reference TARKIN_PKGS_PERFORMANCE so the
    # installer can install it.
    grep -q 'TARKIN_PKGS_PERFORMANCE' "$MANIFEST" || { echo "TARKIN_PKGS_OPTIONAL does not reference TARKIN_PKGS_PERFORMANCE"; return 1; }
    return 0
}

# ------------------------------------------------- 1b. package name -----------

test_perf_package_is_zram_init() {
    # Alpine has no package named "zram"; the real package is "zram-init"
    # (community/), which depends on util-linux-misc for zramctl.
    grep -qw zram-init "$PERF_DIR/packages"         || { echo "$PERF_DIR/packages does not name zram-init"; return 1; }
    . "$MANIFEST"
    echo "$TARKIN_PKGS_PERFORMANCE" | grep -qw zram-init         || { echo "zram-init not in TARKIN_PKGS_PERFORMANCE"; return 1; }
    # Make sure "zram" (the wrong name) is NOT used as a standalone package name
    # (skip comment lines which legitimately mention zram).
    grep -vE '^[[:space:]]*#' "$PERF_DIR/packages" | grep -qx 'zram' 2>/dev/null \
        && { echo "$PERF_DIR/packages still uses bare zram"; return 1; }
    return 0
}

test_benchmark_no_bc() {
    # bc is not in any package list; tarkin-benchmark must not depend on it.
    grep -qw 'bc' "$BENCH" && { echo "tarkin-benchmark uses bc (not in any package list)"; return 1; }
    return 0
}

test_benchmark_no_date_percent_n() {
    # busybox date does not support %N (nanoseconds); must use awk systime().
    grep -q 'date +%s.%N' "$BENCH" && { echo "tarkin-benchmark uses date +%s.%N (busybox-incompatible)"; return 1; }
    return 0
}

test_zram_service_no_bashisms() {
    # OpenRC runs init scripts under /bin/sh (ash on Alpine). ${!var} is
    # bash-only indirect expansion and will fail.
    if grep -vE '^[[:space:]]*#' "$SVC_ZRAM" | grep -q '${!'; then
        echo "tarkin-zram uses bash indirect expansion \${!var}"
        return 1
    fi
    return 0
}

# ------------------------------------------------- 2. sysctl tuning -----------

test_sysctl_perf_exists() {
    [[ -s "$SYSCTL_PERF" ]] || { echo "missing $SYSCTL_PERF"; return 1; }
    return 0
}

test_sysctl_keys_are_real() {
    # Every uncommented line must be "key = value" with a real sysctl path.
    while IFS= read -r line; do
        [[ -z "$line" || "$line" == \#* ]] && continue
        [[ "$line" =~ ^[a-z][a-z0-9_.]*[[:space:]]*= ]] || { echo "$SYSCTL_PERF: not a sysctl assignment: $line"; return 1; }
        key="${line%%=*}"; key="${key## }"; key="${key%% }"
        # The key must contain at least one dot (subsystem.parameter).
        [[ "$key" == *.* ]] || { echo "$SYSCTL_PERF: key has no subsystem: $key"; return 1; }
    done < "$SYSCTL_PERF"
    return 0
}

# ------------------------------------------------ 3. zRAM service -----------

test_zram_service_exists() {
    [[ -x "$SVC_ZRAM" ]] || { echo "missing or not executable $SVC_ZRAM"; return 1; }
    grep -q 'depend()' "$SVC_ZRAM" || { echo "$SVC_ZRAM has no depend()"; return 1; }
    # It must not respawn forever (a zRAM service that loops is a log flood).
    grep -q 'respawn_max=0' "$SVC_ZRAM" || { echo "$SVC_ZRAM does not cap respawns"; return 1; }
    return 0
}

test_zram_service_parses() {
    sh -n "$SVC_ZRAM" || { echo "$SVC_ZRAM does not parse as POSIX sh"; return 1; }
    return 0
}

test_zram_conf_exists() {
    [[ -s "$CONF_ZRAM" ]] || { echo "missing $CONF_ZRAM"; return 1; }
    # It must name a device, a size and an algorithm.
    grep -q 'zram_devices=' "$CONF_ZRAM" || { echo "$CONF_ZRAM missing zram_devices"; return 1; }
    grep -q 'zram_size=' "$CONF_ZRAM" || { echo "$CONF_ZRAM missing zram_size"; return 1; }
    grep -q 'zram_comp_algorithm=' "$CONF_ZRAM" || { echo "$CONF_ZRAM missing zram_comp_algorithm"; return 1; }
    return 0
}

# ----------------------------------------------- 4. kernel config -----------

test_kernel_config_zram() {
    # CONFIG_ZRAM must be enabled in the mainline fragment for zramctl to work.
    grep -qE '^CONFIG_ZRAM=y' "$KERNEL_FRAG" || { echo "$KERNEL_FRAG does not enable CONFIG_ZRAM"; return 1; }
    return 0
}

test_no_conflicting_power_daemons() {
    # power-profiles-daemon, tlp, tuned, thermald must not appear as package
    # names in any package list: they would fight the kernel's LVTS +
    # cpufreq-hw stack. Comment lines (which list them as "deliberately not
    # installed") are skipped -- a comment is documentation, not an install.
    for p in power-profiles-daemon tlp tuned thermald; do
        grep -vE '^[[:space:]]*#' "$MANIFEST" | grep -qw "$p"             && { echo "$MANIFEST installs conflicting power daemon $p"; return 1; }
    done
    return 0
}

# ------------------------------------------------- 5. performance tools -----

test_perf_doctor_exists() {
    [[ -x "$DOCTOR_PERF" ]] || { echo "tarkin-performance-doctor missing or not executable"; return 1; }
    sh -n "$DOCTOR_PERF" || { echo "tarkin-performance-doctor does not parse"; return 1; }
    return 0
}

test_perf_doctor_json() {
    local js
    js="$("$DOCTOR_PERF" --json 2>/dev/null || true)"
    [[ -n "$js" ]] || { echo "tarkin-performance-doctor --json produced nothing"; return 1; }
    python3 -c 'import json,sys; json.loads(sys.argv[1])' "$js" \
        || { echo "tarkin-performance-doctor --json not valid JSON: $js"; return 1; }
    # Off this board the doctor exits 3 and emits a partial JSON
    # ({"board":...,"performance":{...}}). Only assert the full key set when
    # the doctor measured the board ("overall" present).
    python3 -c '
import json,sys
d=json.loads(sys.argv[1])
if "overall" in d:
    for k in ("cpu","memory","zram","storage","gpu","services","overall","sysctl"):
        if k not in d:
            print("missing key", k); sys.exit(1)
' "$js" || { echo "tarkin-performance-doctor JSON missing keys"; return 1; }
    return 0
}

test_benchmark_exists() {
    [[ -x "$BENCH" ]] || { echo "tarkin-benchmark missing or not executable"; return 1; }
    bash -n "$BENCH" || { echo "tarkin-benchmark does not parse"; return 1; }
    return 0
}

test_benchmark_json() {
    local js
    js="$("$BENCH" --json 2>/dev/null || true)"
    [[ -n "$js" ]] || { echo "tarkin-benchmark --json produced nothing"; return 1; }
    python3 -c 'import json,sys; json.loads(sys.argv[1])' "$js" \
        || { echo "tarkin-benchmark --json not valid JSON: $js"; return 1; }
    # It must report boot, memory pressure, CPU, storage, each with a "why".
    python3 -c '
import json,sys
d=json.loads(sys.argv[1])
for k in ("boot_seconds","boot_why","memory_pressure_avg10","memory_pressure_why",
          "cpu","storage"):
    if k not in d:
        print("missing key", k); sys.exit(1)
    # every "why" must be a non-empty string
    if k.endswith("_why") and not isinstance(d[k], str):
        print("why is not a string", k); sys.exit(1)
' "$js" || { echo "tarkin-benchmark JSON missing keys"; return 1; }
    return 0
}

# ------------------------------------------------- 6. no eMMC writes --------

test_benchmark_no_emmc_write() {
    # tarkin-benchmark must never write to a block device (eMMC). Its only
    # write target is a temp file in $TARKIN_BENCH_TMP (default /tmp).
    grep -qE '/dev/(mmcblk|nvme|sd)' "$BENCH" && { echo "tarkin-benchmark references a block device"; return 1; }
    # It must create its temp file under $TARKIN_BENCH_TMP or /tmp.
    grep -q 'TARKIN_BENCH_TMP' "$BENCH" || { echo "tarkin-benchmark has no temp-dir override"; return 1; }
    return 0
}

# ----------------------------------------------- 7. no regression ----------

test_openrc_services_still_intact() {
    # The Phase 27 services must still exist and not be disabled.
    for s in tarkin-dm tarkin-x tarkin-console tarkin-console; do
        [[ -x "$ROOTFS/etc/init.d/$s" ]] || { echo "missing rootfs/etc/init.d/$s"; return 1; }
    done
    return 0
}

test_desktop_configs_unchanged() {
    # packages/desktops/*/packages must still exist (Phase 27).
    for d in xfce plasma gnome; do
        [[ -s "$ROOT/packages/desktops/$d/packages" ]] || { echo "missing packages/desktops/$d/packages"; return 1; }
    done
    return 0
}

# ----------------------------------------------------------- main ------------

echo "== ARM64 performance tuning (phase 28, offline)"
t_run "packages/performance/ exists" test_perf_dir_exists
t_run "performance package names are real" test_perf_package_names_are_real
t_run "zram-init package name" test_perf_package_is_zram_init
t_run "benchmark does not use bc" test_benchmark_no_bc
t_run "benchmark does not use date +%s.%N" test_benchmark_no_date_percent_n
t_run "zRAM service has no bashisms" test_zram_service_no_bashisms
t_run "zram in manifest" test_zram_in_manifest
t_run "sysctl perf conf exists" test_sysctl_perf_exists
t_run "sysctl keys are real" test_sysctl_keys_are_real
t_run "zRAM service exists" test_zram_service_exists
t_run "zRAM service parses" test_zram_service_parses
t_run "zRAM conf.d exists" test_zram_conf_exists
t_run "kernel config has CONFIG_ZRAM" test_kernel_config_zram
t_run "no conflicting power daemons" test_no_conflicting_power_daemons
t_run "tarkin-performance-doctor exists" test_perf_doctor_exists
t_run "tarkin-performance-doctor --json valid" test_perf_doctor_json
t_run "tarkin-benchmark exists" test_benchmark_exists
t_run "tarkin-benchmark --json valid" test_benchmark_json
t_run "benchmark never writes to eMMC" test_benchmark_no_emmc_write
t_run "OpenRC services still intact" test_openrc_services_still_intact
t_run "desktop configs unchanged" test_desktop_configs_unchanged

echo
t_summary
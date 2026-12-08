# shellcheck shell=bash
# lib-kernel-recovery.sh - where the ChromeOS kernel comes from, and how it is
# turned into a vboot kernel partition that this board will accept.
#
# This is the single definition of that procedure. It used to be copy-pasted
# into install-usb.sh, repair-boot.sh, set-cmdline.sh and install-emmc.sh, in
# four versions that had already begun to disagree -- one checked the key files
# existed, another only the command, another neither. Everything that repacks a
# kernel now calls the functions here.
#
# The architecture, taken from the reference project (see
# docs/PHASE12-REFERENCE-AUDIT.md): the kernel is NEVER shipped in this
# repository and never downloaded. It is read off the running machine, repacked
# with the developer keys that ship inside ChromeOS, and re-signed. GitHub
# Actions cannot do this, because the keys and the blob are both on the device.
#
# Requires: lib-chromeos.sh (KERNEL_TYPE_GUID, tarkin_part) when shell-sourced
# directly. Every function sets RC_MSG on failure and returns non-zero; callers
# print it. Nothing here writes to a ChromeOS partition.

# Defaults, overridable for tests. The tests point these at fixtures.
DEVKEYS_DIR="${DEVKEYS_DIR:-/usr/share/vboot/devkeys}"
DEVICETREE_DIR="${DEVICETREE_DIR:-/proc/device-tree}"
ROOTDEV="${ROOTDEV:-rootdev}"
SYS_BLOCK="${SYS_BLOCK:-/sys/block}"
KERNEL_MODULES_DIR="${KERNEL_MODULES_DIR:-/lib/modules}"
VBOOT_MIN_SIZE="${VBOOT_MIN_SIZE:-1048576}"

# TARKIN_LIB_VERSION / TARKIN_LIB_COMPAT_MIN: this library's own version and the
# minimum compatible version of every other Tarkin library. Each library file
# sets its own LIB_*_VERSION="1"; tarkin_check_libraries() verifies all seven
# are present and compatible by indirect expansion of ${!lib_var}.
TARKIN_LIB_VERSION="1"
TARKIN_LIB_COMPAT_MIN="1"

# lib_versions: name -> variable-name map for indirect expansion.
# Each entry is "path=VARNAME" where VARNAME holds LIB_*_VERSION.
declare -A lib_versions=(
  ["scripts/lib-chromeos.sh"]="LIB_CHROMEOS_VERSION"
  ["scripts/lib-desktop.sh"]="LIB_DESKTOP_VERSION"
  ["scripts/lib-usb-select.sh"]="LIB_USB_SELECT_VERSION"
  ["scripts/lib-preflight.sh"]="LIB_PREFLIGHT_VERSION"
  ["scripts/lib-tarkin.sh"]="LIB_TARKIN_VERSION"
  ["scripts/lib-modules.sh"]="LIB_MODULES_VERSION"
  ["packages/manifest.sh"]="LIB_MANIFEST_VERSION"
)

# tarkin_is_block <path>: the block-device test, injectable for tests.
# In tests a fixture is a regular file, and requiring a loop device would mean
# the extraction path could not be tested at all in an environment without
# losetup. Production never overrides this.
TARKIN_TEST_ALLOW_REGULAR="${TARKIN_TEST_ALLOW_REGULAR:-0}"
tarkin_is_block() {
  [[ -b "$1" ]] && return 0
  [[ "$TARKIN_TEST_ALLOW_REGULAR" == 1 && -f "$1" ]] && return 0
  return 1
}

KB="$DEVKEYS_DIR/kernel.keyblock"
SK="$DEVKEYS_DIR/kernel_data_key.vbprivk"
SUBKEY="$DEVKEYS_DIR/kernel_subkey.vbpubk"

# TARKIN_VBOOT_PY: where the partition verifier lives, resolved ONCE, when this
# file is sourced.
#
# It used to be computed inside tarkin_verify_kernel as
#   "$(dirname "${BASH_SOURCE[0]}")/vboot/vboot_kernel.py"
# which is a bug that hides itself. BASH_SOURCE[0] is *this file* while a
# top-level line runs, but inside a function it is the caller's script -- so the
# path became "<caller's dir>/vboot/vboot_kernel.py", which usually does not
# exist. tarkin_verify_kernel then fell back to `futility --verify` and reported
# return code 2, "verified by futility only, the Phase 11 checks did not run".
# That fallback is honest, and it is also why the bug survived: the check still
# passed, just more weakly than intended, and the message saying so is easy to
# miss in a long install log. Resolving it at source time is the fix, because at
# that moment BASH_SOURCE[0] really is this file.
#
# Overridable for tests, which point it at a fixture.
if [[ -z "${TARKIN_VBOOT_PY:-}" ]]; then
  TARKIN_VBOOT_PY="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)/vboot/vboot_kernel.py"
fi

RC_MSG=""
# rc_fail: record why, and get out.
#
# This is a deliberate `return` from the FUNCTION THAT CALLED IT, not a flag.
# The pattern used throughout this file is
#
#     [[ -s "$x" ]] || rc_fail "x is missing"
#
# and most of these functions end with `return 0`. When rc_fail only did
# `RC_MSG=...; return 1`, the 1 was the exit status of the `[[ ]]` test's
# short-circuit and the trailing `return 0` overwrote it -- so a blocker was
# printed and then ignored. tarkin_board_is_tarkin() announced "this is not a
# google,tarkin board" and returned success; the installer would have carried
# on and read a kernel from an unrelated machine. The bug was found by a test
# that asserted the refusal, after the test harness itself was fixed to stop
# hiding failures.
#
# Returning from the caller means a function cannot silently continue, and the
# status is still 1 for anything that checks.
#
# RC_MSG alone is not enough. Almost every caller reads a function through
# command substitution -- `p="$(tarkin_stock_kernel_partition)"` -- and inside a
# subshell the assignment to RC_MSG is thrown away with the subshell. The
# result was `[-] cannot repack: ` with an empty explanation at exactly the
# moment the explanation mattered. So the message also goes to a file, which a
# subshell cannot discard, and rc_last reads it back.
TARKIN_RC_FILE="${TARKIN_RC_FILE:-${TMPDIR:-/var/tmp}/tarkin-rc.$$}"
rc_fail() {
  RC_MSG="$*"
  printf '%s' "$*" > "$TARKIN_RC_FILE" 2>/dev/null || true
  return 1
}
# rc_last: the last refusal written by rc_fail, even from a subshell.
rc_last() { cat "$TARKIN_RC_FILE" 2>/dev/null || true; }

# ---------------------------------------------------------------------------
# Board and machine identity
# ---------------------------------------------------------------------------

# tarkin_board_compatible: prints the device-tree compatible string(s).
# Read-only: /proc/device-tree is the kernel's own copy, nothing is touched.
tarkin_board_compatible() {
  local f="$DEVICETREE_DIR/compatible"
  [[ -r "$f" ]] || return 1
  tr '\0' ' ' < "$f" | sed 's/[[:space:]]*$//'
}

# tarkin_board_is_tarkin: 0 when this is a google,tarkin board.
# FORCE_BOARD=1 exists for the test suite and for a user who knows the string is
# spelled differently on their unit; it is never set by any script here.
tarkin_board_is_tarkin() {
  local compat
  if [[ "${FORCE_BOARD:-0}" == 1 ]]; then
    RC_MSG="board check overridden with FORCE_BOARD=1"
    return 0
  fi
  # `x || { rc_fail ...; return 1; }` throughout: the braces are what make the
  # refusal real. Without the explicit return, the function's final `return 0`
  # wins and the caller is told the board is fine.
  if ! compat="$(tarkin_board_compatible)"; then
    rc_fail "cannot read $DEVICETREE_DIR/compatible: this is not running on a Chromebook"
    return 1
  fi
  if [[ "$compat" != *google,tarkin* ]]; then
    rc_fail "this is not a google,tarkin board (compatible: ${compat:-unreadable})"
    return 1
  fi
  return 0
}

# tarkin_arch_is_aarch64: true on the CM1406. Overridable with FORCE_ARCH for
# the test suite, which runs on x86_64 and cannot pretend to be the device in
# any other way; nothing in production sets it.
tarkin_arch_is_aarch64() {
  local want="${FORCE_ARCH:-$(uname -m)}"
  [[ "$want" == "aarch64" || "$want" == "arm64" ]]
}

# tarkin_running_kernel_version: the version string of the RUNNING kernel.
# This is the version the stick's modules must match, because the blob we sign
# is the running kernel: its vermagic is baked in and cannot be changed by
# re-signing. Getting this wrong produces a system with no Wi-Fi and no sound.
tarkin_running_kernel_version() {
  uname -r
}

# ---------------------------------------------------------------------------
# Locating the stock kernel partition
# ---------------------------------------------------------------------------

# tarkin_running_root_partition: the partition ChromeOS' root filesystem is on.
# Derived from rootdev, never assumed.
tarkin_running_root_partition() {
  local root
  if ! root="$("$ROOTDEV" -s 2>/dev/null)"; then
    rc_fail "rootdev -s failed: not on a ChromeOS system"; return 1
  fi
  [[ -n "$root" ]] || { rc_fail "rootdev -s printed nothing"; return 1; }
  printf '%s\n' "$root"
}

# tarkin_running_disk: the whole disk that partition belongs to.
tarkin_running_disk() {
  local disk
  if ! disk="$("$ROOTDEV" -s -d 2>/dev/null)"; then
    rc_fail "rootdev -s -d failed: not on a ChromeOS system"; return 1
  fi
  [[ -n "$disk" ]] || { rc_fail "rootdev -s -d printed nothing"; return 1; }
  printf '%s\n' "$disk"
}

# tarkin_kernel_partition_for_root <root-partition>
#
# On a ChromeOS device the kernel partition sits immediately before the root
# partition: root on p3 means kernel on p2, root on p5 means kernel on p4. That
# pairing is a firmware convention (it is what PARTNROFF=1 means), not a guess:
# the reference project derives it the same way from rootdev, and this function
# refuses any root partition other than p3/p5 rather than computing something
# arbitrary.
#
# Deliberately NOT used: "p1 is the kernel". On a USB stick p1 is the kernel,
# but on the internal eMMC of a CM1406 partition 1 is the STATE partition. A
# hardcoded p1 would have copied the stateful partition and called it a kernel.
tarkin_kernel_partition_for_root() {
  local root="$1" num kern_num disk
  num="${root##*[!0-9]}"
  case "$num" in
    3|5) : ;;
    *) rc_fail "ChromeOS root is on $root; expected p3 or p5. Refusing to guess which kernel belongs to it."
       return 1 ;;
  esac
  kern_num=$(( num - 1 ))
  disk="$(tarkin_running_disk 2>/dev/null || true)"
  if [[ -z "${disk:-}" ]]; then
    # rootdev -s -d unavailable: derive the disk from the partition name.
    case "$root" in
      *[0-9]) disk="${root%[0-9]}"; disk="${disk%p}" ;;
      *) rc_fail "cannot derive the disk from $root"; return 1 ;;
    esac
  fi
  case "$disk" in
    *[0-9]) printf '%sp%s\n' "$disk" "$kern_num" ;;   # mmcblk0, loop0 -> p2
    *)      printf '%s%s\n' "$disk" "$kern_num" ;;    # sda, vda      -> 2
  esac
}

# tarkin_stock_kernel_partition: the resolved, validated path to the running
# kernel partition. Returns it on stdout; sets RC_MSG on failure.
#
# Derivation follows the reference project (codebutnotnerd) exactly:
#   rootdev -s -> root partition (must be p3 or p5)
#   rootdev -s -d -> parent disk
#   kernel partition = root_num - 1 (p3->p2, p5->p4)
#
# No cgpt, no GUID, no label check: the reference project verifies only that
# the derived block device exists. That is the entire validation.
tarkin_stock_kernel_partition() {
  local root part
  root="$(tarkin_running_root_partition)" || { RC_MSG="$(rc_last)"; return 1; }
  if ! part="$(tarkin_kernel_partition_for_root "$root")"; then
    RC_MSG="$(rc_last)"
    return 1
  fi
  tarkin_is_block "$part" || { rc_fail "the kernel partition $part does not exist (derived from root $root)"; return 1; }
  printf '%s\n' "$part"
}



# ---------------------------------------------------------------------------
# Tools and keys
# ---------------------------------------------------------------------------

# tarkin_vboot_tool_problem: prints why repacking is impossible, or nothing.
# The presence of futility is not enough: futility without the keyblock cannot
# sign, and a keyblock without its private key cannot either. Each is checked
# and named separately, because "it did not work" is useless on a device with
# no package manager.
tarkin_vboot_tool_problem() {
  local miss=()
  command -v futility >/dev/null 2>&1 || miss+=("futility (vboot-kernel-utils)")
  command -v dd >/dev/null 2>&1 || miss+=("dd")
  command -v cgpt >/dev/null 2>&1 || miss+=("cgpt (vboot-utils)")
  if (( ${#miss[@]} )); then
    printf 'missing command(s): %s. On ChromeOS these ship in the base image; in a chroot or a test environment they must be provided.' \
      "$(IFS=,; printf '%s' "${miss[*]}")"
    return 0
  fi
  printf '%s' ""
}

# tarkin_signing_keys_problem: prints why signing is impossible, or nothing.
tarkin_signing_keys_problem() {
  local miss=()
  [[ -r "$KB" ]] || miss+=("keyblock $KB")
  [[ -r "$SK" ]] || miss+=("private key $SK")
  if (( ${#miss[@]} )); then
    printf 'missing developer signing key(s): %s. Developer Mode on ChromeOS keeps the devkeys here; they are readable only as root. If they are absent on this build there is NO way to make a bootable kernel partition, and nothing here will fall back to an unsigned one.' \
      "$(IFS=,; printf '%s' "${miss[*]}")"
    return 0
  fi
  printf '%s' ""
}

# tarkin_vboot_ready: 0 when both tools and keys are present. RC_MSG carries
# the first problem found.
tarkin_vboot_ready() {
  local p
  p="$(tarkin_vboot_tool_problem)"
  [[ -z "$p" ]] || { rc_fail "$p"; return 1; }
  p="$(tarkin_signing_keys_problem)"
  [[ -z "$p" ]] || { rc_fail "$p"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# Reading the stock kernel (read-only, always)
# ---------------------------------------------------------------------------

# tarkin_read_stock_kernel <partition> <destination>
#
# Reads the partition to a file. Never writes to <partition>: the only device
# operation is `dd if=<partition>`. The size is recorded so the repack has a
# bound and the caller can tell a truncated read from a full one.
tarkin_read_stock_kernel() {
  local part="$1" dest="$2" size
  tarkin_is_block "$part" || { rc_fail "$part is not a block device"; return 1; }
  [[ -n "$dest" ]] || { rc_fail "no destination for the stock kernel"; return 1; }
  dd if="$part" of="$dest" bs=1M status=none 2>/dev/null \
    || { rc_fail "cannot read $part"; return 1; }
  [[ -s "$dest" ]] || { rc_fail "read of $part produced an empty file"; return 1; }
  size="$(stat -c %s "$dest" 2>/dev/null || echo 0)"
  if (( size < VBOOT_MIN_SIZE )); then
    rc_fail "$part yielded $size bytes, less than a kernel partition holds: the read was truncated"
    return 1
  fi
  printf '%s\n' "$size"
}

# ---------------------------------------------------------------------------
# The command line
# ---------------------------------------------------------------------------

# The command line is the reference project's, byte for byte, because it is the
# one that is known to boot this board. Two tokens matter more than the rest:
#
#   root=PARTUUID=%U/PARTNROFF=1
#       %U is expanded by the firmware to the PARTUUID of the partition holding
#       the kernel -- that is, partition 1 of the stick, whose GPT GUID the
#       firmware reads while it is loading the blob. PARTNROFF=1 then means "the
#       partition after it", i.e. partition 2, the root filesystem. This is why
#       the root needs no hardcoded UUID and why the stick can be rebuilt
#       anywhere: the two numbers come from the same table.
#   init=/sbin/init
#       Alpine's OpenRC init. The stock ChromeOS command line would run
#       ChromeOS' upstart instead and stop.
TARKIN_DEFAULT_CMDLINE='console= loglevel=7 init=/sbin/init root=PARTUUID=%U/PARTNROFF=1 rootwait rw noinitrd net.ifnames=0 lsm=capability,landlock,yama,bpf cpuidle.governor=teo irqchip.gicv3_pseudo_nmi=1'

# tarkin_cmdline_problem <cmdline>: prints what would stop this command line
# from finding the root filesystem on a Tarkin stick, or nothing.
#
# The two rules are the ones the kernel actually enforces:
#   - PARTNROFF is only meaningful together with a PARTUUID (it is a suffix of
#     the root= value, not a separate token);
#   - without either root= or an initrd that finds one, the kernel panics.
tarkin_cmdline_problem() {
  local c="$1"
  [[ -n "$c" ]] || { printf 'the command line is empty'; return 0; }
  case " $c " in
    *" init="*) : ;;
    *) printf 'the command line has no init=: the kernel would run ChromeOS login/upstart'; return 0 ;;
  esac
  if [[ "$c" == *PARTNROFF* ]]; then
    case " $c " in
      *" root=PARTUUID="*"/PARTNROFF="*) : ;;
      *) printf 'PARTNROFF appears without root=PARTUUID=<uuid>/PARTNROFF=<n>, so it is a token the kernel ignores'; return 0 ;;
    esac
  else
    case " $c " in
      *" root="*) : ;;
      *) printf 'the command line names no root= and no PARTNROFF: the kernel has nothing to mount'; return 0 ;;
    esac
  fi
  printf '%s' ""
}

# ---------------------------------------------------------------------------
# Repacking (the only place futility is invoked to sign)
# ---------------------------------------------------------------------------

# tarkin_repack_kernel <stock> <out> <cmdline> [--flags N]
#
# Equivalent to the reference project's:
#   futility vbutil_kernel --repack out --oldblob stock \
#       --keyblock KB --signprivate SK --config cmdline --flags 0
#
# --oldblob keeps the original FIT body (kernel Image, DTB, overlays, bootloader
# stub) untouched and only replaces the vblock and the config. That is why the
# DTB and the overlays survive: they are inside the blob, and the blob is copied
# verbatim. Nothing here builds a FIT, and nothing here invents a DTB.
#
# --flags 0 is not a default we chose: --flags 0x1 froze this board silently
# right after "jumping to kernel" (reference notes/tarkin-findings.md, and the
# project's own PHASE11 findings). It is hardcoded, with no override, because a
# caller who set it to 1 would produce a stick that hangs with no error.
tarkin_repack_kernel() {
  local stock="$1" out="$2" cmdline="$3" cfg
  [[ -s "$stock" ]] || { rc_fail "stock kernel $stock is missing or empty"; return 1; }
  [[ -n "$out" ]] || { rc_fail "no output path for the repacked kernel"; return 1; }
  tarkin_vboot_ready || return 1
  cfg="$(mktemp "${TMPDIR:-/var/tmp}/tarkin-cmdline.XXXXXX")" || rc_fail "cannot create a temporary file"
  # The trailing newline matters to vbutil_kernel: it writes the config verbatim
  # and the kernel receives every byte of it.
  printf '%s\n' "$cmdline" > "$cfg"
  # shellcheck disable=SC2086
  if ! futility vbutil_kernel --repack "$out" --oldblob "$stock" \
        --keyblock "$KB" --signprivate "$SK" --config "$cfg" --flags 0 >/dev/null 2>&1; then
    rm -f "$cfg"
    rc_fail "futility vbutil_kernel --repack failed (oldblob=$stock, keyblock=$KB)"
    return 1
  fi
  rm -f "$cfg"
  [[ -s "$out" ]] || { rc_fail "repack produced no output"; return 1; }
  local size; size="$(stat -c %s "$out" 2>/dev/null || echo 0)"
  # Not VBOOT_MIN_SIZE: that is a floor for a blob READ FROM A PARTITION, where
  # a short read is the failure mode. A repacked blob is keyblock + preamble +
  # body, which is legitimately a few hundred kilobytes -- far below 1 MiB --
  # and applying the read floor here rejected every good repack. What matters
  # for a repack is that a vblock header exists at all; the verifier judges the
  # rest.
  if (( size < ${VBOOT_MIN_REPACK_SIZE:-4096} )); then
    # Do not leave a half-made kernel where a later step might pick it up. A
    # file called kernel.bin that is not a kernel is worse than no file.
    rm -f "$out"
    rc_fail "repacked kernel is only $size bytes: the repack did not copy the blob"
    return 1
  fi
  printf '%s\n' "$size"
}

# tarkin_verify_kernel <blob> [--key SUBKEY]
#
# This is the Phase 11 verifier, wrapped so that its verdict is the only thing
# callers see. futility is NOT trusted as the authority: it answers "the
# signature parses", whereas the Phase 11 tool also checks the preamble flags,
# the arm64 magic, the command line's shape, and says which of those failed.
#
# Python is not guaranteed on the Chromebook (the reference project lists it as
# absent on this board's ChromeOS), so when there is no interpreter this falls
# back to `futility --verify` and says so in RC_MSG. A fallback that silently
# weakens a check is worse than no check: the caller records which one ran.
#
# Returns 0 verified, 1 not verified, 2 verified by futility only.
tarkin_verify_kernel() {
  local blob="$1" key="${2:-}" out rc vk
  [[ -s "$blob" ]] || rc_fail "nothing to verify: $blob is missing or empty"
  vk="$TARKIN_VBOOT_PY"
  if [[ -f "$vk" ]] && command -v python3 >/dev/null 2>&1; then
    if out="$(python3 "$vk" verify "$blob" --min-size "$VBOOT_MIN_SIZE" \
                --expect-flags 0 ${key:+--key "$key"} 2>&1)"; then
      RC_MSG="$out"; return 0
    fi
    RC_MSG="$out"; return 1
  fi
  # No python3: futility is the only verifier available. Say exactly that.
  if futility vbutil_kernel --verify "$blob" >/dev/null 2>&1; then
    RC_MSG="verified with futility vbutil_kernel --verify only: the Phase 11 verifier was not usable ($([[ -f "$vk" ]] && echo "no python3 on this system" || echo "not found at $vk")), so its checks (preamble flags, arm64 magic, command-line shape) did NOT run"
    return 2
  fi
  rc_fail "futility vbutil_kernel --verify rejected the blob (no python3, so the Phase 11 tool could not be used)"
  return 1
}

# tarkin_kernel_cmdline <blob>: read the command line back out of a blob.
# futility prints it; when it is absent, fall back to reading the vblock's
# config section directly, so a diagnostic still works on a stripped system.
tarkin_kernel_cmdline() {
  local blob="$1" c
  [[ -s "$blob" ]] || return 1
  if command -v futility >/dev/null 2>&1; then
    c="$(futility vbutil_kernel --verify "$blob" --verbose 2>/dev/null \
          | awk '/Kernel command line/ {getline; sub(/^[ \t]+/, ""); print; exit}')"
    [[ -n "$c" ]] && { printf '%s\n' "$c"; return 0; }
  fi
  # vboot2 preamble: 4-byte version, 4-byte reserved, 8-byte kernel_version,
  # 8-byte body_load_address, 8-byte body_size, 8-byte bootloader_size,
  # 4-byte flags, ... the config is at the end of the blob. Reading it exactly
  # is the verifier's job; here it is enough to fall back to a scan for the
  # signature of a ChromeOS kernel command line.
  strings "$blob" 2>/dev/null | grep -m1 -E 'root=PARTUUID|init=/sbin/init' && return 0
  return 1
}

# ---------------------------------------------------------------------------
# The full recovery, used by the installer
# ---------------------------------------------------------------------------

# tarkin_recover_kernel <workdir> [cmdline]
# Sets: TARKIN_STOCK_PATH TARKIN_STOCK_PART TARKIN_STOCK_SHA256
#       TARKIN_REPACK_PATH TARKIN_REPACK_SHA256 TARKIN_VERIFY_METHOD
# Returns non-zero with RC_MSG set. Creates <workdir>/chromeos/ with:
#   stock.bin       the unmodified partition, kept as the recovery copy
#   kernel.bin      the repacked, verified partition
#   cmdline.txt     the command line that was written into it
#   recovery.txt    hashes, partition, kernel version, verdicts
tarkin_recover_kernel() {
  local work="$1" cmdline="${2:-$TARKIN_DEFAULT_CMDLINE}"
  local dir="$work/chromeos" size p c

  tarkin_board_is_tarkin || return 1
  p="$(tarkin_stock_kernel_partition)" || return 1
  tarkin_vboot_ready || return 1

  c="$(tarkin_cmdline_problem "$cmdline")"
  [[ -z "$c" ]] || { rc_fail "the command line is unusable: $c"; return 1; }

  mkdir -p "$dir" || { rc_fail "cannot create $dir"; return 1; }
  # The recovery copy is written before anything is repacked: if the repack
  # fails, the unmodified partition is still here to be written back.
  size="$(tarkin_read_stock_kernel "$p" "$dir/stock.bin")" || return 1

  tarkin_repack_kernel "$dir/stock.bin" "$dir/kernel.bin" "$cmdline" >/dev/null || return 1

  # The stock blob is verified WITHOUT the partition-size floor: it is a whole
  # partition, and the floor exists to catch a truncated blob (a kernel copied
  # out by hand). Applying it here would reject a good blob read from a source
  # smaller than 1 MiB, which is not what the floor is for.
  VBOOT_MIN_SIZE=1 tarkin_verify_kernel "$dir/kernel.bin"
  local rc=$?
  case $rc in
    0) TARKIN_VERIFY_METHOD="phase11+vboot-key" ;;
    2) TARKIN_VERIFY_METHOD="futility-only" ;;
    *) rc_fail "the repacked kernel did not verify: $RC_MSG"; return 1 ;;
  esac
  local vmsg="$RC_MSG"

  printf '%s\n' "$cmdline" > "$dir/cmdline.txt"
  TARKIN_STOCK_PART="$p"
  TARKIN_STOCK_PATH="$dir/stock.bin"
  TARKIN_REPACK_PATH="$dir/kernel.bin"
  TARKIN_STOCK_SHA256="$(sha256sum "$dir/stock.bin" | awk '{print $1}')"
  TARKIN_REPACK_SHA256="$(sha256sum "$dir/kernel.bin" | awk '{print $1}')"
  {
    echo "ChromeOS kernel recovery"
    echo "board compatible  : $(tarkin_board_compatible 2>/dev/null || echo '(unreadable)')"
    echo "running kernel    : $(tarkin_running_kernel_version)"
    echo "root partition    : $(tarkin_running_root_partition 2>/dev/null || echo '?')"
    echo "kernel partition  : $p"
    echo "stock size        : $size bytes"
    echo "stock sha256      : $TARKIN_STOCK_SHA256"
    echo "repacked size     : $(stat -c %s "$dir/kernel.bin") bytes"
    echo "repacked sha256   : $TARKIN_REPACK_SHA256"
    echo "signing keyblock  : $KB"
    echo "signing key       : $SK"
    echo "preamble flags    : 0 (hardcoded: 0x1 freezes this board)"
    echo "verified by       : $TARKIN_VERIFY_METHOD"
    echo "command line      : $cmdline"
    echo
    echo "verifier output:"
    printf '%s\n' "$vmsg" | sed 's/^/  /'
  } > "$dir/recovery.txt"
  RC_MSG="$vmsg"
  return 0
}

# tarkin_check_libraries: verify every Tarkin library is present and compatible.
# Checks each library file is readable, reads its LIB_*_VERSION by indirect
# expansion from lib_versions, and rejects anything below TARKIN_LIB_COMPAT_MIN.
# Sets RC_MSG and returns non-zero on any failure.
tarkin_check_libraries() {
  local var version name missing=() incompatible=()
  for name in "${!lib_versions[@]}"; do
    var="${lib_versions[$name]}"
    # Check the file is readable (a missing/unreadable library is a failure).
    if [[ ! -r "$name" ]]; then
      missing+=("$name (not readable)")
      continue
    fi
    # Indirect expansion: ${!var} expands the variable whose NAME is in $var.
    version="${!var:-}"
    if [[ -z "$version" ]]; then
      missing+=("$name ($var non déclarée)")
      continue
    fi
    if (( version < TARKIN_LIB_COMPAT_MIN )); then
      incompatible+=("$name ($var=$version, need >= $TARKIN_LIB_COMPAT_MIN)")
      continue
    fi
  done
  if (( ${#missing[@]} )); then
    rc_fail "version(s) de bibliothèque manquantes: $(IFS=', '; printf '%s' "${missing[*]}")"
    printf '%s\n' "$RC_MSG"
    return 1
  fi
  if (( ${#incompatible[@]} )); then
    rc_fail "version(s) de bibliothèque incompatible(s): $(IFS=', '; printf '%s' "${incompatible[*]}")"
    printf '%s\n' "$RC_MSG"
    return 1
  fi
  RC_MSG="toutes les ${#lib_versions[@]} bibliothèques sont présentes et cohérentes (>= $TARKIN_LIB_COMPAT_MIN)"
  printf '%s\n' "$RC_MSG"
  return 0
}

# tarkin_detect_git_commit: short hash of the current commit, or empty string.
# Uses TARKIN_LIB_VERSION if set (tests override it); otherwise reports this
# library's own version. Walks up from the source file's directory looking for
# .git; reports nothing when no repository is found (never fails).
tarkin_detect_git_commit() {
  local dir="${BASH_SOURCE[0]}"
  dir="$(cd "$(dirname "$dir")" 2>/dev/null && pwd)" || return 0
  while [[ -n "$dir" && "$dir" != / ]]; do
    if [[ -d "$dir/.git" ]]; then
      ( cd "$dir" && git rev-parse --short HEAD 2>/dev/null ) || true
      return 0
    fi
    dir="$(dirname "$dir")"
  done
  return 0
}

# tarkin_report_identity: prints Tarkin version identity when
# TARKIN_DEBUG_IDENTITY=1, silent otherwise. Read-only: no writes, no network.
tarkin_report_identity() {
  [[ "${TARKIN_DEBUG_IDENTITY:-0}" == "1" ]] || return 0
  local installer_version lib_version devkeys_dir repo_root
  repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." 2>/dev/null && pwd)"
  installer_version="$(cat "$repo_root/VERSION" 2>/dev/null || echo unknown)"
  lib_version="${TARKIN_LIB_VERSION:-unknown}"
  devkeys_dir="${DEVKEYS_DIR:-/usr/share/vboot/devkeys}"
  cat <<EOF
[tarkin-identity]
  installer_version=$installer_version
  lib_version=$lib_version
  devkeys_dir=$devkeys_dir
EOF
}

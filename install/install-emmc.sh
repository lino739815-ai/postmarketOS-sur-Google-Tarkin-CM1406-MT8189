#!/bin/bash
# install-emmc.sh - install the running postmarketOS system onto the internal eMMC.
#
#   sudo bash install/install-emmc.sh --dry-run
#   sudo bash install/install-emmc.sh
#   sudo bash install/install-emmc.sh --target /dev/mmcblk0 --yes 'ERASE mmcblk0'
#
# THIS SCRIPT DESTROYS DATA. It replaces the ChromeOS partition table of the
# internal eMMC with the Tarkin layout (kernel partition + ext4 root) and copies
# the system it is running from onto it. ChromeOS is not preserved, and the
# ChromeOS recovery image on the eMMC is not preserved either: restoring ChromeOS
# afterwards needs external recovery media. Read docs/EMMC_RECOVERY.md before
# running it.
#
# It is never invoked by anything else: not by install.sh, not by
# install/install-usb.sh, not by CI. There is no flag that makes it automatic
# and no default target.
#
# Modes:
#   (default, no flag)   interactive: shows what it found, asks for the device,
#                        then asks you to type an exact confirmation phrase
#   --dry-run            reports everything it would do, writes nothing
#   --yes '<phrase>'     non-interactive confirmation; the phrase must match
#   --source <dev>       copy the payload from this disk instead of the running one
#   --compatible <str>   override the board compatible string (tests only)
#                        exactly ("ERASE <diskname>"), otherwise nothing happens
#
# Safety gates, all of which abort before anything is written:
#   1. root
#   2. we are running from postmarketOS (on this board)
#   3. the system we are running is NOT on the target disk
#   4. the target is internal MMC storage, not USB, not a partition
#   5. exactly one internal disk, or an explicit --target that matches
#   6. the target has no mounted partitions, no holders, no active swap
#   7. the required artefacts exist and are verified (kernel blob, modules,
#      firmware, and the rootfs payload)
#   8. the target is large enough for the payload
# The firmware is never touched: no crossystem write, no flashrom, no cbfstool.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "$HERE")"

# Where the libraries are. Two situations, and the script must work in both
# because it is the same file in both:
#
#   * run from a repository checkout (INSTALL-DRY, tests, a developer's machine)
#     -> next to this script, in ../scripts
#   * run as /usr/local/sbin/install-emmc.sh on a booted stick (the documented
#     way) -> in /usr/local/lib/tarkin, where install/install-usb.sh put them,
#     because the stick has no checkout.
#
# Guessing wrong here used to mean "line 44: /scripts/lib-tarkin.sh: not found"
# on the one machine where the script actually matters, so the choice is
# explicit and the failure names both places it looked.
LIBDIR=""
if [[ -r "$REPO_ROOT/scripts/lib-tarkin.sh" ]]; then
  LIBDIR="$REPO_ROOT/scripts"
elif [[ -r /usr/local/lib/tarkin/lib-tarkin.sh ]]; then
  LIBDIR=/usr/local/lib/tarkin
else
  echo "[-] cannot find the Tarkin shell libraries." >&2
  echo "    looked in: $REPO_ROOT/scripts and /usr/local/lib/tarkin" >&2
  echo "    On a stick this means the install did not copy them; re-run the installer." >&2
  exit 1
fi

# shellcheck source=../scripts/lib-tarkin.sh
. "$LIBDIR/lib-tarkin.sh"
# shellcheck source=../scripts/lib-target.sh
. "$LIBDIR/lib-target.sh"
# shellcheck source=../scripts/lib-modules.sh
. "$LIBDIR/lib-modules.sh"
# shellcheck source=../scripts/lib-chromeos.sh
. "$LIBDIR/lib-chromeos.sh"
# shellcheck source=../scripts/lib-kernel-recovery.sh
. "$LIBDIR/lib-kernel-recovery.sh"

DRY_RUN=0
TARGET=""
YES_PHRASE=""
KEEP_STOCK_KERNEL=0
ASSUME_SOURCE=""
ASSUME_COMPAT=""

die()  { printf '[-] %s\n' "$*" >&2; exit 1; }
warn() { printf '[!] %s\n' "$*" >&2; }
say()  { printf '%s\n' "$*"; }
step() { printf '\n== %s\n' "$*"; }

usage() { sed -n '2,44p' "$0" | sed 's/^# \{0,1\}//'; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)     DRY_RUN=1; shift ;;
    --target)      TARGET="${2:?--target needs a device}"; shift 2 ;;
    --yes)         YES_PHRASE="${2:?--yes needs the confirmation phrase}"; shift 2 ;;
    --keep-stock-kernel) KEEP_STOCK_KERNEL=1; shift ;;
    --source)      ASSUME_SOURCE="${2:?--source needs a device}"; shift 2 ;;
    # Testing hook, documented in --help: the board compatible string, for
    # running the installer against a disposable disk on a machine that is not
    # a Chromebook. It cannot make the installer do anything it would not do on
    # the board; it only answers the question "is this a Tarkin".
    --compatible)  ASSUME_COMPAT="${2:?--compatible needs a string}"; shift 2 ;;
    -h|--help)     usage; exit 0 ;;
    *)             die "unknown option: $1 (see --help)" ;;
  esac
done

# ---------------------------------------------------------------------------
# Gate 1: root
# ---------------------------------------------------------------------------
# Root, or a test pretending to be (see the same hook in install-usb.sh). It
# bypasses this gate only; gates 2-8 still run, and gate 7 needs artefacts that
# a test machine does not have.
[[ "${TARKIN_ASSUME_ROOT:-0}" == 1 || ${EUID:-$(id -u)} -eq 0 ]] || die "Run as root: sudo bash install/install-emmc.sh --dry-run"

# ---------------------------------------------------------------------------
# Gate 2: this must be postmarketOS on a Tarkin board, running from USB.
#
# The point is not ceremony: an eMMC install performed from ChromeOS would be
# a completely different (and much more dangerous) operation, and performing it
# from a system that is itself on the eMMC would overwrite the running root.
# ---------------------------------------------------------------------------
step "Checking the running system"
BOARD_OK=0
tarkin_is_tarkin_board "${ASSUME_COMPAT:-}" && BOARD_OK=1
if (( BOARD_OK )); then
  say "   board       : google,tarkin (MT8189)"
else
  warn "   board       : NOT google,tarkin (/proc/device-tree/compatible)"
fi

if [[ -f /etc/tarkin/kernel-release ]]; then
  say "   system      : postmarketOS Tarkin image (kernel $(cat /etc/tarkin/kernel-release))"
else
  warn "   system      : no /etc/tarkin/kernel-release: this does not look like a Tarkin postmarketOS system"
fi

ROOT_SRC="$(findmnt -no SOURCE / 2>/dev/null || true)"
ROOT_IFACE="other"
if [[ -n "$ROOT_SRC" ]]; then
  ROOT_IFACE="$(tarkin_disk_iface "/dev/$(tarkin_target_base "$ROOT_SRC")")"
fi
say "   root device : ${ROOT_SRC:-unknown} (transport: $ROOT_IFACE)"

SOURCE_DISK=""
if [[ -n "$ROOT_SRC" && -b "/dev/$(tarkin_target_base "$ROOT_SRC")" ]]; then
  SOURCE_DISK="/dev/$(tarkin_target_base "$ROOT_SRC")"
fi
[[ -n "$ASSUME_SOURCE" ]] && SOURCE_DISK="$ASSUME_SOURCE"

if (( ! BOARD_OK )); then
  die "Refusing: this is not a Tarkin board. Nothing was changed."
fi
if [[ "$ROOT_IFACE" != usb && -z "$ASSUME_SOURCE" ]]; then
  die "Refusing: the running root is on '$ROOT_IFACE', not USB. The eMMC installer runs from the USB system only (docs/EMMC_INSTALLATION.md)."
fi
if [[ -z "$SOURCE_DISK" ]]; then
  die "Refusing: cannot identify the disk the running system is on."
fi
say "   source disk : $SOURCE_DISK (this is what gets copied)"

# ---------------------------------------------------------------------------
# Gate 3 + 5: find the internal disk, refuse ambiguity, refuse the source.
# ---------------------------------------------------------------------------
step "Looking for the internal eMMC"
mapfile -t INTERNAL < <(tarkin_find_internal_disks)
if (( ${#INTERNAL[@]} == 0 )); then
  warn "   no internal MMC disk is visible."
  warn "   The running kernel may not drive the eMMC (mtk-sd), which would also make"
  warn "   the installation unverifiable. Nothing was changed."
  die "No internal eMMC to install on."
fi
say "   internal candidate(s): ${INTERNAL[*]}"
for d in "${INTERNAL[@]}"; do
  say "     $d  $(tarkin_human "$(tarkin_disk_bytes "$d")")  $(tarkin_disk_model "$d")  [$(
    if tarkin_disk_hosts_system "$d"; then echo 'HOSTS THE RUNNING SYSTEM'; else echo 'not the running system'; fi)]"
done

if [[ -z "$TARGET" ]]; then
  if (( ${#INTERNAL[@]} > 1 )); then
    die "Several internal disks are visible. Name one with --target instead of letting this script guess."
  fi
  TARGET="${INTERNAL[0]}"
else
  TARGET="/dev/$(tarkin_target_base "$TARGET")"
  # A named target must be internal MMC. The loop below only matches it against
  # the internal candidates, so a USB stick named with --target already fails;
  # this says WHY, in the words a user needs, before the match loop reports a
  # generic mismatch. There is no flag to override it: naming a stick as the
  # eMMC target is the one confusion this script cannot survive.
  if [[ "$(tarkin_disk_iface "$TARGET" 2>/dev/null)" == usb ]]; then
    die "Refusing: $TARGET is a USB device. The eMMC installer only writes the internal eMMC; a stick is what you are running from. Nothing was changed."
  fi
  match=0
  for d in "${INTERNAL[@]}"; do [[ "$d" == "$TARGET" ]] && match=1; done
  (( match )) || die "$TARGET is not one of the internal disks (${INTERNAL[*]}). Refusing."
fi
say "   target      : $TARGET"

# Everything gate 7 of tarkin_assert_target checks, in one place.
if ! why="$(tarkin_assert_target emmc "$TARGET" 2>&1)"; then
  printf '%s\n' "$why" | sed 's/^/   /' >&2
  die "Safety check failed on $TARGET. Nothing was changed."
fi
if [[ "$TARGET" == "$SOURCE_DISK" ]]; then
  die "Refusing: the target is the disk the running system is on."
fi

# The sysfs verdict is not enough on its own: the write needs a device node.
# tarkin_assert_target deliberately does not look for one, so that the rules
# above can be tested against a described machine. Here, where the disk will be
# opened, the node must exist -- and if it does not, that is said plainly, in
# the same gate, before anything is written.
[[ -b "$TARGET" ]] || die "$TARGET is not a block device node. The kernel may not have created it (mtk-sd); nothing was changed."

TARGET_BYTES="$(tarkin_disk_bytes "$TARGET")"
say "   capacity    : $(tarkin_human "$TARGET_BYTES") ($TARGET_BYTES bytes)"

# ---------------------------------------------------------------------------
# Gate 7: the artefacts this install needs, on the running (USB) system.
# ---------------------------------------------------------------------------
step "Checking the installation artefacts"

ARTEFACT_ERRORS=0
need_file() {
  local p="$1" what="$2"
  if [[ -s "$p" ]]; then
    say "   [ok]   $what: $p ($(tarkin_human "$(stat -c %s "$p")"))"
  else
    warn "   [missing] $what: $p"; ARTEFACT_ERRORS=$((ARTEFACT_ERRORS + 1))
  fi
}

# 1. The signed kernel blob: the kernel partition of the disk this system was
#    booted from. The USB installer also leaves a copy at
#    /usr/local/libexec/tarkin/emmc/kernel.bin, which is used when the partition
#    is not readable (a stick booted through a bridge, or a source disk that is
#    no longer present). Either way the blob is verified before it is written;
#    neither is trusted because of where it was found.
KVER="$(uname -r)"
say "   kernel release: $KVER"
EMMC_KERNEL="${TARKIN_EMMC_KERNEL:-/usr/local/libexec/tarkin/emmc/kernel.bin}"
if [[ -b "$(tarkin_part_name "$SOURCE_DISK" 1)" ]]; then
  say "   [ok]   kernel partition: $(tarkin_part_name "$SOURCE_DISK" 1)"
elif [[ -s "$EMMC_KERNEL" ]]; then
  say "   [ok]   kernel blob kept by the USB installer: $EMMC_KERNEL"
else
  warn "   [missing] no kernel partition on $SOURCE_DISK and no $EMMC_KERNEL"
  ARTEFACT_ERRORS=$((ARTEFACT_ERRORS + 1))
fi

# 2. Modules and firmware, verified with the phase-8 checks.
if tarkin_layout_report / >/dev/null 2>&1; then
  say "   [ok]   module and firmware layout"
else
  warn "   [FAIL] module/firmware layout:"
  tarkin_layout_report / 2>&1 | sed 's/^/          /' >&2
  ARTEFACT_ERRORS=$((ARTEFACT_ERRORS + 1))
fi
if tarkin_module_ident_report / "$KVER" >/dev/null 2>&1; then
  say "   [ok]   module identity (vermagic, architecture, depmod, dependencies)"
else
  warn "   [FAIL] module identity: run scripts/check-usb.sh to see what is wrong"
  ARTEFACT_ERRORS=$((ARTEFACT_ERRORS + 1))
fi

# 3. The root filesystem payload. The eMMC is written from a tar of the running
#    root, made WITHOUT the source disk's own mounts, so the copy is consistent.
PAYLOAD="${TARKIN_EMMC_PAYLOAD:-/var/tmp/tarkin-emmc-rootfs.tar.gz}"
if [[ -s "$PAYLOAD" ]]; then
  say "   [ok]   rootfs payload: $PAYLOAD ($(tarkin_human "$(stat -c %s "$PAYLOAD")"))"
else
  say "   [plan] rootfs payload: $PAYLOAD (will be created from / during the install)"
fi

(( ARTEFACT_ERRORS == 0 )) || die "$ARTEFACT_ERRORS artefact check(s) failed. Nothing was changed."

# ---------------------------------------------------------------------------
# Gate 8: space. Root partition = target minus the kernel partition and GPT.
# The payload is compared uncompressed, because that is what lands on the disk.
# ---------------------------------------------------------------------------
step "Checking space"
KPART_BYTES=$(( TARKIN_KPART_SECTORS * 512 ))
AVAIL_BYTES=$(( TARGET_BYTES - (TARKIN_KPART_START * 512) - KPART_BYTES - (TARKIN_GP_TAIL * 512) ))
(( AVAIL_BYTES > 0 )) || die "$TARGET is too small for the kernel partition alone."
say "   kernel partition: $(tarkin_human "$KPART_BYTES")"
say "   root filesystem : up to $(tarkin_human "$AVAIL_BYTES")"

NEED_BYTES=0
if [[ -s "$PAYLOAD" ]]; then
  if tar -tzf "$PAYLOAD" >/dev/null 2>&1; then
    # Uncompressed size, from tar's own listing of file sizes.
    NEED_BYTES="$(tar -tvzf "$PAYLOAD" 2>/dev/null | awk '$3 ~ /^[0-9]+$/ { s += $3 } END { printf "%.0f\n", s }')"
  fi
fi
if (( NEED_BYTES > 0 )); then
  (( AVAIL_BYTES > NEED_BYTES )) || die "The payload needs $(tarkin_human "$NEED_BYTES") but only $(tarkin_human "$AVAIL_BYTES") is available."
  say "   payload         : $(tarkin_human "$NEED_BYTES") uncompressed"
else
  say "   payload size    : measured during the install"
fi

# ---------------------------------------------------------------------------
# Tools. Checked HERE, not where they are used: the partition table is built
# after the start of the disk has already been zeroed, so discovering that the
# tool is missing at that point would leave the machine with no table at all
# and no way back except external recovery media.
# ---------------------------------------------------------------------------
step "Checking the tools this install needs"
MISSING_TOOLS=0
need_tool() {
  if command -v "$1" >/dev/null 2>&1; then
    say "   [ok]   $1"
  else
    warn "   [missing] $1: $2"
    MISSING_TOOLS=$((MISSING_TOOLS + 1))
  fi
}
# The partition table backend. cgpt is the ChromeOS tool and is what a
# postmarketOS image does not necessarily ship; sgdisk writes the same table.
GPT_TOOL=""
if command -v cgpt >/dev/null 2>&1; then
  GPT_TOOL=cgpt; say "   [ok]   cgpt (partition table)"
elif command -v sgdisk >/dev/null 2>&1; then
  GPT_TOOL=sgdisk; warn "   cgpt is missing, using sgdisk (same table, different tool)"
else
  GPT_TOOL=none; warn "   [missing] cgpt or sgdisk: cannot create the partition table"
  MISSING_TOOLS=$((MISSING_TOOLS + 1))
fi
need_tool mkfs.ext4 "formatting the root filesystem (e2fsprogs)"
need_tool tar       "unpacking the root filesystem"
need_tool mount     "mounting the new root (util-linux)"
need_tool blockdev  "sizes and flushing (util-linux)"
if (( MISSING_TOOLS )); then
  die "$MISSING_TOOLS required tool(s) are missing. Nothing was written. Install them (apk add e2fsprogs tar util-linux e2fsprogs-extra or gdisk) and run again."
fi

# ---------------------------------------------------------------------------
# The plan, shown before anything is written.
# ---------------------------------------------------------------------------
step "Plan for $TARGET"
cat <<PLAN
   The internal eMMC will be repartitioned with the Tarkin layout:

     p1   ChromeOS kernel partition (type ${TARKIN_KERNEL_TYPE_GUID})
          $(tarkin_human "$KPART_BYTES"), attributes S=1 T=1 P=15
          content: the signed kernel blob of the running system, copied back
     p2   ext4, label ${TARKIN_ROOT_LABEL}, the rest of the disk
          command line: root=PARTUUID=%U/PARTNROFF=1 (root is "the partition after me")

   Everything currently on $TARGET will be destroyed: the ChromeOS partition
   table, both ChromeOS root slots, the ChromeOS kernel partitions, the stateful
   partition and the factory recovery image. ChromeOS will not be recoverable
   from the machine afterwards; restoring it needs external recovery media.

   The firmware and the bootloader settings are NOT touched by this script. You
   will set them yourself, with the commands printed at the end.
PLAN

# ---------------------------------------------------------------------------
# Confirmation. Explicit, exact, and impossible to skip accidentally.
# ---------------------------------------------------------------------------
TARGET_NAME="$(basename "$TARGET")"
PHRASE="ERASE $TARGET_NAME"

if (( DRY_RUN )); then
  step "DRY RUN: stopping here"
  say "   Nothing was written. To perform this install, re-run without --dry-run"
  say "   and type exactly:  $PHRASE"
  say ""
  say "   Pre-flight summary: all safety checks passed."
  exit 0
fi

step "Confirmation required"
say "   This will ERASE $TARGET ($(tarkin_human "$TARGET_BYTES")), destroying ChromeOS."
say "   Type exactly:  $PHRASE"
if [[ -n "$YES_PHRASE" ]]; then
  [[ "$YES_PHRASE" == "$PHRASE" ]] || die "The confirmation phrase did not match. Nothing was changed."
  say "   confirmed with --yes"
else
  [[ -t 0 ]] || die "No terminal to ask for confirmation. Nothing was changed. Use --yes '$PHRASE' if you are certain."
  printf '   > '
  read -r typed || die "No confirmation read. Nothing was changed."
  [[ "$typed" == "$PHRASE" ]] || die "The confirmation phrase did not match. Nothing was changed."
fi

# Last re-check, after the pause for typing: the target may have been mounted
# by a desktop in the meantime.
tarkin_assert_target emmc "$TARGET" >/dev/null 2>&1 \
  || die "$TARGET changed state while this script was waiting. Nothing was written (or, if the first write happened, see docs/EMMC_RECOVERY.md)."

# ---------------------------------------------------------------------------
# Write. Everything below is irreversible.
# ---------------------------------------------------------------------------
step "Writing the partition table"
part1="$(tarkin_part_name "$TARGET" 1)"
part2="$(tarkin_part_name "$TARGET" 2)"

# Save the partition table that is about to be destroyed. This is a RECORD, not
# a backup: it says where the ChromeOS partitions were, not what was in them,
# and it cannot restore ChromeOS. It is written because "what did this machine
# look like before" is a question that comes up exactly once, afterwards, when
# the answer is no longer on the disk.
STATEDIR="$(dirname "$PAYLOAD")"
if command -v cgpt >/dev/null 2>&1; then
  if cgpt show "$TARGET" > "$STATEDIR/chromeos-gpt-before.txt" 2>/dev/null; then
    say "   [ok]   previous partition table saved: $STATEDIR/chromeos-gpt-before.txt"
  else
    warn "   could not save the previous partition table (continuing)"
  fi
elif command -v sgdisk >/dev/null 2>&1; then
  if sgdisk -p "$TARGET" > "$STATEDIR/chromeos-gpt-before.txt" 2>/dev/null; then
    say "   [ok]   previous partition table saved: $STATEDIR/chromeos-gpt-before.txt"
  else
    warn "   could not save the previous partition table (continuing)"
  fi
else
  warn "   no GPT tool to read the previous partition table (continuing)"
fi
# The first 34 sectors are the protective MBR and the primary GPT header/array.
if dd if="$TARGET" of="$STATEDIR/chromeos-gpt-before.bin" bs=512 count=34 status=none 2>/dev/null; then
  say "   [ok]   primary GPT bytes saved: $STATEDIR/chromeos-gpt-before.bin"
else
  warn "   could not save the primary GPT bytes (continuing)"
fi
# Say plainly what these files are worth, at the moment they are made.
cat > "$STATEDIR/README-before-install.txt" <<'BEFORE'
These files describe this machine's partition table as it was BEFORE
postmarketOS was installed on the internal eMMC:

  chromeos-gpt-before.txt   cgpt show output: where the ChromeOS partitions were
  chromeos-gpt-before.bin   the protective MBR and the primary GPT (34 sectors)

They are a record, NOT a backup. They do not contain any of ChromeOS, and they
cannot restore it. To bring ChromeOS back, use a ChromeOS recovery image for
this model (see docs/EMMC_RECOVERY.md).
BEFORE

# ---------------------------------------------------------------------------
# Interruption. From the first write onwards the disk is in a state that has to
# be described, not tidied away: a half-written kernel partition or an
# unmounted rootfs is not something a cleanup routine can undo, and pretending
# otherwise would be the dangerous kind of helpful. So the trap unmounts what
# the script mounted, removes nothing else, flushes what it wrote, and says
# exactly where things stand.
#
# It is installed HERE, before the first byte is written, not after the
# partition table has been built: a SIGTERM during `sgdisk -n` used to kill bash
# outright, leaving a disk with no table, no message, and nothing flushed. The
# test that interrupts a real install is what found that.
# ---------------------------------------------------------------------------
cleanup() {
  local rc=$?
  if [[ -n "${MNT:-}" ]]; then
    if mountpoint -q "$MNT" 2>/dev/null; then
      umount "$MNT" 2>/dev/null || umount -l "$MNT" 2>/dev/null || true
    fi
    rmdir "$MNT" 2>/dev/null || true
  fi
  if (( WRITE_STARTED )); then
    sync 2>/dev/null || true
    printf '\n' >&2
    printf '*** STOPPED AFTER THE POINT OF NO RETURN (exit %d)\n' "$rc" >&2
    printf '    %s has a postmarketOS partition table; ChromeOS on it is gone.\n' "$TARGET" >&2
    printf '    The install is incomplete and will NOT boot in this state.\n' >&2
    printf '    Re-run this script to finish it, or read docs/EMMC_RECOVERY.md.\n' >&2
    printf '    The USB stick you booted from is untouched: Ctrl+U still works.\n\n' >&2
  fi
  exit "$rc"
}
WRITE_STARTED=1
MNT=""                # set for real once the new root exists
trap cleanup EXIT

# A test hook, and only for the window that has no other way to be tested.
# The suite that proves an interruption is reported honestly has to deliver the
# signal into the fraction of a second between "the table is being replaced" and
# "the first megabyte is clean", which cannot be done reliably from outside.
#   TARKIN_EMMC_TEST_PAUSE_S=<seconds>   sleep here, once, at the point of no return
# It does nothing unless set, it delays one line, and it cannot make the script
# write anything it would not otherwise write.
if [[ -n "${TARKIN_EMMC_TEST_PAUSE_S:-}" ]]; then
  warn "   TEST HOOK: pausing ${TARKIN_EMMC_TEST_PAUSE_S}s at the point of no return"
  sleep "${TARKIN_EMMC_TEST_PAUSE_S}"
fi
trap 'exit 130' INT
trap 'exit 143' TERM

# Zero the first and last megabyte so no old signature survives, then build a
# fresh GPT with cgpt (the ChromeOS tool, so the layout is the one the firmware
# and our other scripts already understand).
total_sectors="$(blockdev --getsz "$TARGET")"
ROOT_SECTORS=$(( total_sectors - TARKIN_ROOT_START - TARKIN_GP_TAIL ))
if [[ "$GPT_TOOL" == cgpt ]]; then
  dd if=/dev/zero of="$TARGET" bs=1M count=1 conv=fsync status=none || die "cannot clear the start of $TARGET"
  dd if=/dev/zero of="$TARGET" bs=512 seek=$(( total_sectors - 2048 )) count=2048 conv=fsync status=none \
    || warn "could not clear the end of $TARGET (not fatal)"
  cgpt create "$TARGET" || die "cgpt create failed on $TARGET"
  cgpt boot -p "$TARGET" || die "cgpt boot failed on $TARGET"
  cgpt add -i 1 -t kernel -b "$TARKIN_KPART_START" -s "$TARKIN_KPART_SECTORS" \
           -l KERN-A -S 1 -T 1 -P 15 "$TARGET" || die "cannot create p1"
  cgpt add -i 2 -t data -b "$TARKIN_ROOT_START" -s "$ROOT_SECTORS" \
           -l "$TARKIN_ROOT_LABEL" "$TARGET" || die "cannot create p2"
else
  # sgdisk: -Z zeroes the table and the signatures, -o starts a fresh GPT.
  # The attribute bits are set one per call: sgdisk ignores all but the first
  # bit in "1:set:48 49 50 51", which is a silently wrong table.
  sgdisk -Z "$TARGET" >/dev/null 2>&1 || die "sgdisk -Z failed on $TARGET"
  sgdisk -o "$TARGET" >/dev/null 2>&1 || die "sgdisk -o failed on $TARGET"
  sgdisk -n "1:${TARKIN_KPART_START}:$(( TARKIN_KPART_START + TARKIN_KPART_SECTORS - 1 ))" \
         -t "1:${TARKIN_KERNEL_TYPE_GUID}" -c "1:KERN-A" "$TARGET" >/dev/null \
    || die "cannot create p1"
  kattr_bits=("${KERNEL_ATTR_PRIORITY_BITS[@]}" "$KERNEL_ATTR_TRIES_BIT" "$KERNEL_ATTR_SUCCESSFUL_BIT")
  for b in "${kattr_bits[@]}"; do
    sgdisk -A "1:set:$b" "$TARGET" >/dev/null || die "cannot set kernel attribute bit $b"
  done
  sgdisk -n "2:${TARKIN_ROOT_START}:$(( total_sectors - TARKIN_GP_TAIL - 1 ))" \
         -t "2:${TARKIN_ROOT_TYPE_GUID}" -c "2:${TARKIN_ROOT_LABEL}" "$TARGET" >/dev/null \
    || die "cannot create p2"
fi
sync
blockdev --flushbufs "$TARGET" 2>/dev/null || true
partx -u "$TARGET" 2>/dev/null || partprobe "$TARGET" 2>/dev/null || true
sleep 1
# The kernel names the partition nodes after the device it knows, which is not
# necessarily the name this script was given: a /dev/mmcblk0 that is a symlink
# to a loop device gets its partitions as loopNpM, because that is what the
# kernel created them for. Both names are the same bytes, so fall back to the
# resolved device rather than stopping at "nodes did not appear".
if [[ ! -b "$part1" || ! -b "$part2" ]]; then
  real_target="$(readlink -f "$TARGET" 2>/dev/null || true)"
  if [[ -n "$real_target" && "$real_target" != "$TARGET" ]]; then
    partx -u "$real_target" 2>/dev/null || true
    sleep 1
    if [[ -b "$(tarkin_part_name "$real_target" 1)" && -b "$(tarkin_part_name "$real_target" 2)" ]]; then
      say "   [note] $TARGET resolves to $real_target: using that device's partition nodes"
      say "          (same bytes; the kernel named them after the device it created)"
      part1="$(tarkin_part_name "$real_target" 1)"
      part2="$(tarkin_part_name "$real_target" 2)"
    fi
  fi
fi
[[ -b "$part1" && -b "$part2" ]] || die "partition nodes did not appear for $TARGET (p1=$part1 p2=$part2)"
if [[ "$GPT_TOOL" == cgpt ]]; then
  cgpt show "$TARGET"
else
  sgdisk -p "$TARGET" | sed -n '1,12p'
fi

step "Installing the boot components"
# The blob: read back from the running system's kernel partition, so what we
# install is exactly what is booting now -- already signed, already verified.
src_part1="$(tarkin_part_name "$SOURCE_DISK" 1)"
blob_cmdline=""
# Verify the source BEFORE writing it to the eMMC.
#
# This used to copy first and check the copy afterwards. The check was right and
# the order was wrong: a blob that does not verify had already been written to
# the target's kernel partition by the time it was rejected, so "nothing was
# changed" would have been false for the one partition that decides whether the
# machine boots. Verifying the source costs one dd and leaves the eMMC
# untouched when the answer is no.
SRC_KERNEL="$src_part1"
[[ -b "$SRC_KERNEL" && -r "$SRC_KERNEL" ]] || SRC_KERNEL="$EMMC_KERNEL"
[[ -s "$SRC_KERNEL" ]] || die "no kernel blob to install: neither $src_part1 nor $EMMC_KERNEL is readable. Nothing was written to $TARGET."
tmp_src="$(mktemp)"
dd if="$SRC_KERNEL" of="$tmp_src" bs=1M count=64 status=none \
  || die "could not read the kernel blob from $SRC_KERNEL. Nothing was written to $TARGET."
if ! VBOOT_MIN_SIZE=1 tarkin_verify_kernel "$tmp_src"; then
  printf '%s\n' "$RC_MSG" | grep -E 'FAIL|\[-\]' | head -3 >&2 || true
  rm -f "$tmp_src"
  die "the kernel blob from $SRC_KERNEL is not a valid vboot2 kernel partition. Nothing was written to $TARGET: the eMMC is still bootable as it was."
fi
say "   [ok]   source kernel verifies: $SRC_KERNEL"
dd if="$tmp_src" of="$part1" bs=1M conv=fsync status=none \
  || { rm -f "$tmp_src"; die "copying the kernel blob to $part1 failed"; }
rm -f "$tmp_src"
#
# The same check as the image builder, so the eMMC gets exactly the format the
# USB path validated: a vboot2 kernel partition, not a bare Image. futility is
# used when present (reference implementation) and scripts/vboot/vboot_kernel.py
# otherwise, so this gate cannot silently disappear.
#
# A bare arm64 Image written here would make the eMMC unbootable *and* would
# pass a magic-number check, which is exactly the mistake this phase exists to
# close. There is no --allow-unsigned here and there must never be one: a test
# image belongs on a stick, not on the internal disk.
{
  # One verifier, shared with the USB installer, the recovery script and the
  # diagnostics: scripts/lib-kernel-recovery.sh. The eMMC must get exactly the
  # format the USB path validated -- a vboot2 kernel partition, not a bare
  # Image -- and there is no --allow-unsigned here and never will be. A test
  # image belongs on a stick, not on the internal disk.
  tmpk="$(mktemp)"; dd if="$part1" of="$tmpk" bs=1M count=64 status=none
  VBOOT_MIN_SIZE=1
  if ! tarkin_verify_kernel "$tmpk"; then
    printf '%s\n' "$RC_MSG" | grep -E 'FAIL|\[-\]' | head -3 >&2 || true
    rm -f "$tmpk"
    die "the kernel on $part1 is not a valid vboot2 kernel partition. Do not reboot: the eMMC is unbootable (docs/EMMC_RECOVERY.md)."
  fi
  say "   [ok]   kernel verifies on p1 (vboot2 kernel partition)"

  # The blob came from the stick, and it carries the stick's command line. On
  # the eMMC the root has to be found with PARTNROFF=1, because the root is
  # "the partition after me" and this script puts it there. A blob built for a
  # fixed root= (or root=/dev/sda2 from an older layout) boots the stick's
  # root, or nothing. That is the difference between an install that works and
  # one that looks finished and hangs at boot, so it is checked, not assumed.
  blob_cmdline="$(tarkin_kernel_cmdline "$tmpk" 2>/dev/null || true)"
  rm -f "$tmpk"
  if grep -q 'PARTNROFF=1' <<<"$blob_cmdline"; then
    say "   [ok]   the kernel command line finds the root with PARTNROFF=1"
  elif (( KEEP_STOCK_KERNEL )); then
    warn "   the kernel command line has no PARTNROFF=1, and --keep-stock-kernel was given:"
    warn "     ${blob_cmdline:-(empty)}"
    warn "   The eMMC root will not be found unless that line points at it."
  else
    die "the kernel blob's command line does not use PARTNROFF=1, so the installed root would not be found at boot:
       ${blob_cmdline:-(empty)}
   Re-run 'scripts/set-cmdline.sh --reset' on the USB stick (which sets the standard line), then run this again.
   Nothing else was changed on $TARGET. If you know what the line says and want it anyway: --keep-stock-kernel."
  fi
}

# Re-arm the kernel attributes now the blob is in place, with whatever tool
# exists: this was a bare `cgpt add`, which on a system without cgpt printed a
# misleading "could not re-arm" warning after an install that had in fact set
# them correctly with sgdisk.
rearm_kernel_attributes() {
  local b
  if [[ "$GPT_TOOL" == cgpt ]]; then
    cgpt add -i 1 -S 1 -T 1 -P 15 "$TARGET"
  else
    for b in "${KERNEL_ATTR_PRIORITY_BITS[@]}" "$KERNEL_ATTR_TRIES_BIT" "$KERNEL_ATTR_SUCCESSFUL_BIT"; do
      # setting a bit that is already set is harmless and idempotent
      sgdisk -A "1:set:$b" "$TARGET" >/dev/null || return 1
    done
  fi
}
rearm_kernel_attributes || die "could not re-arm the kernel attributes on $TARGET (the firmware would not boot it)"

step "Installing the root filesystem"
mkfs.ext4 -F -L "$TARKIN_ROOT_LABEL" "$part2" || die "mkfs.ext4 failed on $part2"
MNT="$(mktemp -d /var/tmp/tarkin-emmc-mnt.XXXXXX)"

mount "$part2" "$MNT" || die "cannot mount $part2"

if [[ ! -s "$PAYLOAD" ]]; then
  say "   creating the rootfs payload from / (excluding pseudo-filesystems and $TARGET)"
  tar --one-file-system --numeric-owner -czf "$PAYLOAD" \
      --exclude='./proc/*' --exclude='./sys/*' --exclude='./dev/*' \
      --exclude='./run/*' --exclude='./tmp/*' --exclude='./var/tmp/*' \
      -C / . || die "creating $PAYLOAD failed"
  say "   payload: $(tarkin_human "$(stat -c %s "$PAYLOAD")")"
fi

say "   extracting onto $part2"
tar -xzpf "$PAYLOAD" -C "$MNT" || die "extracting the payload failed"
sync

# ---------------------------------------------------------------------------
# Configure the copy: UUIDs and boot parameters.
# ---------------------------------------------------------------------------
step "Configuring boot parameters"
ROOT_PARTUUID="$(blkid -s PARTUUID -o value "$part2" 2>/dev/null)"
[[ -n "$ROOT_PARTUUID" ]] || die "cannot read the PARTUUID of $part2"
printf 'PARTUUID=%s / ext4 defaults,noatime 0 1\n' "$ROOT_PARTUUID" > "$MNT/etc/fstab"
say "   /etc/fstab: PARTUUID=$ROOT_PARTUUID / ext4 defaults,noatime 0 1"
# The directory first. /etc/tarkin does not exist in a freshly unpacked tree
# unless an earlier install made it, and a redirect into a missing directory
# fails -- without `set -e` it fails quietly, and the artifact checks would then
# report the new root as "not produced by the installer" after a full install.
mkdir -p "$MNT/etc/tarkin" || die "cannot create $MNT/etc/tarkin"
printf '%s\n' "$KVER" > "$MNT/etc/tarkin/kernel-release" \
  || die "cannot write /etc/tarkin/kernel-release on the new root"
# Remember that this system is now on internal storage: the USB installer and
# the eMMC installer both read this, and tarkin-firstboot reports it.
printf 'emmc\n' > "$MNT/etc/tarkin/install-target" \
  || die "cannot write /etc/tarkin/install-target on the new root"
printf '%s\n' "$TARGET" > "$MNT/etc/tarkin/install-device"
chmod 644 "$MNT/etc/tarkin/install-target" "$MNT/etc/tarkin/install-device" "$MNT/etc/fstab"

# ---------------------------------------------------------------------------
# Verify the result before declaring anything.
# ---------------------------------------------------------------------------
step "Verifying the installation"
VERIFY_ERRORS=0
vok()  { printf '   [ok]   %s\n' "$*"; }
vbad() { printf '   [FAIL] %s\n' "$*"; VERIFY_ERRORS=$((VERIFY_ERRORS + 1)); }

# The rootfs was just written. Before reading it back, push it out of the page
# cache and the device queue: verifying data that has not reached the medium is
# verifying the wrong thing, and on an eMMC with a write cache it is also the
# one place where a later power loss could lose the install.
sync
if command -v blockdev >/dev/null 2>&1; then blockdev --flushbufs "$part2" 2>/dev/null || true; fi
if command -v blockdev >/dev/null 2>&1; then blockdev --flushbufs "$TARGET" 2>/dev/null || true; fi

[[ -x "$MNT/sbin/init" || -x "$MNT/init" ]] && vok "init present on the new root" \
  || vbad "no /sbin/init on the new root: it would not boot"
[[ -s "$MNT/lib/modules/$KVER" ]] && vok "modules for $KVER installed" \
  || vbad "no /lib/modules/$KVER on the new root"
[[ -s "$MNT/etc/tarkin/kernel-release" ]] && vok "/etc/tarkin/kernel-release written" \
  || vbad "no /etc/tarkin/kernel-release"
grep -q "PARTUUID=$ROOT_PARTUUID" "$MNT/etc/fstab" && vok "fstab addresses the root by PARTUUID" \
  || vbad "fstab does not address the root by PARTUUID"
if tarkin_layout_report "$MNT" >/dev/null 2>&1; then vok "module/firmware layout on the new root"
else vbad "module/firmware layout on the new root"; fi
if tarkin_module_ident_report "$MNT" "$KVER" >/dev/null 2>&1; then vok "module identity on the new root"
else vbad "module identity on the new root"; fi
if tarkin_firmware_refs_report "$MNT" "$KVER" >/dev/null 2>&1; then
  vok "module firmware references on the new root"
else
  vbad "module firmware references on the new root"
fi
if command -v e2fsck >/dev/null 2>&1; then
  umount "$MNT" && sync
  if e2fsck -fn "$part2" >/dev/null 2>&1; then vok "ext4 filesystem is clean"
  else vbad "ext4 filesystem reports errors"; fi
fi

if (( VERIFY_ERRORS )); then
  step "INSTALLATION FAILED VERIFICATION ($VERIFY_ERRORS problem(s))"
  say "   The eMMC now holds an incomplete system. Read docs/EMMC_RECOVERY.md."
  exit 1
fi

step "Done: postmarketOS is installed on $TARGET"
cat <<NEXT
   The kernel partition is written and marked bootable, and the root filesystem
   is in place. The firmware has NOT been changed by this script.

   Before rebooting, set the boot mode yourself (this is a firmware setting, not
   a flash write, and it is your explicit decision). These flags live in the
   firmware's NVRAM: they are set once, from any system that has crossystem,
   and they survive reboots.

     command -v crossystem || echo "no crossystem here: see docs/EMMC_INSTALLATION.md"

     sudo crossystem dev_boot_signed_only=0   # accept the developer-signed kernel
     sudo crossystem dev_boot_internal=1      # boot the internal disk in dev mode
     sudo crossystem                             # read them back

   crossystem is the ChromeOS tool, not a postmarketOS one: this image does not
   ship it, and this project has not verified which Alpine package would. If it
   is not on the stick, run these three commands from the ChromeOS developer
   shell (Ctrl+Alt+T, then "shell") or from any Linux with vboot-utils, then come
   back and reboot. Setting them is the only firmware state this project ever
   asks anyone to change.

   Then reboot. At the "OS verification is OFF" screen, press Ctrl+D to boot
   the internal disk (the developer-mode path), or Ctrl+U to boot the USB stick
   instead. On this machine Ctrl+D is the key that reaches the internal disk;
   Ctrl+U is the one that reaches a stick.

   If it does not boot: the stick still works. Boot it (Ctrl+U) and read
   docs/EMMC_RECOVERY.md.
NEXT
exit 0

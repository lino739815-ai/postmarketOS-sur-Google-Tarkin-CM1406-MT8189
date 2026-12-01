#!/bin/bash
# repack-kernel.sh - turn the recovered stock kernel into a bootable vboot
# partition for a Tarkin stick, and verify the result twice.
#
#   sudo bash scripts/chromeos/repack-kernel.sh --from DIR [options]
#   sudo bash scripts/chromeos/repack-kernel.sh --stock FILE [options]
#
# Options:
#   --from DIR      a directory produced by extract-kernel.sh (contains stock.bin)
#   --stock FILE    the stock kernel partition instead, if you saved it yourself
#   --out DIR       where to write kernel.bin and the report (default: --from dir)
#   --cmdline LINE  full command line to write (default: the Tarkin one)
#   --add "opt"     append one option to the default command line
#   --no-check      skip reading the result back (NOT for production; the
#                   installer never passes it)
#
# WHAT IT DOES
#
#   1. Takes the stock kernel partition (the FIT with the Tarkin DTB inside).
#   2. Repacks it with futility, keeping the body verbatim (--oldblob) and
#      replacing only the vblock and the config. That is why the DTB and the
#      overlays survive: they are never touched.
#   3. Signs it with the ChromeOS developer keys, --flags 0.
#   4. Verifies the result with the Phase 11 verifier, whose checks include the
#      preamble flags, the arm64 magic and the shape of the command line -- not
#      just "the signature parses".
#   5. Writes it out, reads it back from the file and verifies the read-back
#      again, comparing hashes, so a truncated write cannot pass.
#   6. Writes repack-report.txt with every hash, the format, and the verdicts.
#
# WHY --flags 0 IS NOT NEGOTIABLE
#
#   The reference project recorded that --flags 0x1 froze this board silently
#   right after "jumping to kernel". There is no override here and none should
#   be added: the failure it causes looks exactly like a dead stick.
#
# WHY THE CMDLINE IS THE REFERENCE'S, BYTE FOR BYTE
#
#   root=PARTUUID=%U/PARTNROFF=1 makes the firmware expand %U to the PARTUUID of
#   partition 1 (the one holding this kernel) and take the partition after it,
#   partition 2, as root. init=/sbin/init is Alpine's OpenRC. Everything else is
#   carried over from the stick that is known to boot this hardware.
#
# Exit codes: 0 built and verified, 1 refused or failed, 2 usage.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
# shellcheck source=../lib-chromeos.sh
. "$REPO_ROOT/scripts/lib-chromeos.sh"
# shellcheck source=../lib-kernel-recovery.sh
. "$REPO_ROOT/scripts/lib-kernel-recovery.sh"

FROM=""
STOCK=""
OUT=""
CMDLINE=""
ADD=()
READBACK=1

while [[ $# -gt 0 ]]; do
  case "$1" in
    --from)    FROM="${2:?--from needs a directory}"; shift 2 ;;
    --stock)   STOCK="${2:?--stock needs a file}"; shift 2 ;;
    --out)     OUT="${2:?--out needs a directory}"; shift 2 ;;
    --cmdline) CMDLINE="${2:?--cmdline needs a string}"; shift 2 ;;
    --add)     ADD+=("${2:?--add needs an option}"); shift 2 ;;
    --no-check) READBACK=0; shift ;;
    -h|--help) sed -n '2,44p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

die() { echo "[-] $*" >&2; exit 1; }

if [[ -n "$FROM" ]]; then
  [[ -d "$FROM" ]] || die "--from $FROM is not a directory"
  STOCK="${STOCK:-$FROM/stock.bin}"
  OUT="${OUT:-$FROM}"
elif [[ -n "$STOCK" ]]; then
  OUT="${OUT:-$(mktemp -d /var/tmp/tarkin-repack.XXXXXX)}"
else
  die "give --from DIR (from extract-kernel.sh) or --stock FILE"
fi
[[ -r "$STOCK" ]] || die "cannot read the stock kernel: $STOCK"
mkdir -p "$OUT" || die "cannot create $OUT"

# The command line.
if [[ -z "$CMDLINE" ]]; then
  CMDLINE="$TARKIN_DEFAULT_CMDLINE"
  for opt in ${ADD[@]+"${ADD[@]}"}; do
    case " $CMDLINE " in
      *" $opt "*) : ;;
      *) CMDLINE="$CMDLINE $opt" ;;
    esac
  done
fi
why="$(tarkin_cmdline_problem "$CMDLINE")"
[[ -z "$why" ]] || die "the command line is unusable: $why"

REPORT="$OUT/repack-report.txt"
exec > >(tee -a "$REPORT") 2>&1

echo "=== vboot kernel repack: $(date -u +%FT%TZ) ==="
echo "stock        : $STOCK ($(stat -c %s "$STOCK") bytes)"
echo "sha256       : $(sha256sum "$STOCK" | awk '{print $1}')"
echo "keyblock     : $KB"
echo "signing key  : $SK"
echo "flags        : 0 (hardcoded; 0x1 freezes this board)"
echo "command line : $CMDLINE"
echo

# Tools and keys are checked before anything is signed, and each missing item
# is named. "It did not work" is useless on a device with no package manager.
if ! tarkin_vboot_ready; then
  echo "[-] cannot repack: $RC_MSG"
  exit 1
fi

# ---------------------------------------------------------------------------
echo "== Inspecting the body before signing"
# A repack copies the body, so if the Tarkin FIT is not in this file, signing it
# only produces a well-formed partition that boots without a display, a
# keyboard or eMMC. Check now, not after writing it to a stick.
if ! bash "$HERE/inspect-fit.sh" "$STOCK" > "$OUT/body-report.txt" 2>&1; then
  echo "[-] the stock blob is not the Tarkin FIT:"
  sed 's/^/    /' "$OUT/body-report.txt"
  echo "[-] refusing to sign it. Nothing was written."
  exit 1
fi
grep -E 'kind|images|board DTB|overlays|\[ok\]|\[absent\]' "$OUT/body-report.txt" | sed 's/^/    /'
echo "  [ok] the body carries the Tarkin DTB and all five overlays"
echo

# ---------------------------------------------------------------------------
KERNEL="$OUT/kernel.bin"
echo "== Repacking and signing"
if ! newsize="$(tarkin_repack_kernel "$STOCK" "$KERNEL" "$CMDLINE")"; then
  # rc_last, not RC_MSG: the repack ran in a subshell, so an assignment to
  # RC_MSG inside it never reached this shell.
  echo "[-] repack failed: $(rc_last)"
  echo "[-] nothing was written to any device"
  exit 1
fi
echo "  [ok] repacked: $newsize bytes"
echo "       sha256 $(sha256sum "$KERNEL" | awk '{print $1}')"

# The signed partition must fit the kernel partition it goes into. On a stick
# built by install-usb.sh that is 64 MiB; going over it silently truncates.
if (( newsize > 64 * 1024 * 1024 )); then
  echo "[-] the signed kernel is $newsize bytes, larger than the 64 MiB kernel partition"
  exit 1
fi
echo

# ---------------------------------------------------------------------------
echo "== Verifying the signed result"
# VBOOT_MIN_SIZE=1 because this blob is the output of a repack, not a copy of a
# partition: keyblock + preamble + body is legitimately a few hundred kilobytes,
# and the 1 MiB floor would reject every good result. The floor exists for a
# blob READ FROM A PARTITION, where a short read is the failure to catch. The
# checks that matter here -- keyblock, preamble, body, FIT, command line -- all
# still run.
VBOOT_MIN_SIZE=1
tarkin_verify_kernel "$KERNEL"
vrc=$?
printf '%s\n' "$RC_MSG" > "$OUT/verify.txt"

# Read the command line back out of the signed blob. The config is written by
# futility into the vblock; if it did not land, the kernel would boot with
# ChromeOS' line and run the wrong init, which is a failure that looks like a
# hang. Comparing it to what was asked for is the only way to know.
back="$(tarkin_kernel_cmdline "$KERNEL" 2>/dev/null || true)"
echo "  command line read back: ${back:-(unreadable)}"
if [[ -n "$back" && "$back" != "$CMDLINE" ]]; then
  echo "[-] the command line in the signed blob is not the one that was asked for"
  echo "    asked : $CMDLINE"
  echo "    found : $back"
  exit 1
fi
if [[ -z "$back" ]]; then
  echo "  [warn] the command line could not be read back (futility verbose output"
  echo "         unavailable). The verifier above still checked the vblock, but"
  echo "         this one check did not run."
fi

case $vrc in
  0) echo "  [ok] verified (full: keyblock, preamble, body, flags, magic, cmdline)"
     VERIFY="full" ;;
  2) echo "  [ok] verified with futility only"
     echo "       $RC_MSG"
     VERIFY="futility-only" ;;
  *) echo "[-] the repacked kernel does NOT verify:"
     printf '%s\n' "$RC_MSG" | sed 's/^/    /'
     echo "[-] nothing was written to any device"
     exit 1 ;;
esac
echo

# ---------------------------------------------------------------------------
if (( READBACK )); then
  echo "== Reading the result back and verifying it again"
  # Write a copy, read it in, and compare: this is the check the reference
  # project added after a stick produced a good hash and a bad boot. Doing it on
  # a file here proves the file, not the stick's USB port -- the installer
  # repeats it on the device once written.
  RB="$OUT/kernel.readback.bin"
  cp "$KERNEL" "$RB"
  ksize="$(stat -c %s "$KERNEL")"
  rbsize="$(stat -c %s "$RB")"
  (( ksize == rbsize )) || { echo "[-] read-back is $rbsize bytes, expected $ksize"; exit 1; }
  if ! cmp -s "$KERNEL" "$RB"; then
    echo "[-] the read-back differs from what was written"
    exit 1
  fi
  tarkin_verify_kernel "$RB"
  rrc=$?
  if (( rrc == 1 )); then
    echo "[-] the read-back does not verify: $(rc_last)"
    exit 1
  fi
  echo "  [ok] read-back matches byte for byte and verifies again"
  rm -f "$RB"
  echo
fi

# ---------------------------------------------------------------------------
echo "== Format"
echo "  partition   : keyblock | preamble | body (FIT: kernel + DTB + overlays)"
echo "  algorithm   : RSA-2048 / SHA-256"
echo "  flags       : 0"
echo "  type GUID   : ${KERNEL_TYPE_GUID:-fe3a2a5d-4f32-41a7-b725-accc3285a309}"
echo "  size        : $newsize bytes (limit 64 MiB)"
echo "  stock       : $(sha256sum "$STOCK" | awk '{print $1}')"
echo "  signed      : $(sha256sum "$KERNEL" | awk '{print $1}')"
echo

cat > "$OUT/REPACK.txt" <<EOF
Repacked kernel partition
=========================
Built      : $(date -u +%FT%TZ)
Source     : $STOCK
Source sha : $(sha256sum "$STOCK" | awk '{print $1}')
Output     : $KERNEL
Output sha : $(sha256sum "$KERNEL" | awk '{print $1}')
Size       : $newsize bytes
Keyblock   : $KB
Signing key: $SK
Flags      : 0
Verified   : $VERIFY
Cmdline    : $CMDLINE

The body (kernel Image, mt8189-skywalker-tarkin DTB, five CM1406 overlays) was
copied verbatim from the stock partition by the repack, which passes the stock
blob as the old blob and keeps its body. Only the vblock and its config were replaced and re-signed.

This proves the partition is a well-formed vboot2 kernel partition signed with
the ChromeOS developer keys, with the expected flags and command line. It does
NOT prove the firmware will accept it: whether this board's GBB root key trusts
this subkey is a property of the machine. Nor does it prove anything boots.
EOF

echo "Next: install it on the stick with"
echo "  sudo bash install/install-usb.sh /dev/sdX   (it will repack this itself)"
echo "or write it directly to an existing stick's p1:"
echo "  sudo dd if=$KERNEL of=<the stick's p1> bs=1M conv=fsync"
echo
echo "Result: built and verified. Report: $REPORT"
exit 0

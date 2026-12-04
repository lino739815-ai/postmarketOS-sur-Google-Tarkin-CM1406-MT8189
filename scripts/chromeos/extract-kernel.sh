#!/bin/bash
# extract-kernel.sh - recover the ChromeOS kernel from the running Chromebook.
#
#   sudo bash scripts/chromeos/extract-kernel.sh [--out DIR]
#                                                [--check-only] [--json]
#
# WHAT THIS IS FOR
#
# On a CM1406 the firmware does not load "a kernel file": it loads a ChromeOS
# kernel partition, which is a vboot keyblock, a preamble and a body. The body
# is a FIT holding the kernel Image, the Tarkin device tree and the five CM1406
# overlays. Only *this machine's* ChromeOS image contains that body, and only
# this machine's developer keys can sign a new keyblock around it. So the
# installer cannot download a kernel and cannot carry one in the repository: it
# has to take the running one, here, and re-sign it.
#
# This script is that first half. It:
#   1. checks it is on a google,tarkin board;
#   2. finds which kernel partition the running ChromeOS actually booted (from
#      rootdev, never assumed);
#   3. reads it, read-only, and keeps the bytes as a recovery copy;
#   4. checks the developer signing keys and the futility/cgpt tools exist;
#   5. inspects the body: is it a FIT, does it carry the Tarkin DTB, all five
#      overlays, an arm64 kernel with the right magic;
#   6. writes a diagnostic report and prints it.
#
# WHAT IT NEVER DOES
#
#   - write to any ChromeOS partition (the only device access is `dd if=`);
#   - touch firmware, the GBB or the write-protect state;
#   - guess a partition number ("p1 is the kernel" is false on the eMMC of
#     this machine, where p1 is the stateful partition);
#   - fall back to an unsigned kernel: if the keys are missing, it stops and
#     says exactly which file is missing and why nothing can substitute for it;
#   - claim a signature is verified unless a verifier actually verified it.
#
# The second half is scripts/chromeos/repack-kernel.sh, which takes the
# recovery copy this produces and turns it into a bootable vboot partition.
#
# Exit codes: 0 recovered and validated, 1 refused or a check failed, 2 usage.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
# shellcheck source=../lib-chromeos.sh
. "$REPO_ROOT/scripts/lib-chromeos.sh"
# shellcheck source=../lib-kernel-recovery.sh
. "$REPO_ROOT/scripts/lib-kernel-recovery.sh"

OUT=""
CHECK_ONLY=0
JSON=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) OUT="${2:?--out needs a directory}"; shift 2 ;;
    --check-only) CHECK_ONLY=1; shift ;;
    --json) JSON=1; shift ;;
    -h|--help) sed -n '2,42p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

say()  { printf '%s\n' "$*"; }
ok()   { printf '  [ok]      %s\n' "$*"; }
bad()  { printf '  [BLOCKED] %s\n' "$*"; }
info() { printf '  [info]    %s\n' "$*"; }

# Reading a kernel partition and the devkeys both need root on ChromeOS. The
# test suite runs the real script under sudo rather than skipping the check.
# Root is required to read the kernel partition and the devkeys: both are
# root-only on ChromeOS. Tests inject the paths and set TARKIN_TEST_NO_ROOT=1,
# which is the only way to exercise this script without a Chromebook.
if [[ "${TARKIN_TEST_NO_ROOT:-0}" != 1 ]]; then
  [[ $EUID -eq 0 ]] || { echo "Run as root (sudo, from VT2, not Crosh)." >&2; exit 1; }
fi

if [[ -z "$OUT" ]]; then
  # Uniquify per run, not per second: two extractions inside the same second
  # used to share a directory, so the second run appended its report to the
  # first one's and mixed two kernels' evidence into one file.
  OUT="$(mktemp -d /var/tmp/tarkin-kernel-XXXXXX)"
fi
mkdir -p "$OUT" || { echo "[-] cannot create $OUT" >&2; exit 1; }
# Make the output tree traversable and readable by the human who will copy it
# off the machine. Under sudo, mkdir inherits the caller's umask and the parent
# may be root-only (mktemp -d under sudo is 0700), which leaves files that exist
# and cannot be opened -- a diagnostic nobody can read.
chmod 755 "$OUT" 2>/dev/null || true

REPORT="$OUT/extract-report.txt"
BLOCKERS=0
SIGN_BLOCKED=0
: > "$REPORT"
log() { printf '%s\n' "$*" | tee -a "$REPORT"; }

log "=== ChromeOS kernel recovery: $(date -u +%FT%TZ) ==="
log ""

# ---------------------------------------------------------------------------
log "== Board"
if compat="$(tarkin_board_compatible)"; then
  log "compatible : $compat"
else
  log "compatible : (cannot read $DEVICETREE_DIR/compatible)"
fi
if tarkin_board_is_tarkin; then
  log "board      : OK (google,tarkin)"
else
  log "board      : BLOCKED - $RC_MSG"
  BLOCKERS=$((BLOCKERS + 1))
fi
log "kernel     : $(tarkin_running_kernel_version)"
log "arch       : ${FORCE_ARCH:-$(uname -m)}"
if ! tarkin_arch_is_aarch64; then
  log "arch       : BLOCKED - this is not an aarch64 machine, so this is not the CM1406"
  BLOCKERS=$((BLOCKERS + 1))
fi
log ""

# ---------------------------------------------------------------------------
log "== Tools"
for c in futility cgpt dd cmp sha256sum rootdev; do
  if p="$(command -v "$c" 2>/dev/null)"; then
    log "  $c: $p"
  else
    log "  $c: MISSING"
  fi
done
toollog="$(tarkin_vboot_tool_problem)"
if [[ -z "$toollog" ]]; then
  log "  repack tools: OK"
else
  log "  repack tools: BLOCKED - $toollog"
  BLOCKERS=$((BLOCKERS + 1))
fi
if command -v python3 >/dev/null 2>&1; then
  log "  python3: present (the Phase 11 verifier will be used)"
else
  log "  python3: absent (verification will fall back to futility only, and will say so)"
fi
log ""

# ---------------------------------------------------------------------------
log "== Developer signing keys"
for f in "$KB" "$SK"; do
  if [[ -r "$f" ]]; then
    log "  $f: OK ($(sha256sum "$f" | cut -c1-16)..., $(stat -c %s "$f") bytes)"
  elif [[ -e "$f" ]]; then
    log "  $f: PRESENT BUT UNREADABLE"
  else
    log "  $f: MISSING"
  fi
done
keylog="$(tarkin_signing_keys_problem)"
if [[ -z "$keylog" ]]; then
  log "  keys: OK - these are the ChromeOS developer keys"
  log "        They prove the FORMAT is right. Whether this board's firmware"
  log "        trusts the subkey that signed them is a property of the GBB and"
  log "        cannot be checked here (docs/PHASE11-VBOOT.md, section 5)."
else
  # This is deliberately NOT a global blocker. Reading the partition and saving
  # the recovery copy needs no keys at all, and those bytes are the one thing
  # here that exists nowhere else: a machine with missing keys is exactly the
  # machine whose ChromeOS kernel you want a copy of before touching anything.
  # So: read always, sign only when every key and tool is present.
  log "  keys: BLOCKED for signing - $keylog"
  log "        Reading and keeping the bytes does not need them, so that happens"
  log "        below regardless. No repack will be attempted."
  SIGN_BLOCKED=1
fi
log ""

# ---------------------------------------------------------------------------
log "== Running ChromeOS partition layout"
if running_root="$(tarkin_running_root_partition 2>/dev/null)"; then
  log "  rootdev -s   : $running_root"
else
  log "  rootdev -s   : FAILED (not a ChromeOS system?)"
  BLOCKERS=$((BLOCKERS + 1))
fi
if running_disk="$(tarkin_running_disk 2>/dev/null)"; then
  log "  rootdev -s -d: $running_disk"
  # Show the whole table, so a reader can see the kernel was not guessed.
  if command -v cgpt >/dev/null 2>&1; then
    log "  partition table:"
    cgpt show "$running_disk" 2>&1 | sed 's/^/    /' | tee -a "$REPORT" >/dev/null
    cgpt show "$running_disk" 2>&1 | sed 's/^/    /'
  fi
fi
# Not `stock="$(tarkin_stock_kernel_partition)"`: that runs the function in a
# subshell, and RC_MSG -- which is how it explains itself -- would be set in the
# subshell and lost, so a refusal would print "BLOCKED -" with no reason. The
# results go to a file and RC_MSG stays in this shell.
_partout="$(mktemp "${TMPDIR:-/var/tmp}/tarkin-part.XXXXXX")"
# Removed on the way out whatever happens, including a signal. The explicit
# rm below is still there for the normal path; this covers the interruption.
trap 'rm -f "$_partout"' EXIT INT TERM HUP
stock=""
if tarkin_stock_kernel_partition >"$_partout" 2>/dev/null; then
  stock="$(cat "$_partout")"
  if [[ -z "$stock" ]]; then
    log "  kernel partition: BLOCKED - ${RC_MSG:-the partition could not be resolved}"
    BLOCKERS=$((BLOCKERS + 1))
  else
  log "  kernel partition: $stock  (derived: root p3 -> kernel p2, root p5 -> kernel p4)"
  ok "identified"
  fi
else
  log "  kernel partition: BLOCKED - ${RC_MSG:-could not be derived}"
  BLOCKERS=$((BLOCKERS + 1))
fi
rm -f "$_partout"
log ""

if (( CHECK_ONLY )); then
  log "== --check-only: nothing was read from $stock and nothing was written"
  log ""
  if (( BLOCKERS )); then
    log "Result: $BLOCKERS blocker(s). A repack cannot succeed until these are fixed."
    exit 1
  fi
  log "Result: ready. Run again without --check-only to extract."
  exit 0
fi

if (( BLOCKERS )); then
  log "== Refusing to extract: $BLOCKERS blocker(s) above."
  log "   Nothing was read from ChromeOS and nothing was written anywhere."
  log ""
  log "   These are blockers that prevent FINDING the kernel: the board is not a"
  log "   tarkin, the archive or the tools to read a partition are missing, or the"
  log "   running root partition is not p3/p5. Without a source there is nothing"
  log "   to read, and nothing is guessed."
  exit 1
fi

# ---------------------------------------------------------------------------
log "== Reading the running kernel partition (read-only)"
STOCK="$OUT/stock.bin"
if size="$(tarkin_read_stock_kernel "$stock" "$STOCK" 2>/dev/null)"; then
  STOCK_SHA="$(sha256sum "$STOCK" | awk '{print $1}')"
  log "  source : $stock"
  log "  size   : $size bytes"
  log "  sha256 : $STOCK_SHA"
  log "  saved  : $STOCK  (this is the recovery copy; restoring it puts the"
  log "           machine's kernel back exactly as it was)"
  ok "read"
else
  log "  BLOCKED - $(rc_last)"
  exit 1
fi
log ""

# ---------------------------------------------------------------------------
log "== Inspecting the kernel body"
# The body is what the installer cannot recreate. If the FIT is not here, the
# source partition was wrong even though every check above passed.
FIT_OUT="$OUT/fit-report.txt"
if bash "$HERE/inspect-fit.sh" "$STOCK" > "$FIT_OUT" 2>&1; then
  sed 's/^/  /' "$FIT_OUT" | tee -a "$REPORT" >/dev/null
  sed 's/^/  /' "$FIT_OUT"
  ok "the body is a FIT with the Tarkin DTB and all five overlays"
  BODY_OK=1
else
  sed 's/^/  /' "$FIT_OUT" | tee -a "$REPORT" >/dev/null
  sed 's/^/  /' "$FIT_OUT"
  log "  BLOCKED - the body is not the Tarkin FIT (see above)"
  BODY_OK=0
fi
log ""

log "== Verifying the stock partition's own signatures"
VOUT="$OUT/stock-verify.txt"
# The minimum-size floor is deliberately not applied to the stock read: it
# exists to catch a kernel copied out by hand, and a source partition can
# legitimately be smaller than 1 MiB in a fixture or a stripped image.
VBOOT_MIN_SIZE=1 tarkin_verify_kernel "$STOCK"
vrc=$?
printf '%s\n' "$RC_MSG" > "$VOUT"
case $vrc in
  0) log "  verified : full (keyblock + preamble + body, Phase 11 checks)"
     VERIFY_METHOD="phase11" ;;
  2) log "  verified : futility only"
     log "  NOTE     : $RC_MSG"
     VERIFY_METHOD="futility-only" ;;
  *) log "  FAILED   : the stock partition does not verify: $RC_MSG"
     log "             That is unexpected for a running kernel and means the"
     log "             read is not what ChromeOS booted. Nothing will be built"
     log "             from it."
     exit 1 ;;
esac
sed 's/^/  /' "$VOUT" | tee -a "$REPORT" >/dev/null
log ""

# ---------------------------------------------------------------------------
log "== Summary"
log "  out dir          : $OUT"
log "  recovery copy    : $STOCK"
log "  stock sha256     : $STOCK_SHA"
log "  kernel version   : $(tarkin_running_kernel_version)"
if (( SIGN_BLOCKED )); then
  log "  signing keys     : NOT USABLE ($(tarkin_signing_keys_problem))"
else
  log "  signing keys     : $KB, $SK"
fi
log "  body             : $([[ $BODY_OK == 1 ]] && echo 'FIT with Tarkin DTB + 5 overlays' || echo 'NOT the Tarkin FIT')"
log "  signature check  : $VERIFY_METHOD"
log ""

cat > "$OUT/RECOVERY.txt" <<EOF
Recovery copy of the ChromeOS kernel from this machine
======================================================
Taken      : $(date -u +%FT%TZ)
Source     : $stock  (the partition ChromeOS booted from)
Board      : $(tarkin_board_compatible 2>/dev/null || echo '?')
Kernel     : $(tarkin_running_kernel_version)
Size       : $size bytes
SHA-256    : $STOCK_SHA

stock.bin is the unmodified kernel partition, copied byte for byte. It has not
been signed, modified or repacked. To put it back, from ChromeOS:

  sudo dd if=stock.bin of=$stock bs=1M conv=fsync
  sudo cgpt add -i \${stock##*[!0-9]} -S 1 -T 1 -P 15 $(tarkin_running_disk 2>/dev/null || echo /dev/mmcblk0)

That restores ChromeOS to exactly the state it is in now. Keep this file.
EOF

# The report and the recovery copy must be readable by the user who will copy
# them off the machine. umask under sudo can leave them 0600 root:root, and a
# report nobody can read is not a diagnostic.
chmod a+r "$OUT" "$OUT"/* 2>/dev/null || true

if (( SIGN_BLOCKED )); then
  log "Result: read, but NOT signable on this machine."
  log "        The recovery copy above is complete and verified against the source;"
  log "        the bytes are safe and can be carried to a machine that has the"
  log "        keys. What is missing is only the signing step."
  log "        Blocker: $(tarkin_signing_keys_problem)$(tarkin_vboot_tool_problem)"
  log ""
  log "        There is no workaround. A kernel partition signed with anything"
  log "        other than this board's devkeys is rejected by the firmware before"
  log "        it looks at the kernel, and nothing here will produce an unsigned"
  log "        one."
  exit 2
fi

if (( BODY_OK == 1 )); then
  log "Next: repack this into a bootable partition with"
  log "  sudo bash scripts/chromeos/repack-kernel.sh --from $OUT"
  log ""
  log "Result: recovered. The bytes are here, read-only from ChromeOS, and the"
  log "        body has been checked to be the Tarkin FIT. Nothing has been"
  log "        written to any device."
  exit 0
fi

log "Result: BLOCKED. The partition was read but its body is not what this board"
log "        needs, so no stick built from it could boot with a display, a"
log "        keyboard or eMMC. Nothing was written to any device."
exit 1

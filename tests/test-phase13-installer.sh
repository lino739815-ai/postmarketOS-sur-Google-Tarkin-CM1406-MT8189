#!/bin/bash
# test-phase13-installer.sh - the single-command USB installer.
#
# Phase 13's contract: `sudo bash install/install-usb.sh` with no arguments
# finds the stick, explains what it can and cannot use, proves it can build a
# bootable kernel, asks once, and only then writes. This suite tests each of
# those promises against a fixture machine, and every refusal with a positive
# case, because a check that cannot fail is not a check.
#
# What is NOT tested here, and cannot be: writing to a real USB stick, booting
# the result, or whether the firmware accepts the signature. See
# docs/REPORT-PHASE13.md.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# shellcheck source=lib-fake-sysfs.sh
. "$HERE/lib-fake-sysfs.sh"

PASS=0; FAIL=0; SKIPPED=0
SKIP_ALL=0
SKIP_REASON=""
# A test fails if it returns non-zero OR if it called fail(). The second half is
# the lesson of phase 12: `x || fail "..."` followed by `return 0` used to be
# counted as a pass, and fifteen tests were passing for that reason alone.
t_run() {
  local name="$1"; shift
  if (( SKIP_ALL )); then
    SKIPPED=$((SKIPPED + 1))
    printf '  %-56s SKIPPED (%s)\n' "$name" "$SKIP_REASON"
    return 0
  fi
  rm -f "$TMP/.failed"
  # Both streams: fail() prints its reason to stdout, and stderr carries the
  # errors from the commands a test runs. Capturing only stderr gave an empty
  # reason for every failure, which is a diagnosis with the diagnosis removed.
  if "$@" >"$TMP/err" 2>&1 && [[ ! -e "$TMP/.failed" ]]; then
    PASS=$((PASS + 1)); printf '  %-56s ok\n' "$name"
  else
    FAIL=$((FAIL + 1)); printf '  %-56s FAILED\n' "$name"
    sed 's/^/      /' "$TMP/err" | head -14
    printf 'FAILURE|%s|%s\n' "$name" \
      "$(tr '\n' ' ' < "$TMP/err" | cut -c1-300)"
  fi
}
fail() { echo "$*"; : > "$TMP/.failed"; return 1; }

INSTALLER="$ROOT/install/install-usb.sh"
CHOOSER_LIB="$ROOT/scripts/lib-choose-usb.sh"
SELECT_LIB="$ROOT/scripts/lib-usb-select.sh"
PREFLIGHT_LIB="$ROOT/scripts/lib-preflight.sh"

# The chooser library is the real code, sourced the way the installer sources
# it. die() is defined here because the installer's version depends on its own
# state; the behaviour tested (message, non-zero exit) is the same one.
CHOOSER=". '$ROOT/scripts/lib-target.sh'; . '$SELECT_LIB'; . '$ROOT/scripts/lib-choose-usb.sh'"

# ---------------------------------------------------------------------------
# The fixture machine: an eMMC running ChromeOS, and one USB stick.
# ---------------------------------------------------------------------------
fake_machine() {
  local tag="${1:-base}"
  FX="$TMP/fx-$tag"
  rm -rf "$FX"
  fake_sysfs_init "$FX"
  FAKE_SYSFS_MI=16
  FAKE_SYSFS_MID=100
  # The internal eMMC, 32 GB, on the platform MMC controller. ChromeOS' root
  # (/dev/mmcblk0p3) and stateful are on it.
  fake_sysfs_add_disk "$FX" mmcblk0 31914983424 mmc "eMMC 5.1"
  # One USB stick, 8 GB.
  fake_sysfs_add_disk "$FX" sda 8000000000 usb "SanDisk Ultra"
  mkdir -p "$FX/devtree"
  printf 'google,tarkin\0mediatek,mt8189\0' > "$FX/devtree/compatible"
  printf 'Google Tarkin\0' > "$FX/devtree/model"
  mkdir -p "$FX/devkeys"
  : > "$FX/devkeys/kernel.keyblock"
  : > "$FX/devkeys/kernel_data_key.vbprivk"
  # A rootdev that answers both questions the way the real one does:
  #   rootdev -s     -> the root partition
  #   rootdev -s -d  -> the whole disk under it
  cat > "$FX/rootdev" <<'ROOTDEV'
#!/bin/bash
case "$*" in
  "-s -d") printf '/dev/mmcblk0\n' ;;
  "-s")    printf '/dev/mmcblk0p3\n' ;;
  *)       exit 1 ;;
esac
ROOTDEV
  chmod +x "$FX/rootdev"
}

# sel <script>: run a snippet with the selection library against the fixture.
sel() {
  TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" TARKIN_ROOTDISK=/dev/mmcblk0 \
    bash -c ". '$SELECT_LIB'; $1" 2>&1
}

# ---------------------------------------------------------------------------
# 1. Which disks are candidates
# ---------------------------------------------------------------------------
test_usb_stick_is_a_candidate() {
  fake_machine
  local out
  out="$(sel 'tarkin_usb_candidates')"
  [[ "$out" == "/dev/sda" ]] \
    || { fail "the stick was not offered as a candidate (got: ${out:-nothing})"; return 1; }
  return 0
}

test_emmc_is_never_a_candidate() {
  fake_machine
  local out
  out="$(sel 'tarkin_usb_candidates')"
  [[ "$out" != *mmcblk* ]] \
    || { fail "the internal eMMC was offered as a target: $out"; return 1; }
  # ...and it appears in the full list, with a reason, so the user can see that
  # it was found and deliberately skipped.
  local all
  all="$(sel 'tarkin_usb_list_all')"
  grep -q '^/dev/mmcblk0' <<<"$all" \
    || { fail "the eMMC is not shown in the disk list at all"; return 1; }
  grep -q 'naming of internal storage\|internal eMMC' <<<"$all" \
    || { fail "the eMMC is listed without a reason: $all"; return 1; }
  return 0
}

test_internal_nvme_is_refused() {
  fake_machine nvme
  fake_sysfs_add_disk "$FX" nvme0n1 500107862016 nvme "Samsung SSD"
  local why
  why="$(sel 'tarkin_usb_refusal /dev/nvme0n1')"
  [[ -n "$why" ]] || { fail "an internal NVMe disk produced no refusal"; return 1; }
  grep -qi 'usb' <<<"$why" || { fail "the refusal does not mention USB: $why"; return 1; }
  return 0
}

test_the_running_disk_is_worked_out_not_assumed() {
  # The refusal used to compare against $TARKIN_ROOTDISK, which nothing ever
  # set: the check could not fire, and an end-to-end test caught the installer
  # accepting the disk ChromeOS was running from. This asserts the value is
  # DERIVED, from rootdev and, failing that, from the mount table.
  fake_machine rootdisk
  local got
  got="$(TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" ROOTDEV="$FX/rootdev" \
        bash -c ". '$SELECT_LIB'; tarkin_root_disk" 2>&1)"
  [[ "$got" == "/dev/mmcblk0" ]] \
    || { fail "rootdev did not give the root disk (got: ${got:-nothing})"; return 1; }
  # Without rootdev, the mount table must answer instead.
  fake_sysfs_mount "$FX" "$(tr ' ' ':' < "$FX/sys/block/mmcblk0/mmcblk0p1/dev")" /
  got="$(TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" ROOTDEV=/nonexistent/rootdev \
        PATH=/usr/bin:/bin bash -c ". '$SELECT_LIB'; tarkin_root_disk" 2>&1)"
  [[ "$got" == "/dev/mmcblk0" ]] \
    || { fail "the mount table fallback did not find the root disk (got: ${got:-nothing})"; return 1; }
  return 0
}

test_the_running_disk_is_refused_even_if_it_is_usb() {
  # A stick you have booted from is still not a place to install to.
  fake_machine running
  # rootdev says ChromeOS runs from /dev/sda3, i.e. the disk IS /dev/sda.
  cat > "$FX/rootdev" <<'ROOTDEV'
#!/bin/bash
case "$*" in
  "-s -d") printf '/dev/sda\n' ;;
  "-s")    printf '/dev/sda3\n' ;;
  *)       exit 1 ;;
esac
ROOTDEV
  chmod +x "$FX/rootdev"
  TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" ROOTDEV="$FX/rootdev" \
    bash -c ". '$SELECT_LIB'; tarkin_usb_refusal /dev/sda" > "$TMP/o" 2>&1
  grep -q 'running from' "$TMP/o" \
    || { fail "the running disk was not refused: $(cat "$TMP/o")"; return 1; }
  return 0
}

test_a_mounted_disk_is_reported_as_mounted() {
  fake_machine mounted
  # sda1 mounted at /media/STICK. The major:minor must be the one the fixture
  # actually allocated for that partition -- reading it from sysfs is the point
  # of the fixture, and a hardcoded pair silently tests nothing.
  local mm
  mm="$(cat "$FX/sys/block/sda/sda1/dev")"
  fake_sysfs_mount "$FX" "${mm% *}:${mm#* }" "/media/STICK"
  local m
  m="$(sel 'tarkin_usb_mounts /dev/sda')"
  grep -q '/media/STICK' <<<"$m" \
    || { fail "a mounted stick was not reported as mounted: ${m:-nothing}"; return 1; }
  return 0
}

test_a_disk_with_holders_is_refused() {
  fake_machine holders
  mkdir -p "$FX/sys/block/sda/holders/dm-0"
  local why
  why="$(sel 'tarkin_usb_refusal /dev/sda')"
  grep -qi 'device-mapper\|RAID' <<<"$why" \
    || { fail "a disk with a device-mapper holder was not refused: ${why:-nothing}"; return 1; }
  return 0
}

test_a_partition_is_not_a_whole_disk() {
  fake_machine part
  local why
  why="$(sel 'tarkin_usb_refusal /dev/sda1')"
  grep -qi 'not a whole disk' <<<"$why" \
    || { fail "a partition was not refused as a whole-disk target: ${why:-nothing}"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# 2. The refusal messages
# ---------------------------------------------------------------------------
test_refusals_are_all_reported_not_just_the_first() {
  # A disk that is both mmcblk-named and on the mmc bus must say both things:
  # a user told only one of them fixes one thing and tries again.
  fake_machine multi
  local why n
  why="$(sel 'tarkin_usb_refusal /dev/mmcblk0')"
  n="$(grep -c . <<<"$why")"
  (( n >= 2 )) || { fail "only $n reason(s) given for the eMMC: $why"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# 3. The preflight gate
# ---------------------------------------------------------------------------
# preflight: run tarkin_preflight with the fixture and a given environment.
preflight() {
  TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" \
    DEVICETREE_DIR="$FX/devtree" ROOTDEV="$FX/rootdev" \
    FORCE_ARCH="${FORCE_ARCH:-aarch64}" FORCE_BOARD="${FORCE_BOARD:-0}" \
    bash -c ". '$ROOT/scripts/lib-kernel-recovery.sh'; . '$PREFLIGHT_LIB'; tarkin_preflight" 2>&1
}

test_preflight_refuses_a_wrong_board() {
  fake_machine board
  printf 'google,kukui\0mediatek,mt8183\0' > "$FX/devtree/compatible"
  local out; out="$(preflight)"
  grep -q 'not a google,tarkin' <<<"$out" \
    || { fail "a different board was not refused: $(tail -4 <<<"$out")"; return 1; }
  grep -q 'Preflight: [0-9]* problem' <<<"$out" \
    || { fail "the preflight did not report a failure count"; return 1; }
  return 0
}

test_preflight_refuses_a_foreign_architecture() {
  fake_machine arch
  local out; out="$(FORCE_ARCH=x86_64 preflight)"
  grep -q 'not an aarch64 machine' <<<"$out" \
    || { fail "a non-aarch64 machine was accepted: $(tail -4 <<<"$out")"; return 1; }
  return 0
}

test_preflight_names_missing_tools() {
  # A PATH with no futility: the preflight must name it and stop.
  fake_machine tools
  mkdir -p "$FX/bin"
  local t
  for t in bash rootdev cgpt crossystem dd blockdev blkid findmnt mountpoint \
           umount mount sync mkfs.ext4 bsdtar chroot unshare sha256sum awk sed \
           grep od cut tr stat mktemp curl dirname basename cat uname date \
           readlink sorted; do
    command -v "$t" >/dev/null 2>&1 && ln -sf "$(command -v "$t")" "$FX/bin/$t"
  done
  local out
  out="$(PATH="$FX/bin" TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" \
         DEVICETREE_DIR="$FX/devtree" ROOTDEV="$FX/rootdev" FORCE_ARCH=aarch64 \
         bash -c ". '$ROOT/scripts/lib-kernel-recovery.sh'; . '$PREFLIGHT_LIB'; tarkin_preflight" 2>&1)"
  [[ -n "$out" ]] || { fail "the preflight produced no output, so it did not run"; return 1; }
  grep -q 'missing command' <<<"$out" \
    || { fail "a missing tool was not named: $(tail -5 <<<"$out")"; return 1; }
  grep -q 'futility' <<<"$out" \
    || { fail "futility specifically was not named: $(grep 'missing' <<<"$out")"; return 1; }
  return 0
}

test_preflight_failure_means_nothing_is_written() {
  # The preflight is documented as read-only. Prove it: snapshot the fixture
  # before and after a failing run.
  fake_machine readonly
  local before after
  before="$(find "$FX" -type f | sort | xargs sha256sum 2>/dev/null | sha256sum)"
  preflight >/dev/null 2>&1 || true
  after="$(find "$FX" -type f | sort | xargs sha256sum 2>/dev/null | sha256sum)"
  [[ "$before" == "$after" ]] || { fail "the preflight modified the fixture machine"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# 4. The installer's own behaviour, end to end, with mocks
# ---------------------------------------------------------------------------
# The installer refuses to run without root and without a real Chromebook, so
# these tests exercise the parts that can be reached: argument handling, the
# refusal of a bad target, and the dry run's plan. Each asserts on OUTPUT as
# well as exit status, because "it failed" is not the same as "it said why".
# install_mock_tools: a bin directory where every tool the preflight checks
# exists. The stubs answer whatever is asked so the preflight passes; the disk
# rules are what the test is about, not the tools.
install_mock_tools() {
  mkdir -p "$FX/bin"
  local c
  for c in cgpt futility rootdev crossystem dd blockdev blkid findmnt mountpoint \
           umount mount sync mkfs.ext4 bsdtar chroot unshare sha256sum awk sed \
           grep od cut tr stat mktemp curl readlink; do
    command -v "$c" >/dev/null 2>&1 && ln -sf "$(command -v "$c")" "$FX/bin/$c"
  done
  # cgpt: a kernel type for the derived partition, so the source resolves.
  cat > "$FX/bin/cgpt" <<'CGPT'
#!/bin/bash
case "$*" in
  *"-t"*) printf 'fe3a2a5d-4f32-41a7-b725-accc3285a309\n' ;;
  *) exit 0 ;;
esac
CGPT
  chmod +x "$FX/bin/cgpt"
  printf '#!/bin/bash\nexit 0\n' > "$FX/bin/futility"; chmod +x "$FX/bin/futility"
  printf '#!/bin/bash\nprintf "/dev/mmcblk0p3\\n"\n' > "$FX/bin/rootdev"; chmod +x "$FX/bin/rootdev"
  printf '#!/bin/bash\ncase "$*" in *devsw_boot*) echo 1;; *dev_boot*) echo 0;; *) echo 0;; esac\n' > "$FX/bin/crossystem"; chmod +x "$FX/bin/crossystem"
  # The Alpine and postmarketOS mirrors are not reachable from a test; pretend
  # they answered, because this test is about disk targets, not the network.
  rm -f "$FX/bin/curl"
  cat > "$FX/bin/curl" <<'CURL'
#!/bin/bash
exit 0
CURL
  chmod +x "$FX/bin/curl" || true
}

run_installer() {
  sudo -n env TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" \
    DEVICETREE_DIR="$FX/devtree" ROOTDEV="$FX/rootdev" TMPDIR=/var/tmp \
    DEVKEYS_DIR="$FX/devkeys" FORCE_ARCH=aarch64 \
    PATH="$FX/bin:$PATH" bash "$INSTALLER" "$@" 2>&1
}

test_installer_refuses_the_emmc_by_name() {
  fake_machine emmc
  mkdir -p "$FX/bin"
  local out rc
  out="$(run_installer --dry-run /dev/mmcblk0)"; rc=$?
  (( rc != 0 )) || { fail "an explicit eMMC target was accepted"; return 1; }
  grep -qi 'internal' <<<"$out" \
    || { fail "the refusal does not say it is internal: $(tail -6 <<<"$out")"; return 1; }
  grep -q 'NOT been written' <<<"$out" \
    || { fail "the failure report does not say the stick was untouched"; return 1; }
  return 0
}

test_installer_refuses_a_partition_as_target() {
  fake_machine partarg
  install_mock_tools
  local out rc
  out="$(run_installer --dry-run /dev/sda1)"; rc=$?
  (( rc != 0 )) || { fail "a partition was accepted as the target"; return 1; }
  grep -qi 'not a whole disk\|is a partition' <<<"$out" \
    || { fail "the refusal does not explain the partition problem: $(tail -5 <<<"$out")"; return 1; }
  return 0
}

test_installer_explains_a_missing_device() {
  fake_machine nodev
  install_mock_tools
  local out rc
  out="$(run_installer --dry-run /dev/sdz)"; rc=$?
  (( rc != 0 )) || { fail "a nonexistent device was accepted"; return 1; }
  grep -q 'No such device' <<<"$out" \
    || { fail "the missing device was not named: $(tail -5 <<<"$out")"; return 1; }
  return 0
}

test_installer_help_lists_the_new_options() {
  local out
  out="$(bash "$INSTALLER" --help 2>&1)"
  local o
  for o in --select-only --fresh --yes --dry-run CONFIRM_ERASE; do
    grep -q -- "$o" <<<"$out" || { fail "--help does not document $o"; return 1; }
  done
  # and it must say that the preparation is automatic. Matched on a phrase that
  # cannot be split by the line wrapping, because a test that fails when a
  # sentence is re-wrapped is a test of the wrapping.
  tr '\n' ' ' <<<"$out" | tr -s ' ' \
    | grep -q 'do not need to run preflight-tarkin.sh' \
    || { fail "--help does not say the preparation is automatic"; return 1; }
  return 0
}


# ---------------------------------------------------------------------------
# 4b. The interactive choice, driven through a terminal
# ---------------------------------------------------------------------------
# ask_for_device reads the terminal, so these tests need one. `script` gives a
# pty; the answers are fed on stdin. Without a pty HAVE_TTY is 0 and the code
# takes a different branch, which is why the pty is not a convenience here.
have_pty() { command -v script >/dev/null 2>&1; }

ask() {   # ask <input> -> the function's stdout+stderr
  local input="$1"
  TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" TARKIN_ROOTDISK=/dev/mmcblk0 \
    HAVE_TTY=1 bash -c "$CHOOSER; ask_for_device" \
    <<<"$input" 2>&1
}

test_two_sticks_are_refused_not_guessed() {
  fake_machine two
  fake_sysfs_add_disk "$FX" sdb 16000000000 usb "Kingston DataTraveler"
  local out rc
  out="$(TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" TARKIN_ROOTDISK=/dev/mmcblk0 HAVE_TTY=1 \
        bash -c "$CHOOSER; ask_for_device" \
        <<<'/dev/sda' 2>&1)"; rc=$?
  (( rc != 0 )) || { fail "two candidate sticks were resolved automatically"; return 1; }
  grep -q 'does not guess' <<<"$out" \
    || { fail "the ambiguity was not explained: $(tail -4 <<<"$out")"; return 1; }
  # both must be named, so the next command can be typed without guessing again
  grep -q '/dev/sda' <<<"$out" && grep -q '/dev/sdb' <<<"$out" \
    || { fail "the candidate sticks were not both named"; return 1; }
  return 0
}

test_no_stick_is_refused_with_advice() {
  fake_machine nostick
  rm -rf "$FX/sys/block/sda"
  local out rc
  out="$(TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" TARKIN_ROOTDISK=/dev/mmcblk0 HAVE_TTY=1 \
        bash -c "$CHOOSER; ask_for_device" \
        </dev/null 2>&1)"; rc=$?
  (( rc != 0 )) || { fail "a machine with no stick produced a target anyway"; return 1; }
  grep -q 'No usable USB stick' <<<"$out" \
    || { fail "the absence of a stick was not explained: $(tail -4 <<<"$out")"; return 1; }
  return 0
}

test_declining_the_only_candidate_stops_the_install() {
  fake_machine decline
  local out rc
  out="$(TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" TARKIN_ROOTDISK=/dev/mmcblk0 HAVE_TTY=1 \
        bash -c "$CHOOSER; ask_for_device" \
        <<<'n' 2>&1)"; rc=$?
  (( rc != 0 )) || { fail "declining still produced a target"; return 1; }
  grep -q 'Nothing was written' <<<"$out" \
    || { fail "the refusal does not reassure the user: $(tail -3 <<<"$out")"; return 1; }
  return 0
}

test_accepting_the_only_candidate_picks_it() {
  # The positive case: without it, the three tests above would pass on a
  # function that always fails.
  fake_machine accept
  local out
  out="$(TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" TARKIN_ROOTDISK=/dev/mmcblk0 HAVE_TTY=1 \
        bash -c "$CHOOSER; ask_for_device" \
        <<<'y' 2>&1)"
  [[ "$out" == */dev/sda ]] \
    || { fail "accepting did not yield the stick: $(tail -4 <<<"$out")"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# 4c. The destructive confirmation
# ---------------------------------------------------------------------------
# A wrong answer here is the only thing between a typo and an erased stick, so
# it is tested as a unit: `confirm_target <answer> <device>` must accept only the
# exact path.
confirm_as() {
  local answer="$1" dev="$2"
  CONFIRM_ERASE="" HAVE_TTY=1 DEV="$dev" \
    bash -c "$CHOOSER; confirm_target" <<<"$answer" 2>&1
}

test_confirmation_accepts_the_exact_path() {
  local out rc
  out="$(confirm_as /dev/sda /dev/sda)"; rc=$?
  (( rc == 0 )) || { fail "the exact path was rejected: $out"; return 1; }
  return 0
}

test_confirmation_rejects_everything_else() {
  local a
  # Empty, a bare yes, a near-miss path, another disk, the wrong granularity.
  for a in "" "y" "Y" "yes" "/dev/sdb" "sda" "/dev/sda1" "/dev/sdaa"            "/dev/mmcblk0" "/dev/sda; rm -rf /"; do
    if confirm_as "$a" /dev/sda >/dev/null 2>&1; then
      fail "confirmation '$a' was accepted for /dev/sda"; return 1
    fi
  done
  # Surrounding whitespace is stripped by `read` before the comparison, so the
  # right path with a stray space is accepted. That is safe -- it still names
  # /dev/sda and nothing else -- and it is asserted so that the behaviour is a
  # decision rather than an accident.
  confirm_as " /dev/sda" /dev/sda >/dev/null 2>&1 \
    || { fail "the exact path with surrounding whitespace was rejected"; return 1; }
  return 0
}

test_confirmation_rejects_a_different_disk_in_confirm_erase() {
  local out rc
  out="$(CONFIRM_ERASE=/dev/sdb HAVE_TTY=1 DEV=/dev/sda bash -c "$CHOOSER; confirm_target" </dev/null 2>&1)"; rc=$?
  (( rc != 0 )) || { fail "CONFIRM_ERASE for another disk was accepted"; return 1; }
  grep -q 'CONFIRM_ERASE' <<<"$out" \
    || { fail "the mismatch does not name CONFIRM_ERASE: $(tail -3 <<<"$out")"; return 1; }
  return 0
}

test_confirmation_accepts_confirm_erase() {
  CONFIRM_ERASE=/dev/sda HAVE_TTY=1 DEV=/dev/sda bash -c "$CHOOSER; confirm_target" </dev/null >/dev/null 2>&1 \
    || { fail "a matching CONFIRM_ERASE was rejected"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# 5. Structure: no device is ever chosen automatically
# ---------------------------------------------------------------------------
test_no_automatic_target_choice() {
  # The one thing this installer must never do is pick a disk for the user.
  # Assert the absence of the shapes that would do it. The chooser is its own
  # file, so both are read: a rule stated in one and broken in the other is
  # exactly the sort of thing a single-file grep misses.
  local code
  code="$(sed 's/[[:space:]]*#.*$//' "$INSTALLER" "$CHOOSER_LIB")"
  # "DEV=${cands[0]}" or "DEV=$default" would be an automatic choice.
  if grep -nE 'DEV=("?\$\(?(cands|disks)\[0\]|"?\$default)' <<<"$code"; then
    fail "the installer assigns the target automatically"; return 1
  fi
  # The interactive path must exist and must read from the terminal.
  grep -q 'ask_for_device' <<<"$code" || { fail "there is no interactive device choice"; return 1; }
  grep -q 'read -r ans' <<<"$code" || { fail "the choice is never read from the terminal"; return 1; }
  return 0
}

test_confirmation_is_the_exact_path() {
  local code
  code="$(sed 's/[[:space:]]*#.*$//' "$INSTALLER" "$CHOOSER_LIB")"
  # Both the interactive confirmation and CONFIRM_ERASE must compare against
  # the full device path, not a number the user picks from a list.
  # The equality is what matters, not which side of the operator it was written
  # on: an earlier version compared with `!=` and the test asserted the operator
  # rather than the rule.
  grep -qE 'CONFIRM_ERASE:-\}" (==|!=) "\$DEV"' <<<"$code" \
    || { fail "CONFIRM_ERASE is not compared with the device path"; return 1; }
  grep -q 'confirmation" == "$DEV"' <<<"$code" \
    || { fail "the typed confirmation is not compared with the device path"; return 1; }
  # and the installer must actually call it, or the comparison is decoration
  grep -q '^confirm_target$\|confirm_target ||' "$INSTALLER" \
    || { fail "the installer never calls confirm_target"; return 1; }
  return 0
}

test_nothing_is_written_before_the_confirmation() {
  # Order, not content: in the file, the kernel preparation and the validation
  # must come before the first destructive command (release_stick / cgpt create).
  local prep conf destroy
  prep="$(grep -n 'tarkin_recover_kernel' "$INSTALLER" | head -1 | cut -d: -f1)"
  conf="$(grep -n '^confirm_target$' "$INSTALLER" | head -1 | cut -d: -f1)"
  destroy="$(grep -n 'cgpt create' "$INSTALLER" | head -1 | cut -d: -f1)"
  [[ -n "$prep" && -n "$conf" && -n "$destroy" ]] \
    || { fail "one of the three anchors is missing (prep=$prep conf=$conf destroy=$destroy)"; return 1; }
  (( prep < conf )) || { fail "the kernel is prepared after the confirmation"; return 1; }
  (( conf < destroy )) || { fail "the disk is written before the confirmation"; return 1; }
  return 0
}

test_every_preflight_check_precedes_the_write() {
  local pf destroy
  pf="$(grep -n 'tarkin_preflight ||' "$INSTALLER" | head -1 | cut -d: -f1)"
  destroy="$(grep -n 'cgpt create' "$INSTALLER" | head -1 | cut -d: -f1)"
  [[ -n "$pf" && -n "$destroy" ]] || { fail "anchors missing"; return 1; }
  (( pf < destroy )) || { fail "the preflight runs after the first write"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# 6. Failure reporting
# ---------------------------------------------------------------------------
test_failure_report_says_whether_the_stick_was_written() {
  local code
  code="$(sed 's/[[:space:]]*#.*$//' "$INSTALLER")"
  grep -q 'failure_report' <<<"$code" || { fail "there is no failure report"; return 1; }
  grep -q 'HAS been written to, partially' <<<"$code" \
    || { fail "the report cannot say the stick was partially written"; return 1; }
  grep -q 'NOT been written to' <<<"$code" \
    || { fail "the report cannot say the stick was untouched"; return 1; }
  # and it must never assert bootability of a failed install
  if grep -qi 'bootable' <<<"$(sed -n '/failure_report()/,/^}/p' <<<"$code")" \
     | grep -qv 'NOT bootable'; then
    fail "the failure report claims bootability"; return 1
  fi
  return 0
}

test_interruption_is_handled() {
  local code
  code="$(sed 's/[[:space:]]*#.*$//' "$INSTALLER")"
  grep -q "trap .* INT" <<<"$code" || { fail "SIGINT is not trapped"; return 1; }
  grep -q "trap .* TERM HUP" <<<"$code" || { fail "SIGTERM/SIGHUP are not trapped"; return 1; }
  return 0
}

test_success_message_separates_verified_from_unverified() {
  # The four-way split is a user-facing promise, so it is asserted in the text
  # the user actually sees.
  local out
  out="$(sed -n '/USB written:/,/^EOF/p' "$INSTALLER")"
  [[ -n "$out" ]] || { fail "no success message"; return 1; }
  grep -q 'NOT verified' <<<"$out" || { fail "the success message does not mark what is unverified"; return 1; }
  grep -q 'GBB root key' <<<"$out" \
    || { fail "the success message does not mention the firmware-trust caveat"; return 1; }
  grep -q 'never run on a CM1406\|ever run on a CM1406' <<<"$out" \
    || { fail "the success message does not say a physical boot was never tested"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# 7. The reference workflow is reproduced, not re-invented
# ---------------------------------------------------------------------------
test_the_installer_does_not_reimplement_the_repack() {
  # Phase 12 collapsed four copies of the repack into one function. A fifth
  # copy inside the installer would be the same mistake again.
  local code
  code="$(sed 's/[[:space:]]*#.*$//' "$INSTALLER")"
  if grep -qE 'vbutil_kernel +--repack' <<<"$code"; then
    fail "the installer calls futility --repack directly instead of the library"; return 1
  fi
  grep -q 'tarkin_recover_kernel' <<<"$code" \
    || { fail "the installer does not use the recovery library"; return 1; }
  return 0
}

test_the_installer_validates_the_fit_before_writing() {
  local code
  code="$(sed 's/[[:space:]]*#.*$//' "$INSTALLER")"
  grep -q 'inspect-fit.sh' <<<"$code" \
    || { fail "the installer never validates the kernel payload"; return 1; }
  # and that validation must come before the first write
  local fit destroy
  fit="$(grep -n 'inspect-fit.sh' "$INSTALLER" | head -1 | cut -d: -f1)"
  destroy="$(grep -n 'cgpt create' "$INSTALLER" | head -1 | cut -d: -f1)"
  (( fit < destroy )) || { fail "the FIT is validated after the disk is written"; return 1; }
  return 0
}

test_no_firmware_or_gbb_operations() {
  local f
  for f in "$INSTALLER" "$SELECT_LIB" "$PREFLIGHT_LIB"; do
    if grep -nE 'flashrom|gbb_set|write.protect|wp_screen|disable_wp' "$f" \
         | grep -v ':[0-9]*: *#' >/dev/null; then
      fail "${f##*/} touches firmware, the GBB or write protection"; return 1
    fi
  done
  return 0
}

# ---------------------------------------------------------------------------
echo "== phase 13: the single-command USB installer"

# The installer is run as root (sudo -n) against a fake /sys and fake /dev. A
# machine that cannot provide root cannot host this suite at all; say so once,
# and skip every test rather than letting them fail for the wrong reason -- and
# rather than letting the ones that do not touch /dev pass vacuously and give
# the suite the appearance of coverage it does not have here.
if ! sudo -n true 2>/dev/null; then
  SKIP_REASON="no passwordless sudo"
  SKIP_ALL=1
fi
(( SKIP_ALL )) && echo "   the installer suite needs root: $SKIP_REASON"

t_run "a USB stick is offered as a candidate"          test_usb_stick_is_a_candidate
t_run "the internal eMMC is never a candidate"         test_emmc_is_never_a_candidate
t_run "an internal NVMe disk is refused"               test_internal_nvme_is_refused
t_run "the root disk is derived, not assumed"          test_the_running_disk_is_worked_out_not_assumed
t_run "the running disk is refused even if USB"        test_the_running_disk_is_refused_even_if_it_is_usb
t_run "a mounted stick is reported as mounted"         test_a_mounted_disk_is_reported_as_mounted
t_run "a disk with holders is refused"                 test_a_disk_with_holders_is_refused
t_run "a partition is not a whole-disk target"         test_a_partition_is_not_a_whole_disk
t_run "all refusal reasons are reported"               test_refusals_are_all_reported_not_just_the_first

t_run "preflight refuses a different board"            test_preflight_refuses_a_wrong_board
t_run "preflight refuses a foreign architecture"       test_preflight_refuses_a_foreign_architecture
t_run "preflight names missing tools"                  test_preflight_names_missing_tools
t_run "preflight writes nothing"                       test_preflight_failure_means_nothing_is_written

t_run "installer refuses the eMMC by name"             test_installer_refuses_the_emmc_by_name
t_run "installer refuses a partition as target"        test_installer_refuses_a_partition_as_target
t_run "installer explains a missing device"            test_installer_explains_a_missing_device
t_run "--help documents the new behaviour"             test_installer_help_lists_the_new_options

t_run "two sticks are refused, not guessed"            test_two_sticks_are_refused_not_guessed
t_run "no stick is refused with advice"                test_no_stick_is_refused_with_advice
t_run "declining the only candidate stops it"          test_declining_the_only_candidate_stops_the_install
t_run "accepting the only candidate picks it"          test_accepting_the_only_candidate_picks_it
t_run "confirmation accepts the exact path"            test_confirmation_accepts_the_exact_path
t_run "confirmation rejects everything else"           test_confirmation_rejects_everything_else
t_run "CONFIRM_ERASE for another disk is refused"      test_confirmation_rejects_a_different_disk_in_confirm_erase
t_run "a matching CONFIRM_ERASE is accepted"           test_confirmation_accepts_confirm_erase

t_run "no target is ever chosen automatically"         test_no_automatic_target_choice
t_run "confirmation is the exact device path"          test_confirmation_is_the_exact_path
t_run "nothing is written before the confirmation"     test_nothing_is_written_before_the_confirmation
t_run "every preflight check precedes the write"       test_every_preflight_check_precedes_the_write

t_run "the failure report is honest"                   test_failure_report_says_whether_the_stick_was_written
t_run "interruption is handled"                        test_interruption_is_handled
t_run "success separates verified from unverified"     test_success_message_separates_verified_from_unverified

t_run "the repack is not re-implemented"               test_the_installer_does_not_reimplement_the_repack
t_run "the FIT is validated before writing"            test_the_installer_validates_the_fit_before_writing

test_no_entry_point_has_its_own_chooser() {
  # install.sh -> install/go.sh -> install-usb.sh. go.sh used to be a chooser of
  # its own: it listed /sys/block/sd*, made the FIRST disk the default and took
  # one prompt as the answer. That is a second, unaudited answer to "is this
  # disk safe to erase", and it defaults to a disk.
  #
  # A passthrough is the only version of this file that cannot drift, so the
  # rule is: it execs the installer and decides nothing.
  local go="$ROOT/install/go.sh"
  [[ -f "$go" ]] || { echo "install/go.sh is missing"; return 1; }
  grep -q 'exec bash "$HERE/install-usb.sh" "$@"' "$go" \
    || { echo "go.sh does not exec the installer with the arguments"; return 1; }
  # Comments are prose about what the file no longer does; strip them first, or
  # the explanation of the removal reads as the thing removed.
  local code bad
  code="$(sed 's/#.*//' "$go")"
  for bad in 'read -r -p' 'disks\[0\]' 'lsblk' 'cgpt' '/sys/block' 'CONFIRM_ERASE='; do
    grep -q -- "$bad" <<<"$code" \
      && { echo "go.sh still chooses for itself (found: $bad)"; return 1; }
  done
  return 0
}

test_the_entry_point_reaches_the_installer() {
  # --select-only is the one mode that lists and stops without writing: use it
  # to prove install.sh actually arrives at install-usb.sh with its arguments
  # intact, without needing a fixture machine.
  local out rc
  out="$(PATH="$TMP/bin:$PATH" bash "$ROOT/install.sh" --help 2>&1)"; rc=$?
  (( rc == 0 )) || { echo "install.sh --help exited $rc: $out"; return 1; }
  grep -q 'install-usb.sh' <<<"$out" \
    || { echo "install.sh --help did not show the installer's usage"; return 1; }
  return 0
}

t_run "no firmware, GBB or write-protect access"       test_no_firmware_or_gbb_operations
t_run "no entry point keeps its own disk chooser"      test_no_entry_point_has_its_own_chooser
t_run "install.sh reaches the installer"               test_the_entry_point_reaches_the_installer

echo
if (( SKIPPED )); then
  echo "== $((PASS + FAIL + SKIPPED)) test(s): $PASS passed, $FAIL failed, $SKIPPED skipped"
else
  echo "== $((PASS + FAIL)) test(s): $PASS passed, $FAIL failed"
fi
(( FAIL == 0 )) || exit 1
(( PASS > 0 )) || exit 77
exit 0

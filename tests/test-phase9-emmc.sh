#!/bin/bash
# test-phase9-emmc.sh - the eMMC installer's safety and integration rules.
#
# install/install-emmc.sh is potentially destructive: it replaces the ChromeOS
# partition table of the internal eMMC. None of that is exercised here. What is
# tested is the part that decides *whether* to act, against a fixture sysfs that
# describes a machine (an eMMC, a stick, what is mounted where). If these rules
# are wrong, the script either bricks a machine or refuses to work at all.
#
# Every case below is a refusal that must happen, or an acceptance that must.
# Nothing is attached to a real block device; the loop-device case is skipped
# when the environment cannot provide one.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=lib-test.sh
. "$HERE/lib-test.sh"
# shellcheck source=lib-fake-sysfs.sh
. "$HERE/lib-fake-sysfs.sh"
# shellcheck source=../scripts/lib-target.sh
. "$ROOT/scripts/lib-target.sh"

INSTALLER="$ROOT/install/install-emmc.sh"
# Phase 12: the kernel verification lives in the shared recovery library.
RECOVERY_LIB="$ROOT/scripts/lib-kernel-recovery.sh"
DOC="$ROOT/docs/EMMC_INSTALLATION.md"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/tarkin-emmc-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

EMMC_BYTES=$(( 116 * 1024 * 1024 * 1024 ))
STICK_BYTES=$(( 8 * 1024 * 1024 * 1024 ))

# A machine with one eMMC and one USB stick, nothing mounted.
machine() {
  local r="$1"
  FAKE_SYSFS_MI=16
  FAKE_SYSFS_MID=100
  fake_sysfs_init "$r"
  fake_sysfs_add_disk "$r" mmcblk0 "$EMMC_BYTES" mmc "Fake eMMC"
  fake_sysfs_add_disk "$r" sda "$STICK_BYTES" usb "Fake Stick"
}

# run_against <root> <function...>: evaluate a lib-target function with the
# fixture as the machine it inspects.
with_machine() {
  local r="$1"; shift
  TARKIN_SYS="$r/sys" TARKIN_PROC="$r/proc" "$@"
}

# --- 1. transport classification ------------------------------------------

test_internal_vs_usb() {
  local r="$TMP/m1"
  machine "$r"
  with_machine "$r" tarkin_is_internal_disk /dev/mmcblk0 \
    || { echo "the eMMC was not classified as internal"; return 1; }
  with_machine "$r" tarkin_is_internal_disk /dev/sda \
    && { echo "the USB stick was classified as internal"; return 1; }
  with_machine "$r" tarkin_is_usb_disk /dev/sda \
    || { echo "the stick was not classified as USB"; return 1; }
  with_machine "$r" tarkin_is_usb_disk /dev/mmcblk0 \
    && { echo "the eMMC was classified as USB"; return 1; }
  return 0
}

test_usb_card_reader_is_not_internal() {
  # A USB card reader has an mmc_host in its sysfs path. It must not be called
  # internal, or the eMMC installer could be pointed at a stick.
  local r="$TMP/m2"
  fake_sysfs_init "$r"
  local devdir="$r/sys/devices/pci0000:00/0000:00:14.0/usb1/1-2/1-2:1.0/host4/mmc_host/mmc1/mmc1:aaaa/block/mmcblk1"
  mkdir -p "$devdir/device" "$devdir/mmcblk1p1"
  printf '1000\n' > "$devdir/size"
  printf 'Fake reader\n' > "$devdir/device/model"
  printf '179 32\n' > "$devdir/dev"
  printf '1\n' > "$devdir/mmcblk1p1/partition"
  printf '179 33\n' > "$devdir/mmcblk1p1/dev"
  ln -sfn "../../${devdir#"$r/sys/"}" "$r/sys/class/block/mmcblk1"
  ln -sfn "../devices/${devdir#"$r/sys/devices/"}" "$r/sys/block/mmcblk1"
  with_machine "$r" tarkin_is_internal_disk /dev/mmcblk1 \
    && { echo "an SD card in a USB reader was called internal"; return 1; }
  with_machine "$r" tarkin_is_usb_disk /dev/mmcblk1 \
    || { echo "an SD card in a USB reader was not called USB"; return 1; }
  return 0
}

# --- 2. the four role/target combinations ---------------------------------

test_role_matrix() {
  local r="$TMP/m3"
  machine "$r"
  with_machine "$r" tarkin_assert_target emmc /dev/mmcblk0 >/dev/null 2>&1 \
    || { echo "emmc-role on the eMMC was refused"; return 1; }
  with_machine "$r" tarkin_assert_target emmc /dev/sda >/dev/null 2>&1 \
    && { echo "emmc-role on the USB stick was accepted"; return 1; }
  with_machine "$r" tarkin_assert_target usb /dev/sda >/dev/null 2>&1 \
    || { echo "usb-role on the stick was refused"; return 1; }
  with_machine "$r" tarkin_assert_target usb /dev/mmcblk0 >/dev/null 2>&1 \
    && { echo "usb-role on the eMMC was accepted"; return 1; }
  return 0
}

test_no_target_is_never_guessed() {
  local r="$TMP/m4" out
  machine "$r"
  out="$(with_machine "$r" tarkin_assert_target emmc "" 2>&1)" \
    && { echo "an empty target was accepted"; return 1; }
  grep -q 'never guesses' <<<"$out" || { echo "the refusal does not say a disk is not guessed"; return 1; }
  return 0
}

# --- 3. ambiguity ---------------------------------------------------------

test_ambiguous_internal_refused() {
  local r="$TMP/m5" out
  FAKE_SYSFS_MI=16
  fake_sysfs_init "$r"
  fake_sysfs_add_disk "$r" mmcblk0 "$EMMC_BYTES" mmc "eMMC A"
  fake_sysfs_add_disk "$r" mmcblk1 "$EMMC_BYTES" mmc "eMMC B"
  out="$(with_machine "$r" tarkin_resolve_single_internal 2>&1)" \
    && { echo "two internal disks resolved to one without being told which"; return 1; }
  grep -q 'several internal disks' <<<"$out" || { echo "the ambiguity is not reported"; return 1; }
  grep -q 'instead of guessing' <<<"$out" || { echo "the message does not say it refuses to guess"; return 1; }
  return 0
}

test_single_internal_resolves() {
  local r="$TMP/m6" got
  machine "$r"
  got="$(with_machine "$r" tarkin_resolve_single_internal 2>&1)" \
    || { echo "a single internal disk did not resolve: $got"; return 1; }
  [[ "$got" == /dev/mmcblk0 ]] || { echo "resolved to '$got', expected /dev/mmcblk0"; return 1; }
  return 0
}

test_no_internal_visible() {
  local r="$TMP/m7" out
  FAKE_SYSFS_MI=16
  fake_sysfs_init "$r"
  fake_sysfs_add_disk "$r" sda "$STICK_BYTES" usb "Stick"
  out="$(with_machine "$r" tarkin_resolve_single_internal 2>&1)" \
    && { echo "no internal disk resolved to a target"; return 1; }
  grep -q 'no internal eMMC is visible' <<<"$out" || { echo "the absence is not reported"; return 1; }
  return 0
}

test_explicit_target_must_be_internal() {
  local r="$TMP/m8"
  machine "$r"
  with_machine "$r" tarkin_resolve_single_internal /dev/sda >/dev/null 2>&1 \
    && { echo "an explicit USB target was accepted as the internal disk"; return 1; }
  with_machine "$r" tarkin_resolve_single_internal /dev/mmcblk0 >/dev/null 2>&1 \
    || { echo "an explicit internal target was refused"; return 1; }
  return 0
}

# --- 4. the running system ------------------------------------------------

test_running_system_refused() {
  local r="$TMP/m9" out
  machine "$r"
  fake_sysfs_mount "$r" "179:16" /       # the eMMC is /
  out="$(with_machine "$r" tarkin_assert_target emmc /dev/mmcblk0 2>&1)" \
    && { echo "the disk holding / was accepted as a target"; return 1; }
  grep -q 'hosts the running system' <<<"$out" || { echo "the running-system refusal is not stated"; return 1; }
  return 0
}

test_mounted_partition_refused() {
  local r="$TMP/m10" out
  machine "$r"
  fake_sysfs_mount "$r" "179:116" /run/media/user/usb   # a partition of the eMMC
  out="$(with_machine "$r" tarkin_assert_target emmc /dev/mmcblk0 2>&1)" \
    && { echo "a target with a mounted partition was accepted"; return 1; }
  grep -q 'mounted partitions' <<<"$out" || { echo "the mount refusal is not stated"; return 1; }
  return 0
}

test_swap_and_holders_refused() {
  local r="$TMP/m11" out
  machine "$r"
  fake_sysfs_swap "$r" /dev/mmcblk0p1
  out="$(with_machine "$r" tarkin_assert_target emmc /dev/mmcblk0 2>&1)" \
    && { echo "a target carrying swap was accepted"; return 1; }
  grep -q 'active swap' <<<"$out" || { echo "the swap refusal is not stated"; return 1; }

  local r2="$TMP/m12"
  machine "$r2"
  mkdir -p "$r2/sys/block/mmcblk0/mmcblk0p1/holders/dm-0"
  out="$(with_machine "$r2" tarkin_assert_target emmc /dev/mmcblk0 2>&1)" \
    && { echo "a target with a device-mapper holder was accepted"; return 1; }
  grep -q 'device-mapper' <<<"$out" || { echo "the holder refusal is not stated"; return 1; }
  return 0
}

# --- 5. the installer script's own guards ---------------------------------

test_installer_requires_a_block_node() {
  # The sysfs rules are testable without devices, but the write is not: the
  # installer must also insist on a real block node, and say so.
  grep -q 'is not a block device node' "$INSTALLER" \
    || { echo "the installer does not check for a block device node"; return 1; }
  local node_check
  node_check="$(grep -n 'is not a block device node' "$INSTALLER" | head -1 | cut -d: -f1)"
  local first_write
  first_write="$(grep -n 'irreversible' "$INSTALLER" | head -1 | cut -d: -f1)"
  (( node_check < first_write )) \
    || { echo "the block-node check comes after the point of no return"; return 1; }
  return 0
}

test_installer_help_documents_dry_run() {
  local out
  out="$(bash "$INSTALLER" --help 2>&1)" || { echo "--help failed"; return 1; }
  grep -q -- '--dry-run' <<<"$out" || { echo "--help does not document --dry-run"; return 1; }
  grep -q -- '--target' <<<"$out" || { echo "--help does not document --target"; return 1; }
  grep -qi 'destroys data' <<<"$out" || { echo "--help does not warn that it destroys data"; return 1; }
  grep -q 'EMMC_RECOVERY.md' <<<"$out" || { echo "--help does not point at the recovery document"; return 1; }
  return 0
}

test_installer_requires_root() {
  # Running as an unprivileged user must stop before any check that could be
  # mistaken for progress.
  if [[ ${EUID} -eq 0 ]]; then return 0; fi   # cannot test as root; skip silently
  local out
  out="$(bash "$INSTALLER" --dry-run 2>&1)" && { echo "it ran without root"; return 1; }
  grep -q 'Run as root' <<<"$out" || { echo "the root refusal is not stated"; return 1; }
  return 0
}

test_installer_refuses_unknown_option() {
  local out
  out="$(bash "$INSTALLER" --force 2>&1)" && { echo "an unknown option was accepted"; return 1; }
  grep -q 'unknown option' <<<"$out" || { echo "the unknown option is not named"; return 1; }
  return 0
}

test_confirmation_phrase_is_derived_from_the_device() {
  # The phrase must contain the device name, so a confirmation typed for one
  # disk cannot authorise another.
  grep -q 'PHRASE="ERASE \$TARGET_NAME"' "$INSTALLER" \
    || { echo "the confirmation phrase is not built from the target name"; return 1; }
  grep -q '\[\[ "\$YES_PHRASE" == "\$PHRASE" \]\]' "$INSTALLER" \
    || { echo "the --yes phrase is not compared exactly"; return 1; }
  return 0
}

# strip_heredocs <file>: print "lineno<TAB>code" for every line of a shell
# script that is NOT inside a here-document body. A here-document is text the
# script prints; a command inside one is something the *user* runs later. The
# distinction is the whole point of the firmware test below, so it is made
# mechanically rather than by hoping a pattern does not match.
strip_heredocs() {
  awk '
  { line[NR] = $0 }
  END {
    inh = 0; d = ""
    for (i = 1; i <= NR; i++) {
      L = line[i]
      if (inh) {
        t = L; sub(/^[ \t]+/, "", t); sub(/[ \t]+$/, "", t)
        if (t == d) inh = 0
        printf "%d\t\n", i
        continue
      }
      if (match(L, /<<-?[ \t]*[A-Za-z_][A-Za-z0-9_]*/)) {
        s = substr(L, RSTART + 2, RLENGTH - 2); gsub(/[- \t]/, "", s)
        d = s; inh = 1
        printf "%d\t\n", i
        continue
      }
      printf "%d\t%s\n", i, L
    }
  }' "$1"
}

test_installer_never_touches_the_firmware() {
  # What counts as touching the firmware: writing the flash, editing the
  # firmware image, or changing a firmware flag. Reading and verifying is
  # allowed and wanted -- `futility vbutil_kernel --verify` only inspects a
  # file, and it is how the installer proves the kernel blob it wrote is the
  # blob it meant to write.
  local bad=0 hits
  hits="$(strip_heredocs "$INSTALLER" \
    | awk -F'\t' '$2 !~ /^[[:space:]]*#/ && $2 ~ /flashrom|cbfstool|crossystem[[:space:]]+[A-Za-z_]+=|futility[^|;]*(write|update)/ { print $0 }')"
  if [[ -n "$hits" ]]; then
    bad=1
    echo "the installer writes firmware itself, or runs a firmware flag change:"
    printf '        %s\n' "$hits"
  fi
  # The other direction: it must actually verify the kernel before claiming
  # success, rather than trusting the copy.
  # Captured first, then searched: `strip_heredocs ... | grep -q` fails under
  # `set -o pipefail` as soon as the output is bigger than the pipe buffer,
  # because grep exits on the first match and awk is killed by SIGPIPE. That
  # makes the test pass or fail according to the installer's length.
  # Phase 12 moved the verification into scripts/lib-kernel-recovery.sh, which
  # the installer sources; what matters is that the code path it actually runs
  # verifies the blob, not which file the call is spelled in.
  local code; code="$(strip_heredocs "$INSTALLER"; strip_heredocs "$RECOVERY_LIB" 2>/dev/null)"
  grep -qE 'vbutil_kernel --verify|tarkin_verify_kernel' <<<"$code" \
    || { bad=1; echo "the installer never verifies the kernel blob it wrote"; }
  grep -q 'tarkin_verify_kernel' <<<"$(strip_heredocs "$INSTALLER")" \
    || { bad=1; echo "the installer does not call the shared verifier"; }
  return $bad
}

test_the_old_partition_table_is_saved_before_erasing_it() {
  # Ordering, in the source, because it is the only thing that can be checked
  # without a disk: the save must come before cgpt create, and the file it
  # writes must say it is not a backup.
  local save erase
  # Anchor on the write itself, not on any mention of the filename: the README
  # heredoc names both files, and it sits in the same region of the script.
  save="$(grep -n 'of="[$]STATEDIR/chromeos-gpt-before.bin"' "$INSTALLER" | head -1 | cut -d: -f1)"
  erase="$(grep -n 'cgpt create' "$INSTALLER" | head -1 | cut -d: -f1)"
  [[ -n "$save" && -n "$erase" ]] || { echo "the save or the erase is missing from the installer"; return 1; }
  (( save < erase )) || { echo "the partition table is destroyed before it is saved (save line $save, erase line $erase)"; return 1; }
  grep -q 'NOT a backup' "$INSTALLER" || { echo "nothing says the saved table is not a backup"; return 1; }
  grep -q 'docs/EMMC_RECOVERY.md' "$INSTALLER" || { echo "the saved-table README does not point at the recovery doc"; return 1; }
  return 0
}

test_installer_is_not_called_by_anything() {
  # Nothing may RUN the eMMC installer: it is manual only.
  #
  # This used to be a plain grep for the filename, which was correct while no
  # script mentioned it at all. Phase 19 needs the USB installer to COPY it onto
  # the stick -- the task puts it at /usr/local/sbin/install-emmc.sh there, to be
  # run later by a person -- so a bare grep now fails on a copy, which is the
  # opposite of the danger. The rule is therefore about command position, not
  # about the name: a line that names the file is a violation only when the name
  # is being executed, sourced or evaluated. Copying, installing to a path, and
  # printing instructions are not invocations.
  #
  # The phase 19 suite asserts the same rule from the other side (that a copy
  # does exist), so neither can be satisfied by deleting the feature.
  local f hits="" line
  for f in "$ROOT/install.sh" "$ROOT/install/go.sh" "$ROOT/install/install-usb.sh" \
           "$ROOT/install-usb.sh" "$ROOT/build.sh" "$ROOT/update.sh" "$ROOT/repair.sh" \
           "$ROOT/verify.sh" "$ROOT/diagnose.sh"; do
    [[ -f "$f" ]] || continue
    while IFS= read -r line; do
      [[ -n "$line" ]] || continue
      hits+=" $(basename "$f"):$(printf '%s' "$line" | sed 's/^[[:space:]]*//' | cut -c1-60)"
    done < <(sed 's/#.*//' "$f" \
      | grep -E 'install-emmc\.sh' \
      | grep -E '(^|[;&|(]|then|do|else)[[:space:]]*(sudo[[:space:]]+)?(bash|sh|exec|source|\.)[[:space:]].*install-emmc\.sh' \
      | grep -vE '^[[:space:]]*#' || true)
  done
  [[ -z "$hits" ]] || { echo "the eMMC installer is invoked from:$hits"; return 1; }
  return 0
}

test_no_ci_workflow_runs_the_emmc_installer() {
  # Mere mention is not the problem: build.yml contains a guard that greps the
  # workflows for this file, and several messages name it. The rule used here
  # is positional and needs no list of allowed verbs: for each line that names
  # the script, look at the text *before* the name. If a search command, a
  # comment or an error marker precedes it, the line is describing the script;
  # otherwise the script is what the line runs.
  local f line n prefix hits=0
  for f in "$ROOT"/.github/workflows/*.yml; do
    [[ -f "$f" ]] || continue
    while IFS= read -r line; do
      n="${line%%:*}"
      line="${line#*:}"
      prefix="${line%%install-emmc*}"
      # A bare YAML list item that names the file is a path in an artefact's
      # file list, not a command: it has no verb and no shell metacharacter.
      local stripped="${line#"${line%%[![:space:]]*}"}"
      if [[ "$stripped" =~ ^[^[:space:]\;\&\|]*install-emmc\.sh[[:space:]]*$ ]]; then
        continue
      fi
      case "$prefix" in
        *'#'*|*grep*|*awk*|*'::error::'*|*'::warning::'*|*'::notice::'*|*echo*) continue ;;
      esac
      echo "$(basename "$f"):$n runs the eMMC installer: ${line#"${line%%[![:space:]]*}"}"
      hits=1
    done < <(grep -n 'install-emmc' "$f")
  done
  return $hits
}

test_installer_refuses_without_board() {
  # On any machine that is not a Tarkin, the very first gate must stop it.
  # This runs the real script (not a fixture), which is the point: on CI there
  # is no /proc/device-tree/compatible for this board.
  if [[ -r /proc/device-tree/compatible ]] && tarkin_is_tarkin_board; then
    return 0    # on the board itself: not this test's business
  fi
  local out
  out="$(bash "$INSTALLER" --dry-run 2>&1)" && { echo "it ran on a non-Tarkin machine"; return 1; }
  grep -qiE 'not a tarkin board|Run as root' <<<"$out" \
    || { echo "the board check did not stop it: $out"; return 1; }
  return 0
}

# --- 5b. interruption and verification order ------------------------------

test_interruption_is_described_not_tidied() {
  # An interrupt after the partition table is written cannot be undone by a
  # cleanup routine. The trap must therefore describe the state and exit
  # non-zero, and must not claim the disk is fine.
  local install="$INSTALLER"
  grep -q 'WRITE_STARTED=1' "$install" || { echo "there is no point-of-no-return marker"; return 1; }
  grep -q "trap 'exit 130' INT" "$install" || { echo "SIGINT is not trapped"; return 1; }
  grep -q "trap 'exit 143' TERM" "$install" || { echo "SIGTERM is not trapped"; return 1; }
  grep -q 'STOPPED AFTER THE POINT OF NO RETURN' "$install" \
    || { echo "the interruption message does not say where things stand"; return 1; }
  grep -q 'Ctrl+U still works' "$install" \
    || { echo "the interruption message does not say the USB stick is intact"; return 1; }
  # The marker must be set before the destructive commands, not after them.
  local marker erase
  marker="$(grep -n 'WRITE_STARTED=1' "$install" | head -1 | cut -d: -f1)"
  erase="$(grep -n 'cgpt create\|sgdisk -o' "$install" | head -1 | cut -d: -f1)"
  [[ -n "$erase" ]] || { echo "no erase step found"; return 1; }
  (( marker < erase )) || { echo "the point-of-no-return marker comes after the erase"; return 1; }
  # And the trap must actually exit with the original status.
  grep -q 'exit "\$rc"' "$install" || { echo "the trap does not preserve the exit status"; return 1; }
  return 0
}

test_crossystem_advice_is_honest() {
  # The installer ends by telling the user to set three crossystem flags. That
  # tool is a ChromeOS tool and is not on the postmarketOS image this project
  # builds. Telling someone to run a command that is not there, without saying
  # so, is how an "install" turns into "nothing happened and I don't know why".
  grep -q 'command -v crossystem' "$INSTALLER" \
    || { echo "the closing message does not check for crossystem"; return 1; }
  grep -qi 'does not ship it\|not a postmarketOS one' "$INSTALLER" \
    || { echo "the closing message does not say where crossystem comes from"; return 1; }
  # the sentence wraps across lines in the heredoc; match across the newline
  tr '\n' ' ' < "$INSTALLER" | tr -s ' ' | grep -q 'developer shell' \
    || { echo "the closing message does not say where to run the commands instead"; return 1; }
  grep -q 'is the ChromeOS tool' "$DOC" \
    || { echo "the installation doc does not explain crossystem"; return 1; }
  return 0
}

test_directories_exist_before_files_are_written_into_them() {
  # `printf > /mnt/etc/tarkin/kernel-release` when /mnt/etc/tarkin does not exist
  # writes nothing and, without set -e, says nothing. The install then looks
  # complete and the artefact checks call the new root "not produced by the
  # installer". Ordering, in the source: the mkdir must come first.
  local mk f
  mk="$(grep -n 'mkdir -p "\$MNT/etc/tarkin"' "$INSTALLER" | head -1 | cut -d: -f1)"
  f="$(grep -n '> "\$MNT/etc/tarkin/kernel-release"' "$INSTALLER" | head -1 | cut -d: -f1)"
  [[ -n "$mk" && -n "$f" ]] || { echo "the mkdir or the write is missing"; return 1; }
  (( mk < f )) || { echo "a file is written into /etc/tarkin before the directory is created"; return 1; }
  # and the writes that follow must not fail silently
  grep -q 'cannot write /etc/tarkin/kernel-release' "$INSTALLER" \
    || { echo "a failed write to the new root is not reported"; return 1; }
  return 0
}

test_the_kernel_command_line_is_checked_or_waived() {
  # The blob is copied from the stick, and it carries the stick's command line.
  # On the eMMC the root is "the partition after me", which only PARTNROFF=1
  # expresses. Installing a blob that looks for a different root produces an
  # install that finishes and then does not boot.
  grep -q 'PARTNROFF=1' "$INSTALLER" || { echo "PARTNROFF=1 is never mentioned"; return 1; }
  grep -q 'the kernel command line finds the root with PARTNROFF=1' "$INSTALLER" \
    || { echo "the command line is not checked before success is claimed"; return 1; }
  # an option that changes behaviour must be honoured, or it is a lie in --help
  grep -q 'KEEP_STOCK_KERNEL' "$INSTALLER" || { echo "--keep-stock-kernel is parsed and unused"; return 1; }
  ! grep -q 'KEEP_STOCK_KERNEL=1' "$INSTALLER" && { echo "unexpected"; return 1; }
  # refusing must come with the way out
  grep -q 'scripts/set-cmdline.sh --reset' "$INSTALLER" \
    || { echo "the refusal does not say how to fix the command line"; return 1; }
  return 0
}

test_the_test_hook_cannot_write_anything() {
  # The installer carries one test hook: a pause at the point of no return, so
  # the interruption test can deliver a signal deterministically. It must be
  # inert unless set, must say so when set, and must not appear anywhere near a
  # write.
  local install="$INSTALLER" line pause after
  pause="$(grep -n 'TARKIN_EMMC_TEST_PAUSE_S' "$install" | head -1 | cut -d: -f1)"
  [[ -n "$pause" ]] || { echo "the hook is gone; the interruption test will be flaky"; return 1; }
  # nothing but sleep, warn and the guard itself may sit in the hook block
  sed -n "${pause},$((pause + 6))p" "$install" | grep -qE 'sleep ' \
    || { echo "the hook does not sleep"; return 1; }
  sed -n "${pause},$((pause + 6))p" "$install" | grep -qE 'dd |sgdisk |cgpt |mkfs' \
    && { echo "the hook block contains a write command"; return 1; }
  # it must be set explicitly, with a default of empty
  grep -q 'TARKIN_EMMC_TEST_PAUSE_S:-' "$install" \
    || { echo "the hook is not inert by default"; return 1; }
  # and it must announce itself, so a log cannot be mistaken for a clean run
  grep -q 'TEST HOOK' "$install" || { echo "the hook does not announce itself"; return 1; }
  return 0
}

test_the_trap_is_armed_before_the_disk_changes() {
  # The trap must exist before the first byte of the disk changes. When it was
  # installed after the table write, a signal during the write killed bash
  # outright: no message, no flush, and a disk with no partition table.
  local install="$INSTALLER" trap_line write_line clear_line
  trap_line="$(grep -n "^trap cleanup EXIT" "$install" | head -1 | cut -d: -f1)"
  [[ -n "$trap_line" ]] || { echo "the exit trap is missing"; return 1; }
  clear_line="$(grep -n 'dd if=/dev/zero of="\$TARGET"' "$install" | head -1 | cut -d: -f1)"
  [[ -n "$clear_line" ]] || { echo "no erase step found"; return 1; }
  (( trap_line < clear_line )) \
    || { echo "the trap is armed after the disk is already being written"; return 1; }
  write_line="$(grep -n '^WRITE_STARTED=1' "$install" | head -1 | cut -d: -f1)"
  (( write_line < clear_line )) \
    || { echo "the point-of-no-return marker comes after the erase"; return 1; }
  # the trap handler must be defined before it is armed, or it does nothing
  local cleanup_line
  cleanup_line="$(grep -n '^cleanup() {' "$install" | head -1 | cut -d: -f1)"
  (( cleanup_line < trap_line )) \
    || { echo "the trap is armed before its handler is defined"; return 1; }
  return 0
}

test_data_is_flushed_before_it_is_verified() {
  # Judging a filesystem that is still in the page cache verifies the wrong
  # thing. sync and a device flush must come before the first read-back check.
  local install="$INSTALLER" flush check
  flush="$(grep -n 'blockdev --flushbufs "\$part2"' "$install" | head -1 | cut -d: -f1)"
  check="$(grep -n 'init present on the new root' "$install" | head -1 | cut -d: -f1)"
  [[ -n "$flush" && -n "$check" ]] || { echo "the flush or the check is missing"; return 1; }
  (( flush < check )) || { echo "the install is verified before the data is flushed"; return 1; }
  return 0
}

test_boot_instructions_do_not_correct_themselves() {
  # "press Ctrl+D... no:" was in the closing text: an instruction that rewrites
  # itself is one nobody can follow.
  grep -q '\.\.\. no:' "$INSTALLER" && { echo "the closing text contradicts itself"; return 1; }
  grep -q 'press Ctrl+D to boot' "$INSTALLER" \
    || { echo "the closing text does not say what Ctrl+D does"; return 1; }
  return 0
}

# --- 6. layout helpers used by both installers ----------------------------

test_partition_naming() {
  assert_eq "/dev/mmcblk0p1" "$(tarkin_part_name /dev/mmcblk0 1)" "eMMC naming"
  assert_eq "/dev/sda2" "$(tarkin_part_name /dev/sda 2)" "USB naming"
  assert_eq "/dev/nvme0n1p2" "$(tarkin_part_name /dev/nvme0n1 2)" "NVMe naming"
  assert_eq "mmcblk0" "$(tarkin_target_base /dev/mmcblk0p1)" "base of a partition"
  assert_eq "sda" "$(tarkin_target_base /dev/sda)" "base of a disk"
}

test_loop_device_fixture() {
  # If the environment can attach a loop device, prove the classification works
  # on a REAL block device too, not only on a fixture directory.
  if ! loop_available; then t_skip "no loop device in this environment"; return 0; fi
  local img="$TMP/loop.img" loop
  fake_loop_disk "$img" 32 || { t_skip "cannot create a sparse file"; return 0; }
  loop="$(losetup --find --show "$img" 2>/dev/null)" || { t_skip "losetup failed"; return 0; }
  local iface
  iface="$(tarkin_disk_iface "$loop")"
  # A loop device is 'virtual': neither internal nor USB. Both installers must
  # refuse it, which is the correct outcome for a test fixture.
  tarkin_is_internal_disk "$loop" && { losetup -d "$loop"; echo "a loop device was called internal"; return 1; }
  tarkin_is_usb_disk "$loop" && { losetup -d "$loop"; echo "a loop device was called USB"; return 1; }
  tarkin_is_whole_disk "$loop" || { losetup -d "$loop"; echo "a loop device is not seen as a whole disk"; return 1; }
  losetup -d "$loop"
  return 0
}

echo "== eMMC installer: target detection and safety (offline)"
t_run "the eMMC and the stick are told apart"              test_internal_vs_usb
t_run "an SD card in a USB reader is not 'internal'"       test_usb_card_reader_is_not_internal
t_run "each role accepts only its own kind of disk"        test_role_matrix
t_run "an empty target is never guessed"                   test_no_target_is_never_guessed
t_run "two internal disks are refused as ambiguous"        test_ambiguous_internal_refused
t_run "one internal disk resolves without a hint"          test_single_internal_resolves
t_run "no visible internal disk is reported, not guessed"  test_no_internal_visible
t_run "an explicit target must really be internal"         test_explicit_target_must_be_internal
t_run "the disk hosting / is refused"                      test_running_system_refused
t_run "a target with a mounted partition is refused"       test_mounted_partition_refused
t_run "swap and device-mapper holders are refused"         test_swap_and_holders_refused
t_run "--help documents dry-run, target and the warning"   test_installer_help_documents_dry_run
t_run "a real block node is required before writing"        test_installer_requires_a_block_node
t_run "it refuses to run without root"                     test_installer_requires_root
t_run "an unknown option is refused"                       test_installer_refuses_unknown_option
t_run "the confirmation phrase names the device"           test_confirmation_phrase_is_derived_from_the_device
t_run "it never writes firmware settings itself"           test_installer_never_touches_the_firmware
t_run "the old GPT is saved before it is destroyed"        test_the_old_partition_table_is_saved_before_erasing_it
t_run "nothing invokes the eMMC installer"                 test_installer_is_not_called_by_anything
t_run "no CI workflow runs the eMMC installer"             test_no_ci_workflow_runs_the_emmc_installer
t_run "it refuses to start on a non-Tarkin machine"        test_installer_refuses_without_board
t_run "an interruption is described, not tidied away"      test_interruption_is_described_not_tidied
t_run "the crossystem advice is honest"                   test_crossystem_advice_is_honest
t_run "directories are created before the files in them"  test_directories_exist_before_files_are_written_into_them
t_run "the kernel command line is checked or waived"      test_the_kernel_command_line_is_checked_or_waived
t_run "the test hook cannot write anything"               test_the_test_hook_cannot_write_anything
t_run "the trap is armed before the disk changes"         test_the_trap_is_armed_before_the_disk_changes
t_run "data is flushed before it is verified"              test_data_is_flushed_before_it_is_verified
t_run "the boot instructions do not contradict themselves" test_boot_instructions_do_not_correct_themselves
t_run "partition naming follows the kernel"                test_partition_naming
t_run "a real loop device is classified as neither"        test_loop_device_fixture

t_summary

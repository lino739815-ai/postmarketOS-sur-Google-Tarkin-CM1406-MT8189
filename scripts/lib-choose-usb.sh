#!/bin/bash
# lib-choose-usb.sh - choosing the target stick, and confirming it.
#
# This is the part of the installer that decides what to erase, so it is kept
# out of the installer's main flow: a function that can be called by a test is a
# function whose behaviour is actually tested, and these tests drive the real
# code rather than a paraphrase of it.
#
# Contract for everything here:
#   * a device is only offered when every check in lib-usb-select.sh passed;
#   * nothing is chosen automatically, not even when there is exactly one stick;
#   * the destructive confirmation is the exact device path, typed;
#   * every function that cannot do its job exits non-zero having said why.
#
# Sourced by install/install-usb.sh; needs lib-target.sh and lib-usb-select.sh.
# shellcheck shell=bash

# The caller (the installer) supplies die() with its own bookkeeping. A test or
# another script that sources this file without one must still get a refusal and
# a non-zero status, never a silent success.
if ! declare -F die >/dev/null; then
  die() { echo "[-] $*" >&2; exit 1; }
fi

#   * the confirmation is the exact device path, typed, every time.
#
# --dry-run lists and plans without writing; it goes through the same chooser so
# that the dry run cannot be easier than the real thing.

show_disk_table() {
  local rows="$1" dev bytes iface model cand why
  local n=0
  echo "   #  device      size        bus   model"
  echo "   -  ----------  ----------  ----  ------------------------------------------"
  while IFS=$'\t' read -r dev bytes iface model cand why; do
    [[ -n "$dev" ]] || continue
    n=$((n + 1))
    printf '   %d  %-10s  %-10s  %-4s  %s\n' "$n" "$dev" "$(tarkin_usb_size_h "$bytes")" "$iface" "$model"
    if [[ "$cand" != 1 ]]; then
      printf '      %-44s not usable: %s\n' "" "$why"
    fi
    local m
    m="$(tarkin_usb_mounts "$dev" | head -n 3 | tr '\n' ' ' || true)"
    [[ -z "$m" ]] || printf '      %-44s mounted: %s\n' "" "$m"
  done <<<"$rows"
  echo
}

# ask_for_device: prints the chosen device on stdout.
#
# Every path out of this function either prints a validated device or exits.
# Falling through to a default would be the one mistake a USB installer cannot
# make twice, so there is no default.
ask_for_device() {
  local rows cands dev ans n i
  rows="$(tarkin_usb_list_all)"
  mapfile -t cands < <(awk -F '\t' '$5 == 1 { print $1 }' <<<"$rows")

  if [[ -z "$rows" ]]; then
    cat >&2 <<'EOM'
[-] No block devices at all were found. This does not look like a Chromebook.
    Run this on the machine, in VT2, not in a container or a chroot.
EOM
    exit 1
  fi

  echo
  echo "Disks this machine can see:"
  show_disk_table "$rows"

  if (( ${#cands[@]} == 0 )); then
    cat >&2 <<'EOM'
[-] No usable USB stick was found, so there is nothing to install on.
    Plug the stick in, wait five seconds, and run the same command again.
    The list above says what each disk is and why it was refused: the internal
    eMMC appears there on purpose, so you can see it was detected and skipped.
EOM
    if command -v dmesg >/dev/null 2>&1; then
      echo "    Recent kernel messages:" >&2
      dmesg 2>/dev/null | tail -n 6 | sed 's/^/      /' >&2 || true
    fi
    exit 1
  fi

  # Ambiguity is refused, not resolved. Two sticks and no argument means the
  # installer does not know which one to erase, and guessing is not a feature.
  if (( ${#cands[@]} > 1 )); then
    echo "Usable USB sticks:"
    for dev in "${cands[@]}"; do echo "   $dev"; done
    echo
    echo "[-] More than one USB stick is plugged in. This installer does not guess."
    echo "    Name the one to use, exactly as written above:"
    echo "        sudo bash install/install-usb.sh ${cands[0]}"
    exit 1
  fi

  dev="${cands[0]}"
  if (( ! HAVE_TTY )); then
    echo "[-] Only $dev can be used, but this shell is not a terminal, so it"
    echo "    cannot ask you to confirm. Name it explicitly instead:"
    echo "        sudo CONFIRM_ERASE=$dev bash install/install-usb.sh $dev"
    exit 1
  fi

  # One candidate is still a choice, so it is still asked: "yes" is an answer,
  # and there is no default that a stray Enter could accept. This is not the
  # destructive confirmation -- that comes after the kernel has been built and
  # validated, and it asks for the path itself.
  echo "One usable USB stick: $dev ($(tarkin_usb_size_h "$(tarkin_disk_row_bytes "$dev")"))."
  echo "The internal eMMC is not offered and will not be touched."
  printf 'Use %s? [y/N] ' "$dev"
  read -r ans || exit 1
  case "$ans" in
    y|Y|yes|YES|Yes) : ;;
    *)
      echo "[-] Not using $dev. Nothing was written."
      exit 1
      ;;
  esac
  printf '%s\n' "$dev"
}

# tarkin_disk_row_bytes <dev>: size in bytes, from sysfs.
tarkin_disk_row_bytes() {
  local name
  name="$(basename "$1")"
  awk '{ printf "%.0f\n", $1 * 512 }' <<<"$(cat "$TARKIN_SYS/block/$name/size" 2>/dev/null || echo 0)"
}

# resolve_dev <argument>: turn whatever the user typed into a validated disk.
#
# Accepts /dev/sda, sda, a by-id or by-path symlink, or a partition of a stick
# (with a warning: writing to sda1 when the layout is whole-disk is not what
# anyone means). Resolves the alias first so the safety rules are applied to the
# device and not to the spelling of its name.
resolve_dev() {
  local arg="$1" dev real base
  case "$arg" in
    /dev/*) dev="$arg" ;;
    *)      dev="/dev/$arg" ;;
  esac
  if [[ ! -e "$dev" && ! -L "$dev" ]]; then
    die "No such device: $arg"
  fi
  # Resolve the alias for VALIDATION, but hand back the path the user gave.
  #
  # The rules (whole disk? USB? the running disk?) must be applied to the device
  # itself, not to the spelling of its name, so /dev/disk/by-id/... and a
  # symlink to a stick are both checked against the stick. What is returned,
  # though, is the name the user typed: everything after this -- cgpt, the
  # partition device names, the confirmation prompt, CONFIRM_ERASE -- has to
  # agree with the user's answer and with each other. Returning the resolved
  # path made /dev/sda become its target, which then failed the block-device
  # test because the target is the fixture file, not the node.
  real="$(readlink -f "$dev" 2>/dev/null || echo "$dev")"
  if [[ "$real" != "$dev" ]]; then
    echo "[i] $dev is an alias; the device it names is $real." >&2
  fi
  if ! tarkin_is_whole_disk "$real"; then
    base="$(tarkin_target_base "$real")"
    if tarkin_is_whole_disk "/dev/$base"; then
      die "$arg is a partition. This installer writes the whole disk; pass /dev/$base."
    fi
    die "$arg is not a whole disk."
  fi
  printf '%s\n' "$dev"
}

# confirm_target: the last thing asked before the first write.
#
# Accepts only the exact device path, or a CONFIRM_ERASE that equals it (for
# scripted runs). Anything else is a refusal, not a retry: a user who types
# something else has changed their mind, and the second attempt after an erased
# stick is not available.
confirm_target() {
  if [[ "${CONFIRM_ERASE:-}" == "$DEV" ]]; then
    return 0
  fi

  # A CONFIRM_ERASE that names a different disk is a scripted run with the wrong
  # device in it, which is precisely the mistake this variable exists to catch.
  # Saying "no confirmation read" here would send the user looking at their
  # terminal instead of at their script, so it is reported for what it is.
  if [[ -n "${CONFIRM_ERASE:-}" ]]; then
    die "CONFIRM_ERASE is '$CONFIRM_ERASE' but the target is '$DEV'. Refusing: a mismatch between the two is how a scripted run erases the wrong disk."
  fi

  if (( ! ${HAVE_TTY:-0} )); then
    die "Non-interactive run refused. Set CONFIRM_ERASE='$DEV' to confirm."
  fi

  printf "Type '%s' to continue, or anything else to stop: " "$DEV"
  read -r confirmation || die "No confirmation read; nothing was written."
  # read strips leading and trailing whitespace, so " /dev/sda" arrives as
  # "/dev/sda" and is accepted. That is deliberate: the answer is compared after
  # the shell has normalised it, and a stray space cannot turn one disk's path
  # into another's.
  [[ "$confirmation" == "$DEV" ]] || die "Confirmation did not match; nothing was written."
}

#!/bin/bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TARKIN_VERSION="$(cat "$REPO_ROOT/VERSION" 2>/dev/null || echo unknown)"

DEV=""
PMOS_SOURCE="${PMOS_ARCHIVE:-}"
PMOS_CUSTOM=0
KEYMAP_ARG=""
[[ -n "${KEYMAP:-}" ]] && KEYMAP_ARG="$KEYMAP"
KEYMAP=""
USER_PASS=""
WIFI_SSID="${WIFI_SSID:-}"
WIFI_PASS="${WIFI_PASS:-}"
MNT="/usr/local/tarkin_pmos_root"
# Where the prepared kernel lives. /var/tmp survives a reboot, which is the
# point: the recovery copy is the only record of an install that killed the
# machine. Overridable so a test does not write to the machine's /var/tmp.
WORK="${TARKIN_WORK_DIR:-/var/tmp}"
STATE_DIR="${TARKIN_STATE_DIR:-/var/tmp/tarkin-install}"
STATE="$STATE_DIR/state"
DL_DIR="$STATE_DIR/download"
KERNEL_TMP_DIR=""
RESUME=0
RESUMING=0
NET_MODE="${TARKIN_NET_MODE:-wpa}"
PIPEWIRE="${TARKIN_PIPEWIRE:-0}"
GPU_EXPERIMENTAL="${TARKIN_GPU_EXPERIMENTAL:-0}"
# Hardware video decode userspace. Opt-in for the same reason as the GPU one:
# it cannot do anything on the kernel we boot (the board DT disables the SCP the
# decoder needs), so installing it by default would be weight with no function.
HWVIDEO="${TARKIN_HWVIDEO:-0}"
# The desktop chosen at install time. Empty means "ask"; the default when the
# question is declined or there is no terminal is KDE Plasma, as specified.
DESKTOP_CHOICE="${TARKIN_DESKTOP:-}"
DESKTOP_CHOSEN=""          # resolved in stage 2, after the stick is chosen
DESKTOP_OK=1               # 0 when the chosen desktop's packages failed to install
# Reserve a third, empty kernel partition for the EXPERIMENTAL mainline kernel
# (docs/BOOT-SELECTION.md). Nothing is written into it: it only removes the need
# to repartition later, which is the risky operation.
KERNEL_SLOT="${TARKIN_KERNEL_SLOT:-0}"
DRY_RUN=0
RESUMABLE=0
PASS_MIN=8
# Phase 13: the whole preparation runs here, so these are no longer separate
# scripts the user has to remember.
SELECT_ONLY=0        # --select-only: list the candidate sticks and stop
FRESH=0              # --fresh: ignore an interrupted install and start over
DIE_DEFERRED=0       # 1 while die's message is being captured, not printed
DEFERRED_DIE=""      # the captured message
ASSUME_YES=0         # --yes: non-interactive (still needs CONFIRM_ERASE)
DEV_GIVEN=0          # was a device named on the command line?
STAGES_DONE=()       # stages that finished, for the failure report
STAGES_RUN=0         # has any destructive stage started?
HAVE_TTY=0           # is stdin a terminal? decided after argument parsing
TARKIN_PF_KERNEL_PART=""
TARKIN_TEST_ALLOW_REGULAR="${TARKIN_TEST_ALLOW_REGULAR:-0}"   # tests: allow a plain file as the stick

# The command line has ONE definition, in scripts/lib-kernel-recovery.sh, next
# to the repack that writes it. It used to be copied into three scripts, and
# copies drift: a stuck PARTNROFF or a missing init= is a stick that hangs.
# Assigned after the sources below, because sourcing is what defines it.

# shellcheck source=../scripts/lib-kernel-recovery.sh
. "$REPO_ROOT/scripts/lib-kernel-recovery.sh"
# shellcheck source=../scripts/lib-chromeos.sh
. "$REPO_ROOT/scripts/lib-chromeos.sh"
# shellcheck source=../scripts/lib-usb-select.sh
. "$REPO_ROOT/scripts/lib-usb-select.sh"
# shellcheck source=../scripts/lib-preflight.sh
. "$REPO_ROOT/scripts/lib-preflight.sh"
# shellcheck source=../scripts/lib-tarkin.sh
. "$REPO_ROOT/scripts/lib-tarkin.sh"
# shellcheck source=../scripts/lib-modules.sh
. "$REPO_ROOT/scripts/lib-modules.sh"
# shellcheck source=../scripts/lib-error.sh
. "$REPO_ROOT/scripts/lib-error.sh"
# shellcheck source=../packages/manifest.sh
. "$REPO_ROOT/packages/manifest.sh"
# The desktop question and what each answer means. In its own file so that the
# tests drive the same code the menu uses, including the parts that report a
# desktop as unable to render.
# shellcheck source=../scripts/lib-desktop.sh
. "$REPO_ROOT/scripts/lib-desktop.sh"

# Eight phases: preflight, target selection, rootfs preparation, kernel
# recovery, confirmation, partitioning, package install, final verification.
tarkin_steps 8

CMDLINE="$TARKIN_DEFAULT_CMDLINE"

SAVED_SYSCTL=()
save_sysctl() {
  local f
  for f in kernel/panic kernel/panic_on_oops kernel/panic_on_warn kernel/softlockup_panic \
           kernel/hung_task_panic kernel/watchdog vm/dirty_bytes vm/dirty_background_bytes \
           vm/dirty_ratio vm/dirty_background_ratio vm/swappiness vm/overcommit_memory; do
    [[ -r /proc/sys/$f ]] && SAVED_SYSCTL+=("$f=$(cat /proc/sys/$f)")
  done
}
restore_sysctl() {
  local kv f v
  for kv in "${SAVED_SYSCTL[@]:-}"; do
    [[ -n "$kv" ]] || continue
    f="${kv%%=*}"; v="${kv#*=}"
    [[ "$(cat /proc/sys/$f 2>/dev/null)" == "$v" ]] || { echo "[i] restoring $f=$v" >&2; echo "$v" > /proc/sys/$f 2>/dev/null || true; }
  done
}
throttle_writeback() {
  echo 0 > /proc/sys/vm/dirty_bytes 2>/dev/null || true
  echo 8388608  > /proc/sys/vm/dirty_background_bytes 2>/dev/null || true
  echo 33554432 > /proc/sys/vm/dirty_bytes 2>/dev/null || true
}
in_chroot() {
  unshare --mount --pid --fork --propagation private bash -c '
    set -e
    M="$1"; shift
    mkdir -p "$M/proc" "$M/sys" "$M/dev" "$M/tmp"
    mount -t proc proc "$M/proc"
    for x in sys sysrq-trigger; do
      mount --bind "$M/proc/$x" "$M/proc/$x"
      mount -o remount,bind,ro "$M/proc/$x"
    done
    mount --rbind /sys "$M/sys"
    mount -o remount,bind,ro "$M/sys" 2>/dev/null || true
    mount --rbind /dev "$M/dev"
    mount -t tmpfs tmpfs "$M/tmp"
    exec chroot "$M" /usr/bin/env -i \
      PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
      HOME=/root TERM=dumb LANG=C "$@"
  ' _ "$MNT" "$@"
}

# in_chroot_stdin <here-string> command... : same, with stdin forwarded
in_chroot_stdin() {
  local data="$1"; shift
  printf '%s' "$data" | in_chroot "$@"
}

state_get() {
  [[ -f "$STATE" ]] || return 0
  awk -v k="$1" 'index($0, k "=") == 1 { v = substr($0, length(k) + 2) } END { if (v != "") print v }' "$STATE"
}
state_set() {
  mkdir -p "$STATE_DIR"
  local tmp="$STATE.tmp"
  if [[ -f "$STATE" ]]; then
    awk -v k="$1" 'index($0, k "=") != 1' "$STATE" > "$tmp"
  else
    : > "$tmp"
  fi
  printf '%s=%s\n' "$1" "$2" >> "$tmp"
  mv -f "$tmp" "$STATE"
  sync "$STATE" 2>/dev/null || sync
}
state_del() {
  [[ -f "$STATE" ]] || return 0
  local k tmp="$STATE.tmp"
  cp "$STATE" "$tmp"
  for k in "$@"; do
    awk -v k="$k" 'index($0, k "=") != 1' "$tmp" > "$tmp.2" && mv -f "$tmp.2" "$tmp"
  done
  mv -f "$tmp" "$STATE"
}
step_done() { [[ "$(state_get "STEP_$1")" == "done" ]]; }
mark_done() { state_set "STEP_$1" "done"; echo "   [step '$1' recorded as done]"; }
STICK_STEPS=(STEP_partition STEP_kernel STEP_extract STEP_packages STEP_password STEP_wifi STEP_complete MODULES_KVER STICK_PARTUUID KEYMAP KERNEL_SLOT)
# A prepared kernel belongs to the ChromeOS build that produced it: if ChromeOS
# updates, the modules and the blob no longer match. The sha256 of the source
# partition is recorded with the step, so a resume after an update refuses
# instead of silently writing the old kernel with new modules.
FS_STEPS=(STEP_extract STEP_packages STEP_password STEP_wifi STEP_complete MODULES_KVER)

# ===========================================================================
# Failure reporting (phase 13, section 6)
# ===========================================================================
# Every stage that finishes is recorded. When something fails, the report says
# which stages completed, whether the stick has been written to, and how to
# restart -- and it never says the stick is bootable, because a failed install
# is not evidence of anything.
STAGE_LOG=()
stage() { STAGE_LOG+=("$1"); echo "   [stage] $1"; }

stick_written() {
  # Has anything been written to the stick yet? Decided from the state file, not
  # from a flag in memory: a resumed run may have partitioned on a previous boot.
  step_done partition
}

failure_report() {
  local rc="$1" stages
  echo
  echo "=============================== FAILED ==============================="
  echo "Exit code: $rc"
  echo
  echo "Stages completed:"
  if (( ${#STAGE_LOG[@]} == 0 )); then
    echo "   none"
  else
    printf '   - %s\n' "${STAGE_LOG[@]}"
  fi
  echo
  if stick_written; then
    echo "The USB stick HAS been written to, partially."
    echo "   It is NOT bootable as it stands. Do not press Ctrl+U expecting it to"
    echo "   work: a half-written stick either does nothing or panics."
    echo "   Keep the same stick plugged in and run the same command again; it"
    echo "   offers to resume at the first unfinished stage. Or run with --fresh"
    echo "   to start over (the stick is erased again)."
  else
    echo "The USB stick has NOT been written to. It is exactly as it was."
    echo "   ChromeOS and the internal eMMC were not modified."
  fi
  if [[ -n "${KERNEL_TMP_DIR:-}" && -s "${KERNEL_TMP_DIR:-}/stock.bin" ]]; then
    echo
    echo "The unmodified ChromeOS kernel was saved as:"
    echo "   $KERNEL_TMP_DIR/stock.bin"
    echo "   sha256 $(sha256sum "${KERNEL_TMP_DIR:-}/stock.bin" 2>/dev/null | awk '{ print $1 }')"
    echo "   (copy it somewhere safe before rebooting: /var/tmp does not survive)"
  fi
  echo "====================================================================="
}

cleanup() {
  # set -e is active, but cleanup must run to completion even if a cleanup
    # sub-command fails: the failure report must always be printed.
  set +e
  # TARKIN_EXIT_CODE is set by tarkin_error/tarkin_err_handler before exit.
  # $? inside the EXIT trap reflects the last command before exit, not the
  # argument passed to exit, so we must use the saved code.
  local rc="${TARKIN_EXIT_CODE:-$?}"
  restore_sysctl
  for d in tmp dev sys proc; do
    mountpoint -q "$MNT/$d" 2>/dev/null && umount "$MNT/$d" 2>/dev/null || true
  done
  if mountpoint -q "$MNT" 2>/dev/null; then
    umount "$MNT" || true
  fi
  rmdir "$MNT" 2>/dev/null || true
  # The recovery copy is the one thing worth keeping after a failure, so the
  # kernel directory is only removed on success. On failure the user is told
  # exactly where stock.bin is.
  if (( rc == 0 )); then
    [[ -z "$KERNEL_TMP_DIR" ]] || rm -rf "$KERNEL_TMP_DIR"
  fi
  if (( rc != 0 )); then
    failure_report "$rc"
    if (( RESUMABLE )); then
      cat <<EOF

[-] The install stopped before the end (exit code $rc). What is already done is kept.
    Fix the problem shown above, keep the same stick plugged in, then run the
    same command again:
        sudo bash install/install-usb.sh
    It offers to resume where it stopped.
EOF
    fi
  fi
}
trap cleanup EXIT
trap tarkin_err_handler ERR
# Ctrl+C, SIGHUP (connection lost) and SIGTERM (shutdown) all take the same path
# as a normal failure: report, keep the recovery copy, tell the user how to
# restart. ChromeOS closing the VT on a lid close is SIGHUP, and it used to kill
# the installer silently.
trap 'echo; echo "[-] Interrupted (signal)." >&2; exit 130' INT
trap 'echo; echo "[-] Hung up or terminated. The stick may be partially written." >&2; exit 143' TERM HUP

# die: a fatal, user-caused problem. Collected while the target is still being
# chosen (inside `$(resolve_dev ...)`, a plain exit would leave an empty
# variable behind and let the caller carry on with no device), thrown as soon
# as the choice is over.
die() {
  if (( DIE_DEFERRED )); then
    DEFERRED_DIE="$(printf '%s' "$*")"
    exit 1
  fi
  tarkin_error "$TARKIN_PHASE_DESC" "${BASH_COMMAND:-inconnu}" 1 \
    "$*" \
    "verifier l'etat du systeme et relancer l'installation"
}

# ===========================================================================
# Choosing the target disk (phase 13)
# ===========================================================================
# The user no longer passes a device: the installer lists what it can see, says
# which disks are usable and why the others are not, and asks. Three rules hold
# this together:
#
#   * a disk is only offered if every check in lib-usb-select.sh passed;
#   * nothing is ever chosen automatically, not even when there is one stick;
# The chooser (listing, refusing, asking, confirming) lives in its own file so
# that the tests drive this exact code. See scripts/lib-choose-usb.sh.
# shellcheck source=../scripts/lib-choose-usb.sh
. "$REPO_ROOT/scripts/lib-choose-usb.sh"

CURL_OPTS=(--fail --location --show-error --connect-timeout 20 --retry 3 --retry-delay 3 --speed-time 45 --speed-limit 2000)

while [[ $# -gt 0 ]]; do
  case "$1" in
    --pmos|-p)     PMOS_SOURCE="${2:?missing value for $1}"; PMOS_CUSTOM=1; shift 2 ;;
    --keymap|-k)    KEYMAP_ARG="${2:?missing value for $1}"; shift 2 ;;
    --network|-n)   NET_MODE="${2:?missing value for $1}"; shift 2 ;;
    --with-pipewire) PIPEWIRE=1; shift ;;
    --experimental-gpu) GPU_EXPERIMENTAL=1; shift ;;
    --hwvideo) HWVIDEO=1; shift ;;
    --desktop|-d)
      DESKTOP_CHOICE="${2:?missing value for $1}"
      desktop_available "$DESKTOP_CHOICE" \
        || die "--desktop must be one of: ${TARKIN_DESKTOPS[*]} (got '$DESKTOP_CHOICE')"
      shift 2 ;;
    --kernel-slot)  KERNEL_SLOT=1; shift ;;
    --wifi-ssid|-s) WIFI_SSID="${2:?missing value for $1}"; shift 2 ;;
    --wifi-pass|-w) die "Do not pass Wi-Fi passwords on the command line; the installer prompts for it." ;;
    --resume)       RESUME=1; shift ;;
    --dry-run)      DRY_RUN=1; shift ;;
    --select-only)  SELECT_ONLY=1; shift ;;
    --fresh)        FRESH=1; shift ;;
    --yes|-y)       ASSUME_YES=1; shift ;;
    -h|--help)
      cat <<'USAGE'
Usage: sudo bash install/install-usb.sh [options] [/dev/sdX]

  This is the whole installer. With no device it lists the disks it can see,
  says which ones are usable USB sticks and why the others are not, asks you to
  confirm the one to erase, and then asks which desktop to install. It runs
  every preparation step itself (board, tools, devkeys, the running ChromeOS
  kernel, the repack, the rootfs, the packages) before it touches the stick:
  you do not need to run preflight-tarkin.sh, extract-kernel.sh or
  repack-kernel.sh first, and there is no second command.

  It never writes to the internal eMMC. Installing there is a separate,
  optional program it copies onto the stick (/usr/local/sbin/install-emmc.sh)
  for you to run later, after booting from it.

  Naming a device skips the question, never the checks:
      sudo bash install/install-usb.sh /dev/sda
  Scripted runs must also set CONFIRM_ERASE=<the same device>.

Options:
  --pmos,    -p <file|http(s)-url>  root filesystem tarball to use instead of the automatic download
                                  (postmarketOS/Alpine aarch64 rootfs; a matching .sha256 is used when present)
  --wifi-ssid, -s <ssid>          Wi-Fi network (WPA2-PSK); the passphrase is prompted. Default: the network
                                  saved in ChromeOS, if any.
  --keymap,  -k <layout>          Keyboard layout of the on-screen terminal (xkb name: fr, us, de, ...). Default: fr
  --network, -n <wpa|nm>          Wi-Fi stack: wpa_supplicant+dhcpcd (default, what the reference project
                                  uses) or NetworkManager (opt-in, unverified on this board)
  --desktop, -d <name>            kde (default) | gnome | xfce | minimal. Without this flag
                                  the installer asks, after the stick, and shows what each
                                  choice can render on THIS kernel. KDE and GNOME are
                                  GL-only: they install here but cannot draw until a
                                  kernel with a DRM render node boots (docs/SESSIONS.md).
  --with-pipewire                 install PipeWire for the console session (per-user daemon, optional)
  --hwvideo                       install the hardware-video-decode userspace (GStreamer v4l2codecs,
                                  v4l-utils, ffmpeg). It is opt-in because the ChromeOS kernel we boot
                                  creates no decoder node: this makes the stick ready for a kernel that
                                  does, and lets tarkin-video tell 'no client' from 'no node';
  --experimental-gpu              install the panfrost Vulkan userspace (mesa-vulkan-panfrost, vulkan-loader);
                                  it can only work if the kernel exposes a render node - see docs/GRAPHICS.md
  --kernel-slot                   reserve a third partition (64 MiB, label KERN-EXP) for an experimental
                                  mainline kernel. Nothing is installed into it, and the ChromeOS kernel in
                                  p1 keeps priority 15 - see docs/BOOT-SELECTION.md
  --resume                        Continue an interrupted install on the same stick (finished steps are skipped).
  --dry-run                       Run the checks and show the plan; download, write and change nothing.
  --select-only                   List the disks, say which are usable, and stop. Writes nothing.
  --fresh                         Ignore an interrupted install on the stick and start over.
  --yes,          -y              Do not ask again for the final go-ahead (CONFIRM_ERASE is still required).
Environment:
  CONFIRM_ERASE=/dev/sdX  required, must equal the target device
  TARKIN_PASSWORD_FILE=F  non-interactive runs: the password for user is the first line of this root-only file
  ALLOW_NO_WIFI=1         allow an install without any Wi-Fi configuration
  WIFI_COUNTRY=FR         optional two-letter regulatory domain written to wpa_supplicant
  ALLOW_NO_PKGS=1         skip the network check and the Wi-Fi tools (the stick then has no on-screen terminal)
  ALLOW_INSECURE_HTTP=1   accept a rootfs downloaded over plain http
  FORCE_BOARD=1           skip the "this is a google,tarkin board" check
  TARKIN_STATE_DIR=D      where progress and the download are kept (default /var/tmp/tarkin-install)
USAGE
      exit 0 ;;
    -*) die "Unknown option: $1" ;;
    *)  [[ -z "$DEV" ]] || die "Unknown argument: $1"; DEV="$1"; DEV_GIVEN=1; shift ;;
  esac
done

case "$NET_MODE" in
  wpa|nm) : ;;
  *) die "--network must be 'wpa' (wpa_supplicant + dhcpcd) or 'nm' (NetworkManager), not '$NET_MODE'." ;;
esac

# Root, or a test pretending to be. TARKIN_ASSUME_ROOT exists so the argument
# parsing and the platform refusal can be exercised on a machine where root is
# not available (CI's runners refuse unshare -r). It bypasses THIS gate only:
# every later check -- the board, the devkeys, the device safety checks -- still
# runs, and the thing it would then do is write to a block device that a
# non-root test does not have. It cannot turn a refusal into a write.
[[ "${TARKIN_ASSUME_ROOT:-0}" == 1 || "$EUID" -eq 0 ]]   || die "Run this script as root, in VT2: sudo bash install.sh (or install/install-usb.sh)"

echo "=== postmarketOS-sur-Google-Tarkin-CM1406 v$TARKIN_VERSION - target: ASUS Chromebook CM1406 (Google Tarkin, MT8189) ==="
(( DRY_RUN )) && echo "=== DRY RUN: nothing is downloaded, written or changed ==="

# Refuse anything that is not a Chromebook before asking the user to choose a
# stick: on another machine the whole procedure is meaningless, and the kernel
# partition we would read belongs to a different board.
command -v rootdev >/dev/null 2>&1 \
  || die "rootdev not found: run this on the Chromebook, in ChromeOS Developer Mode (VT2), not on a PC and not in a container."

# A named device that does not exist is a typo, and the user should hear about a
# typo at once instead of after a screenful of preflight. This is a read-only
# existence test; the full validation (whole disk? USB? the running disk?) stays
# below, where the rules have the information they need to give a reason.
if (( DEV_GIVEN )); then
  _d="$DEV"; [[ "$_d" == /dev/* ]] || _d="/dev/$DEV"
  # A partition is checked first, because /dev/sda1 exists on every machine and
  # "No such device: /dev/sda1" would be a lie. The base disk is what the user
  # meant, and the message says so.
  if ! tarkin_is_whole_disk "$_d"; then
    _base="$(tarkin_target_base "$_d" 2>/dev/null || true)"
    if [[ -n "$_base" ]] && tarkin_is_whole_disk "/dev/$_base"; then
      die "$DEV is a partition of /dev/$_base, not a disk. This installer writes the whole stick; pass /dev/$_base."
    fi
  fi
  [[ -e "$_d" || -L "$_d" ]] || die "No such device: $DEV. Run without a device argument to see the disks."
fi

# ---------------------------------------------------------------------------
# Stage 1 - preflight. Nothing below this line writes to a device until every
# check has passed, so every failure here can honestly say "nothing changed".
# ---------------------------------------------------------------------------
tarkin_step "Verification pre-installation (preflight)"
tarkin_preflight || die "Preflight failed. Nothing was written and nothing was changed."

part_kern="$TARKIN_PF_KERNEL_PART"
KVER="$(tarkin_running_kernel_version)"

# ---------------------------------------------------------------------------
# Stage 2 - choose the target
# ---------------------------------------------------------------------------
tarkin_step "Selection de la cle USB"
HAVE_TTY=0
[[ -t 0 ]] && HAVE_TTY=1

if (( SELECT_ONLY )); then
  echo
  echo "== Disks (--select-only: nothing is written)"
  rows="$(tarkin_usb_list_all)"
  show_disk_table "$rows"
  mapfile -t _cands < <(awk -F '\t' '$5 == 1 { print $1 }' <<<"$rows")
  if (( ${#_cands[@]} == 0 )); then
    echo "No usable USB stick right now. Plug one in and run again."
    exit 1
  fi
  echo "Usable: ${_cands[*]}"
  exit 0
fi

if (( DEV_GIVEN )); then
  # The user named a disk. That skips the question, not the checks: resolve_dev
  # and the refusal list below are the same ones the interactive path uses.
  DIE_DEFERRED=1
  DEV="$(resolve_dev "$DEV")"; rc=$?
  DIE_DEFERRED=0
  if (( rc != 0 )); then
    die "${DEFERRED_DIE:-cannot use $DEV as a target}"
  fi
  why="$(tarkin_usb_refusal "$DEV")"
  if [[ -n "$why" ]]; then
    {
      echo "[-] Refusing $DEV:"
      printf '%s\n' "$why" | sed 's/^/      - /'
      echo "    Nothing was written."
      echo "    The internal eMMC is refused even when named explicitly: this"
      echo "    installer only writes USB sticks, and ChromeOS stays where it is."
      echo "    Run without a device argument to see what is usable."
    } >&2
    exit 1
  fi
else
  # No device argument: list, explain, ask. ask_for_device prints the chosen
  # path or exits; there is no default and no automatic choice.
  DIE_DEFERRED=1
  DEV="$(ask_for_device)"; rc=$?
  DIE_DEFERRED=0
  if (( rc != 0 )); then
    die "${DEFERRED_DIE:-no device chosen}"
  fi
  why="$(tarkin_usb_refusal "$DEV")"
  [[ -z "$why" ]] || die "Refusing $DEV: $(head -n 1 <<<"$why")"
fi

is_device() { tarkin_is_block "$1"; }
is_device "$DEV" || die "$DEV is not a block device."

# ---------------------------------------------------------------------------
# Stage 2b - choose the desktop environment
# ---------------------------------------------------------------------------
# Asked after the stick and before the confirmation, so the user sees the target
# and the desktop together in the summary that follows. On --resume the answer
# from the first run is reused, because the packages already installed are the
# ones that were chosen then: silently switching would install a second desktop
# over the first and leave two display managers enabled.
HAVE_RENDER_NODE="$(render_node_present)"
if (( RESUMING )) && [[ -n "$(state_get DESKTOP)" ]]; then
  DESKTOP_CHOSEN="$(state_get DESKTOP)"
  if [[ -n "$DESKTOP_CHOICE" && "$DESKTOP_CHOICE" != "$DESKTOP_CHOSEN" ]]; then
    die "--resume: this stick was built with --desktop $DESKTOP_CHOSEN; you asked for $DESKTOP_CHOICE.
    Add the original choice, or start over with --fresh to change it."
  fi
  echo "[i] Resuming with the desktop chosen earlier: $(desktop_label "$DESKTOP_CHOSEN")"
elif [[ -n "$DESKTOP_CHOICE" ]]; then
  DESKTOP_CHOSEN="$DESKTOP_CHOICE"
  echo "[i] Desktop: $(desktop_label "$DESKTOP_CHOSEN") (from the command line)"
else
  echo
  DESKTOP_CHOSEN="$(choose_desktop "$HAVE_RENDER_NODE")" \
    || die "No desktop was chosen; nothing was written. Re-run and pick 1-${#TARKIN_DESKTOPS[@]}."
fi
desktop_available "$DESKTOP_CHOSEN" \
  || die "internal: '$DESKTOP_CHOSEN' is not a desktop this installer knows"

DESKTOP_DM="$(desktop_dm "$DESKTOP_CHOSEN")"
DESKTOP_SVC="$(desktop_session_service "$DESKTOP_CHOSEN")"
DESKTOP_PKGS="$(desktop_packages "$DESKTOP_CHOSEN")"
DESKTOP_RENDER="$(desktop_render "$DESKTOP_CHOSEN" "$HAVE_RENDER_NODE")"
# Whether the session can start at all on THIS kernel, as opposed to whether its
# packages can be installed. The two are different questions and phase 19
# conflated them: a desktop that installs and cannot present a frame is a black
# panel. desktop_session_can_start() carries the audit behind that distinction.
DESKTOP_STARTABLE="$(desktop_session_can_start "$DESKTOP_CHOSEN" "$HAVE_RENDER_NODE")"
DESKTOP_REASON="$(desktop_render_reason "$DESKTOP_CHOSEN" "$HAVE_RENDER_NODE")"
state_set DESKTOP "$DESKTOP_CHOSEN"

# ---------------------------------------------------------------------------
# Stage 3 - the target is decided; report what will happen to it
# ---------------------------------------------------------------------------
echo
echo "Target       : $DEV ($(tarkin_usb_size_h "$(tarkin_disk_row_bytes "$DEV")"), $(tarkin_disk_model "$DEV"))"
echo "ChromeOS stays: $part_kern is only READ; the internal eMMC is never opened for writing."
echo "Will be erased: everything on $DEV."
echo "Desktop      : $(desktop_label "$DESKTOP_CHOSEN")  (renders: $DESKTOP_RENDER)"
if [[ "$(desktop_needs_render_node "$DESKTOP_CHOSEN")" == 1 && "$HAVE_RENDER_NODE" != 1 ]]; then
  echo
  echo "   [!] $(desktop_label "$DESKTOP_CHOSEN") will be INSTALLED but will NOT START."
  echo "       $DESKTOP_REASON"
  echo "       What starts instead: the on-screen console on tty1, with rescue"
  echo "       shells on tty2-tty6. Your packages stay on the disk; once a kernel"
  echo "       with a render node boots, 'sudo tarkin-desktop --$(printf '%s' "$DESKTOP_CHOSEN")'"
  echo "       switches to it without reinstalling anything."
fi

part1="$(tarkin_part "$DEV" 1)"; part2="$(tarkin_part "$DEV" 2)"

saved_uuid="$(state_get STICK_PARTUUID | tr '[:upper:]' '[:lower:]')"
cur_uuid="$(cgpt show -i 2 -u "$DEV" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
if (( RESUME )); then
  [[ -n "$saved_uuid" ]] || die "--resume: there is no interrupted install to resume ($STATE has no stick). Run without --resume."
  [[ "$(state_get STEP_complete)" != "done" ]] || die "--resume: the last install finished. Run without --resume to make a new stick."
  [[ "$cur_uuid" == "$saved_uuid" ]] && tarkin_is_tarkin_stick "$DEV" \
    || die "--resume: $DEV is not the stick of the interrupted install (its partition 2 does not match). Plug that stick in, or run without --resume to start over (this erases $DEV)."
  RESUMING=1
  if [[ "$(state_get KERNEL_SLOT)" == "1" ]] && (( ! KERNEL_SLOT )); then
    die "--resume: this stick was created WITH --kernel-slot. Add the flag again (the slot is already in its partition table and will be reused)."
  fi
fi

if (( FRESH )); then
  # A failed install leaves step markers behind. --fresh says "do not trust
  # them": the next run repartitions and reinstalls from the beginning.
  state_del "${STICK_STEPS[@]}" 2>/dev/null || true
fi

if (( RESUMING )); then
  saved_keymap="$(state_get KEYMAP)"
  if [[ -n "$KEYMAP_ARG" && -n "$saved_keymap" && "$KEYMAP_ARG" != "$saved_keymap" ]]; then
    echo "[i] Keyboard layout changed from $saved_keymap to $KEYMAP_ARG for this run."
  fi
  KEYMAP="${KEYMAP_ARG:-${saved_keymap:-fr}}"
else
  KEYMAP="${KEYMAP_ARG:-fr}"
fi
[[ "$KEYMAP" =~ ^[a-z0-9_+-]{2,20}$ ]] || die "--keymap must be an xkb layout name such as fr or us."

if (( RESUMING )); then
  echo "== Resuming the interrupted install on $DEV. Already done:"
  for s in partition extract packages password wifi; do
    if step_done "$s"; then echo "     - $s"; fi
  done
  [[ "$(state_get MODULES_KVER)" == "$KVER" ]] && echo "     - kernel modules and firmware ($KVER)"
fi

sha_expected() { awk 'NR == 1 { print tolower($1) }' "$1" 2>/dev/null; }
sha_of()       { sha256sum "$1" | awk '{ print $1 }'; }

fetch_resumable() {
  local url="$1" out="$2" try before after rc
  for try in 1 2 3 4; do
    before="$(stat -c %s "$out" 2>/dev/null || echo 0)"
    rc=0
    if (( before > 0 )); then
      echo "   continuing at $((before / 1048576)) MiB (attempt $try)..."
      curl "${CURL_OPTS[@]}" -C - "$url" -o "$out" || rc=$?
    else
      curl "${CURL_OPTS[@]}" "$url" -o "$out" || rc=$?
    fi
    (( rc == 0 )) && return 0
    after="$(stat -c %s "$out" 2>/dev/null || echo 0)"
    if (( rc == 33 || rc == 36 || (rc == 22 && before > 0 && after == before) )); then
      echo "   [!] the server cannot continue this partial download (curl $rc); starting this file again."
      rm -f "$out"
      continue
    fi
    (( after > before )) || return "$rc"
  done
  return 1
}

# postmarketOS is Alpine based: the stick is built from the official Alpine aarch64
# minirootfs, then the postmarketOS package set is installed into it with apk.
# The file name carries the Alpine version, so it is resolved from the directory listing.
# The mirror lists live in scripts/lib-tarkin.sh (single source of truth); the
# installer only appends the release path to each entry.
ALPINE_BRANCH="${ALPINE_BRANCH:-$TARKIN_ALPINE_BRANCH_DEFAULT}"
ALPINE_MIRRORS=()
for _m in "${TARKIN_ALPINE_MIRRORS[@]}"; do
  ALPINE_MIRRORS+=("${_m%/}/$ALPINE_BRANCH/releases/aarch64")
done
PMOS_REPO_MIRRORS=("${TARKIN_PMOS_MIRRORS[@]}")
PMOS_ROOTFS_NAME="alpine-minirootfs-aarch64.tar.gz"

ARCHIVE=""
ARCHIVE_URL=""
ROOTFS_READY=0
# Alpine publishes the minirootfs as alpine-minirootfs-<version>-aarch64.tar.gz;
# the version changes, so it is read from the directory listing of a mirror.
resolve_latest_alpine() {
  local base="$1" html name
  html="$(curl -sS --fail --location --max-time 60 "$base/" 2>/dev/null)" || return 1
  name="$(printf '%s' "$html" \
    | grep -o 'alpine-minirootfs-[0-9][0-9.]*-aarch64\.tar\.gz' \
    | sort -u | sort -V | tail -n 1)"
  [[ -n "$name" ]] || return 1
  printf '%s/%s\n' "${base%/}" "$name"
}

pmos_repo_url() {
  local m
  for m in "${PMOS_REPO_MIRRORS[@]}"; do
    if curl -sSI --fail --connect-timeout 10 --max-time 25 "$m/master/aarch64/APKINDEX.tar.gz" >/dev/null 2>&1; then
      printf '%s/master\n' "${m%/}"
      return 0
    fi
    if curl -sSI --fail --connect-timeout 10 --max-time 25 "$m/edge/aarch64/APKINDEX.tar.gz" >/dev/null 2>&1; then
      printf '%s/edge\n' "${m%/}"
      return 0
    fi
  done
  return 1
}

ARCHIVE=""
ARCHIVE_URL=""
ROOTFS_READY=0
# Declared empty up front: get_rootfs tests ${#PMOS_URLS[@]} under `set -u`, and
# an array that was never assigned is an unbound-variable error there, not an
# empty array. That turned "no --pmos given" into a crash on every fresh run.
PMOS_URLS=()
get_rootfs() {
  local u saved_url want got tried=" " base
  if [[ -n "$PMOS_SOURCE" && "$PMOS_SOURCE" != http* ]]; then
    [[ -f "$PMOS_SOURCE" ]] || die "Root filesystem archive not found: $PMOS_SOURCE"
    ARCHIVE="$PMOS_SOURCE"
    ARCHIVE_URL="file://$PMOS_SOURCE"
    if [[ -f "$PMOS_SOURCE.sha256" ]]; then
      want="$(sha_expected "$PMOS_SOURCE.sha256")"
      got="$(sha_of "$PMOS_SOURCE")"
      [[ "$want" =~ ^[0-9a-f]{64}$ && "$got" == "$want" ]] \
        || die "SHA256 of $PMOS_SOURCE does not match $PMOS_SOURCE.sha256"
    else
      echo "[i] No $PMOS_SOURCE.sha256 next to the archive: using it unverified."
    fi
    ROOTFS_READY=1
    return 0
  fi
  ARCHIVE="$DL_DIR/$PMOS_ROOTFS_NAME"
  saved_url="$(state_get ROOTFS_URL)"
  if [[ "$PMOS_CUSTOM" == 1 ]]; then
    PMOS_URLS=("$PMOS_SOURCE")
  elif [[ ${#PMOS_URLS[@]} -eq 0 ]]; then
    PMOS_URLS=()
    for base in "${ALPINE_MIRRORS[@]}"; do
      u="$(resolve_latest_alpine "$base")" || continue
      PMOS_URLS=("$u")
      break
    done
    (( ${#PMOS_URLS[@]} )) || die "Could not list the Alpine mirrors to find the current aarch64 minirootfs. Check the internet connection, or pass --pmos <file|url>."
  fi
  if [[ -n "$saved_url" ]] && ! printf '%s\n' "${PMOS_URLS[@]}" | grep -qxF -- "$saved_url"; then
    if (( DRY_RUN )); then
      echo "   [dry-run] would delete the earlier download from $saved_url (not in this run's mirror list)"
    else
      rm -f "$ARCHIVE" "$ARCHIVE.sha256"
      state_del ROOTFS_URL ROOTFS_SHA256
    fi
    saved_url=""
  fi
  if [[ -n "$saved_url" && -s "$ARCHIVE" && -s "$ARCHIVE.sha256" ]]; then
    echo "== Checking the root filesystem downloaded by an earlier run ($ARCHIVE)..."
    if [[ "$(sha_of "$ARCHIVE")" == "$(sha_expected "$ARCHIVE.sha256")" ]] \
       && [[ "$(state_get ROOTFS_SHA256)" == "$(sha_expected "$ARCHIVE.sha256")" ]]; then
      ARCHIVE_URL="$saved_url"
      ROOTFS_READY=1
      echo "== Root filesystem already downloaded from $saved_url (checksum OK); not downloading it again."
      return 0
    fi
    if (( DRY_RUN )); then
      echo "   [dry-run] the earlier download is damaged; it would be downloaded again."
      return 0
    fi
    echo "[!] The earlier download is damaged; downloading it again."
    rm -f "$ARCHIVE" "$ARCHIVE.sha256"
    state_del ROOTFS_SHA256
  fi
  if (( DRY_RUN )); then
    if [[ -s "$ARCHIVE" && -n "$saved_url" ]]; then
      echo "   [dry-run] would continue the partial download ($(( $(stat -c %s "$ARCHIVE") / 1048576 )) MiB) from $saved_url"
    else
      echo "   [dry-run] would download the Alpine aarch64 minirootfs (about 4 MB, the postmarketOS packages are installed on the stick afterwards):"
      printf '               %s\n' "${PMOS_URLS[@]}"
      echo "               then the postmarketOS repository of the first reachable mirror among: ${PMOS_REPO_MIRRORS[*]}"
    fi
    return 0
  fi
  mkdir -p "$DL_DIR"
  local avail_kb
  avail_kb="$(df -Pk "$DL_DIR" | awk 'NR==2 {print $4}')"
  (( avail_kb >= 524288 )) || [[ -s "$ARCHIVE" ]] \
    || die "Only $((avail_kb / 1024)) MiB free in $DL_DIR; the download and the temporary files need about 500 MiB."
  if [[ -n "$saved_url" ]]; then
    PMOS_URLS=("$saved_url" "${PMOS_URLS[@]}")
  fi
  echo "== Getting the Alpine aarch64 minirootfs (an interrupted download continues where it stopped)..."
  for u in "${PMOS_URLS[@]}"; do
    [[ "$tried" != *" $u "* ]] || continue
    tried+="$u "
    echo "== Trying $u ..."
    rm -f "$ARCHIVE.sha256.new"
    if ! curl "${CURL_OPTS[@]}" --max-time 60 "${u}.sha256" -o "$ARCHIVE.sha256.new"; then
      rm -f "$ARCHIVE.sha256.new"
      echo "   [!] no checksum file at this mirror (or no network); next one."
      continue
    fi
    want="$(sha_expected "$ARCHIVE.sha256.new")"
    [[ "$want" =~ ^[0-9a-f]{64}$ ]] || { rm -f "$ARCHIVE.sha256.new"; echo "   [!] invalid .sha256 file; next mirror."; continue; }
    if [[ "$u" != "$(state_get ROOTFS_URL)" ]]; then
      rm -f "$ARCHIVE" "$ARCHIVE.sha256"
      state_del ROOTFS_SHA256
      state_set ROOTFS_URL "$u"
    fi
    mv -f "$ARCHIVE.sha256.new" "$ARCHIVE.sha256"
    if [[ -s "$ARCHIVE" && "$(sha_of "$ARCHIVE")" == "$want" ]]; then
      echo "   the file downloaded earlier is already complete."
    elif ! fetch_resumable "$u" "$ARCHIVE"; then
      echo "   [!] download from $u did not complete; trying the next mirror. Rerunning the installer later continues the partial download of the last mirror that answered."
      continue
    fi
    got="$(sha_of "$ARCHIVE")"
    if [[ "$got" != "$want" ]]; then
      echo "   [!] checksum mismatch; downloading this file again from the start."
      rm -f "$ARCHIVE"
      if ! fetch_resumable "$u" "$ARCHIVE" || [[ "$(sha_of "$ARCHIVE")" != "$want" ]]; then
        rm -f "$ARCHIVE"
        echo "   [!] still no matching checksum from $u; next mirror."
        continue
      fi
    fi
    state_set ROOTFS_SHA256 "$want"
    ARCHIVE_URL="$u"
    ROOTFS_READY=1
    echo "== Minirootfs downloaded from $u"
    return 0
  done
  die "Could not download the Alpine minirootfs from any mirror. Run the same command again to continue, or download alpine-minirootfs-*-aarch64.tar.gz and its .sha256 with the ChromeOS browser into /var/tmp, then re-run with --pmos /var/tmp/<file>."
}

drain_tty() {
  [[ -t 0 ]] || return 0
  local junk
  # the read value only serves to drain the terminal
  # shellcheck disable=SC2034
  while IFS= read -r -s -t 0.2 -n 4096 junk; do :; done 2>/dev/null || true
}
read_hidden() {
  local c rest LC_ALL=C
  HIDDEN_REPLY=""
  drain_tty
  printf '%s' "$1" >&2
  while :; do
    c=""
    IFS= read -r -s -n 1 c || break
    case "$c" in
      ""|$'\r'|$'\n') break ;;
      $'\x7f'|$'\b')
        if [[ -n "$HIDDEN_REPLY" ]]; then HIDDEN_REPLY="${HIDDEN_REPLY%?}"; printf '\b \b' >&2; fi ;;
      $'\x15')
        while [[ -n "$HIDDEN_REPLY" ]]; do HIDDEN_REPLY="${HIDDEN_REPLY%?}"; printf '\b \b' >&2; done ;;
      $'\e')
        rest=""; IFS= read -r -s -t 0.05 -n 1 rest || true
        if [[ "$rest" == "[" || "$rest" == "O" ]]; then
          while IFS= read -r -s -t 0.05 -n 1 rest; do [[ -z "$rest" || "$rest" == [@-~] ]] && break; done || true
        fi ;;
      *) HIDDEN_REPLY+="$c"; printf '*' >&2 ;;
    esac
  done
  printf '\n' >&2
}

password_problem() {
  local p="$1" lower LC_ALL=C
  if (( ${#p} < PASS_MIN )); then echo "Too short: use at least $PASS_MIN characters."; return 0; fi
  lower="${p,,}"
  case "$lower" in
    *user*|root*|password*|motdepasse*|12345678*|azerty*|qwerty*|postmarket*)
      echo "This password is (or contains) the default one, or is too common."; return 0 ;;
  esac
  if [[ ! "$p" =~ ^[\ -~]+$ ]]; then echo "Use plain ASCII characters only (no accents, no Tab)."; return 0; fi
  if [[ "$p" == *:* ]]; then echo "The password must not contain a colon (:)."; return 0; fi
  if [[ "$KEYMAP" != us && "${TARKIN_PASSWORD_ANY_CHARS:-0}" != 1 && ! "$p" =~ ^[bcdefghijklnoprstuvxBCDEFGHIJKLNOPRSTUVX]+$ ]]; then
    echo "Only the letters b c d e f g h i j k l n o p r s t u v x (lower or upper case) are allowed, see above."
    return 0
  fi
  return 1
}
read_password() {
  local p1 p2 why tries
  if [[ -n "${TARKIN_PASSWORD_FILE:-}" ]]; then
    [[ -f "$TARKIN_PASSWORD_FILE" && -r "$TARKIN_PASSWORD_FILE" ]] || die "TARKIN_PASSWORD_FILE: cannot read $TARKIN_PASSWORD_FILE"
    p1=""
    IFS= read -r p1 < "$TARKIN_PASSWORD_FILE" || true
    p1="${p1%$'\r'}"
    if why="$(password_problem "$p1")"; then die "TARKIN_PASSWORD_FILE: $why"; fi
    USER_PASS="$p1"
    echo "== Password for user read from TARKIN_PASSWORD_FILE (delete that file after the install)."
    return 0
  fi
  [[ -t 0 ]] || die "A password for the user 'user' is required and this run is not interactive. Put it on the first line of a root-only file and set TARKIN_PASSWORD_FILE=/path/to/file (the default is never kept)."
  echo
  echo "== Choose the password of the user 'user' (used for sudo on the stick). It is required:"
  echo "   the root account will be locked (sudo is used instead)."
  echo "   At least $PASS_MIN characters, not 'user'."
  if [[ "$KEYMAP" != us && "${TARKIN_PASSWORD_ANY_CHARS:-0}" != 1 ]]; then
    echo "   IMPORTANT: this VT2 console types as a US (QWERTY) keyboard, but the stick will use the"
    echo "   '$KEYMAP' layout. To get the same password on both, use ONLY these letters, whose keys are the"
    echo "   same on QWERTY, AZERTY and QWERTZ:  b c d e f g h i j k l n o p r s t u v x  (upper or lower case)."
    echo "   No digits, no symbols, no a q w z y m. Set TARKIN_PASSWORD_ANY_CHARS=1 to lift this rule."
  fi
  for tries in 1 2 3 4 5; do
    read_hidden "Password for user (each key shows as *): "; p1="$HIDDEN_REPLY"
    if why="$(password_problem "$p1")"; then echo "[!] $why"; continue; fi
    read_hidden "Same password again: "; p2="$HIDDEN_REPLY"
    if [[ "$p1" != "$p2" ]]; then
      echo "[!] The two entries differ (${#p1} then ${#p2} characters). Try again: watch the number of * on each line."
      continue
    fi
    USER_PASS="$p1"
    HIDDEN_REPLY=""
    return 0
  done
  die "No valid password after $tries tries. Nothing was written to the stick."
}

tarkin_step "Preparation du rootfs postmarketOS"
get_rootfs

(( ROOTFS_READY || DRY_RUN )) || die "Root filesystem archive missing: $ARCHIVE"
if (( ROOTFS_READY )); then
  if [[ -f "$ARCHIVE.sha256" ]]; then
    expected_sha="$(sha_expected "$ARCHIVE.sha256")"
    [[ "$expected_sha" =~ ^[0-9a-f]{64}$ ]] || die "Invalid SHA256 checksum format in $ARCHIVE.sha256"
    actual_sha="$(sha_of "$ARCHIVE")"
    [[ "$actual_sha" == "$expected_sha" ]] || die "Root filesystem checksum mismatch; refusing to erase the USB drive."
  fi
  if [[ "$ARCHIVE_URL" == http://* && "${ALLOW_INSECURE_HTTP:-0}" != 1 ]]; then
    die "The root filesystem came over plain http. Download it and its .sha256 with the ChromeOS browser over https into /var/tmp and run again, or set ALLOW_INSECURE_HTTP=1 to accept the risk."
  fi
fi

SKIP_WIFI=0
if (( RESUMING )) && step_done wifi; then
  SKIP_WIFI=1
  echo "== Wi-Fi: configured by the interrupted run, kept."
fi
if (( ! SKIP_WIFI )); then
  if [[ -z "$WIFI_SSID" && "${ALLOW_NO_WIFI:-0}" != 1 && -f /var/cache/shill/default.profile ]]; then
    echo "== Reading the saved Wi-Fi network from ChromeOS..."
    prof=/var/cache/shill/default.profile
    shill_field() {
      awk -v want="$1" '
        /^\[/ { if (found) exit; sec = ($0 ~ /^\[wifi_/); name = ""; pass = ""; next }
        sec && /^Name=/ { name = substr($0, 6); found = 1 }
        sec && /^WiFi\.Passphrase=/ { pass = substr($0, 17) }
        END { if (found) print (want == "name" ? name : pass) }' "$prof"
    }
    WIFI_SSID="$(shill_field name)"
    psk="$(shill_field pass)"
    case "$psk" in rot47:*) psk="$(printf '%s' "${psk#rot47:}" | tr '!-~' 'P-~!-O')";; esac
    WIFI_PASS="$psk"
  fi
  if [[ -n "$WIFI_SSID" && -z "$WIFI_PASS" ]] && (( ! DRY_RUN )); then
    if [[ -t 0 ]]; then
      read_hidden "Wi-Fi passphrase for '$WIFI_SSID' (each key shows as *): "; WIFI_PASS="$HIDDEN_REPLY"; HIDDEN_REPLY=""
    fi
    [[ -n "$WIFI_PASS" ]] || die "No Wi-Fi passphrase provided; omit --wifi-ssid or rerun interactively."
  fi
  if [[ -z "$WIFI_SSID" ]]; then
    echo "[i] No Wi-Fi network configured. After booting, use  sudo tarkin-wifi \"NetworkName\"  in the terminal."
  fi
  if [[ -n "$WIFI_SSID" ]] && (( ! DRY_RUN )); then
    [[ "$WIFI_SSID" != *$'\n'* && "$WIFI_SSID" != *$'\r'* ]] || die "SSIDs containing line breaks are not supported."
    (( ${#WIFI_PASS} >= 8 && ${#WIFI_PASS} <= 63 )) || die "Only WPA2-PSK passphrases (8-63 characters) are supported."
    [[ -z "${WIFI_COUNTRY:-}" || "$WIFI_COUNTRY" =~ ^[A-Z]{2}$ ]] || die "WIFI_COUNTRY must be two capital letters, e.g. FR."
  fi
fi

if [[ "${ALLOW_NO_PKGS:-0}" != 1 ]] && ! { (( RESUMING )) && step_done packages; }; then
  echo "== Checking network access to the postmarketOS package repository..."
  PMOS_REPO="$(pmos_repo_url)" \
    || die "Cannot reach the postmarketOS package repository (mirror.postmarketos.org) from this shell. Check that ChromeOS has internet (Wi-Fi connected), try another network (a phone hotspot), or set ALLOW_NO_PKGS=1 to install without the postmarketOS packages (the stick then has only the plain Alpine base and no terminal)."
  echo "   repository: $PMOS_REPO"
fi

NEED_PASSWORD=1
if (( RESUMING )) && step_done password; then
  NEED_PASSWORD=0
  echo "== Password for user: set by the interrupted run, kept."
fi

# busy_list: what is holding the stick.
#
# The `|| true` is not enough on its own. tarkin_stick_blockers ends with a
# `while ... done < ...` loop, and a loop whose last command failed returns
# non-zero even though the function's own `return 0` comes after it -- except
# that an ERR trap fires at the failing command, before that return. Under
# `set -e` the installer therefore died with "Error on line ... busy_list" on a
# machine where NOTHING was using the stick, which is every normal run. The
# helper is correct; running it inside a shell that traps ERR is not. Turning
# the option off around the call makes the helper's own status the only thing
# that matters, which is what this function is for.
busy_list() {
  local out rc
  set +e
  out="$(tarkin_stick_blockers "$DEV" 2>/dev/null)"
  rc=$?
  set -e
  printf '%s\n' "$out"
  (( rc == 0 )) || true
  return 0
}
show_busy() { printf '%s\n' "$1" | cut -f2- | sed 's/^/      - /'; }
stop_busy() {
  {
    echo "[-] $DEV is in use, so it was not $2. What uses it:"
    show_busy "$1"
    echo "    Close the programs listed, eject the stick in the Files app (or unplug it and plug it in again"
    echo "    without opening the Files app), then run the same command again."
    echo "    $3"
  } >&2
  exit 1
}

settle() {
  udevadm settle --timeout=15 2>/dev/null || sleep 2
}

echo "== Checking that nothing uses $DEV..."
stage "killed-by-user check: nothing is using $DEV"
for _ in 1 2 3; do
  busy="$(busy_list)"
  hard="$(printf '%s\n' "$busy" | grep -v -e '^mount-here' -e '^mount-other' -e '^$' || true)"
  [[ -n "$hard" ]] || break
  settle
  sleep 2
done
mounted="$(printf '%s\n' "$busy" | grep -e '^mount-here' -e '^mount-other' || true)"
if [[ -n "$hard" ]]; then
  stop_busy "$hard" "touched" "Nothing was changed."
fi
if [[ -n "$mounted" ]]; then
  echo "   Mounted now; unmounted before anything is written:"
  show_busy "$mounted"
else
  echo "   Not mounted, not open, no swap, no device-mapper or RAID on it."
fi

if (( DRY_RUN )); then
  echo
  echo "== Plan for $DEV (dry run):"
  plan() { if (( RESUMING )) && step_done "$1"; then echo "   skip  $2 (done earlier)"; else echo "   do    $2"; fi; }
  echo "   do    re-sign the running ChromeOS kernel ($part_kern, $KVER) with the developer keys"
  echo "   do    turn USB boot on: $(tarkin_usb_boot_flags | head -n 1 || true)=1 dev_boot_signed_only=0 (now: $(tarkin_usb_boot_state 2>/dev/null || echo unknown))"
  [[ -z "$mounted" ]] || echo "   do    unmount the partitions of $DEV listed above, and stop if one stays in use"
  if (( KERNEL_SLOT )); then
    plan partition "partition $DEV (ChromeOS GPT: p1 kernel, p2 root, p3 KERN-EXP reserved) - ERASES the stick"
  else
    plan partition "partition $DEV (ChromeOS GPT: p1 kernel, p2 root) - ERASES the stick"
  fi
  plan extract "format $part2 and extract the Alpine aarch64 minirootfs (the postmarketOS base)"
  echo "   do    copy the Tarkin files (rootfs/), fstab, keyboard layout $KEYMAP"
  if [[ "$(state_get MODULES_KVER)" == "$KVER" ]] && (( RESUMING )); then
    echo "   skip  ChromeOS kernel modules and firmware ($KVER, done earlier)"
  else
    echo "   do    copy the ChromeOS kernel modules and firmware ($KVER)"
  fi
  [[ "${ALLOW_NO_PKGS:-0}" == 1 ]] && echo "   skip  packages (ALLOW_NO_PKGS=1)" || plan packages "install the terminal, Wi-Fi tools and sudo (apk in a chroot)"
  plan password "set the password of user (asked before writing), lock root"
  if (( SKIP_WIFI )); then echo "   skip  Wi-Fi (done earlier)"; elif [[ -n "$WIFI_SSID" ]]; then echo "   do    Wi-Fi for the network '$WIFI_SSID'"; else echo "   skip  Wi-Fi (none configured)"; fi
  echo "   do    write and verify the signed kernel on $part1"
  echo "== Dry run finished; nothing was changed."
  RESUMABLE=0
  exit 0
fi

if (( NEED_PASSWORD )); then
  read_password
fi

# ---------------------------------------------------------------------------
# Stage 4 - the kernel, before anything is written to the stick
# ---------------------------------------------------------------------------
# Order matters: the rootfs download, the repack and the FIT validation all
# happen here, while the stick is still untouched. If the kernel cannot be
# recovered this exits with a diagnostic and the stick is exactly as it was --
# rather than the old behaviour, where a failure after partitioning left a stick
# with a partition table and nothing in it.
if (( RESUMING )); then
  echo "Resuming          : finished steps are skipped; unfinished ones are redone on $DEV."
else
  echo "WARNING: all data on $DEV will be erased."
fi
echo

tarkin_step "Recuperation du noyau ChromeOS"
if (( ! RESUMING )) || ! step_done kernel; then
  echo "== Preparing the kernel from this Chromebook (read-only on ChromeOS)"
  KERNEL_TMP_DIR="$(mktemp -d "$WORK/tarkin-kernel.XXXXXX")"

  # 1. Read the running kernel partition and keep the recovery copy. This is the
  #    only artefact that exists nowhere else, so it is taken first.
  echo "   reading $part_kern ..."
  tarkin_recover_kernel "$KERNEL_TMP_DIR" "$CMDLINE" \
    || die "cannot prepare a bootable kernel: $(rc_last)
    Nothing was written to $DEV. ChromeOS is untouched."
  mv "$KERNEL_TMP_DIR/chromeos/stock.bin" "$KERNEL_TMP_DIR/stock.bin"
  mv "$KERNEL_TMP_DIR/chromeos/kernel.bin" "$KERNEL_TMP_DIR/kernel.bin"
  cp "$KERNEL_TMP_DIR/chromeos/recovery.txt" "$KERNEL_TMP_DIR/recovery.txt" 2>/dev/null || true
  printf '%s\n' "$CMDLINE" > "$KERNEL_TMP_DIR/cmdline"
  echo "   stock  : $TARKIN_STOCK_SHA256"
  echo "   signed : $TARKIN_REPACK_SHA256 (verified: $TARKIN_VERIFY_METHOD)"

  # 2. Validate the payload that will actually be handed to the firmware: the
  #    FIT, the kernel node, the board DTB and the five overlays. A repack
  #    copies the body verbatim, so if the body is wrong, signing it only makes
  #    a well-formed partition that boots to a black screen.
  echo "== Validating the kernel payload the firmware will load"
  if ! bash "$REPO_ROOT/scripts/chromeos/inspect-fit.sh" "$KERNEL_TMP_DIR/stock.bin" \
        > "$KERNEL_TMP_DIR/fit-report.txt" 2>&1; then
    sed 's/^/     /' "$KERNEL_TMP_DIR/fit-report.txt" >&2
    die "the ChromeOS kernel on this machine is not the Tarkin FIT (see above).
    A repack cannot add a device tree that is not there, so this stick could
    never boot with a display, a keyboard or eMMC. Nothing was written to $DEV."
  fi
  grep -E 'kind|images |board DTB|\[' "$KERNEL_TMP_DIR/fit-report.txt" | sed 's/^/     /' || true
  echo "   [ok] the payload carries the Tarkin DTB and all five overlays"
  echo "   [ok] signature verified against the developer keys on this machine"
  echo "        (this proves the format and the key use; whether this board's"
  echo "         GBB trusts the subkey is a property of the machine, not of the file)"

  (( $(stat -c %s "$KERNEL_TMP_DIR/kernel.bin") <= 64 * 1024 * 1024 )) \
    || die "the signed kernel exceeds the 64 MiB kernel partition. Nothing was written to $DEV."
  state_set KERNEL_DIR "$KERNEL_TMP_DIR"
  (( DRY_RUN )) || mark_done kernel
else
  echo "== [resume] the kernel was prepared earlier; reading it back from the last run."
  KERNEL_TMP_DIR="$(state_get KERNEL_DIR)"
  [[ -s "$KERNEL_TMP_DIR/kernel.bin" ]] \
    || die "--resume: the prepared kernel is gone from $KERNEL_TMP_DIR (a reboot clears /var/tmp). Run without --resume."
fi

# ---------------------------------------------------------------------------
# Stage 5 - the user's decision, asked once, last
# ---------------------------------------------------------------------------
# Everything above is read-only on ChromeOS and nothing has touched the stick
# yet, so this is the last moment at which "no" costs nothing.
echo
echo "Target USB device : $DEV"
echo "Stock kernel      : $part_kern ($KVER)"
echo "Everything on $DEV will be ERASED. ChromeOS on the internal eMMC is not touched."
tarkin_step "Confirmation avant effacement"
# The one destructive question. Everything above this line is read-only on the
# stick, and everything that can be checked has been checked.
confirm_target

echo "[i] $(date -u +%FT%TZ) v$TARKIN_VERSION $( (( RESUMING )) && echo resume || echo fresh) install on $DEV."
STAGES_RUN=1
RESUMABLE=1
if (( ! RESUMING )); then
  state_del "${STICK_STEPS[@]}"
fi
state_set KEYMAP "$KEYMAP"
# Remember whether the third partition was asked for: a resume must not silently
# produce a stick without the slot the first run reserved, nor add one on a
# resumed stick whose partition table is already written.
state_set KERNEL_SLOT "$KERNEL_SLOT"
save_sysctl
throttle_writeback

# The kernel was prepared and validated in stage 4, before the stick was touched.
echo "== Kernel ready: ${TARKIN_STOCK_SHA256:-(from the previous run)} -> $( [[ -s "$KERNEL_TMP_DIR/kernel.bin" ]] && sha256sum "$KERNEL_TMP_DIR/kernel.bin" | awk '{ print $1 }' || echo '?' )"
echo "   prepared in $KERNEL_TMP_DIR (stock.bin is the recovery copy; keep the log)"

# Firmware switches come after the kernel exists and after the user said yes --
# changing them for an install that then failed would leave the machine with USB
# boot allowed and nothing to boot. This never touches the GBB or write
# protection: it sets two ChromeOS NVRAM boot switches and reads them back.
echo "== Enabling developer-mode USB boot..."
tarkin_enable_usb_boot || die "crossystem did not enable USB boot of developer-signed kernels (see the line above)."
echo "   $(tarkin_usb_boot_state) dev_boot_signed_only=$(crossystem dev_boot_signed_only)"

unmount_all() {
  local p _
  for p in "$DEV"?*; do
    is_device "$p" || continue
    for _ in 1 2 3; do
      findmnt -rn -S "$p" >/dev/null 2>&1 || break
      umount "$p" 2>/dev/null \
        || { command -v udisksctl >/dev/null 2>&1 && udisksctl unmount -b "$p" >/dev/null 2>&1; } \
        || sleep 1
    done
  done
  return 0
}
release_stick() {
  local b="" _
  for _ in 1 2 3 4 5; do
    unmount_all
    settle
    b="$(busy_list)"
    [[ -n "$b" ]] || return 0
    sleep 2
  done
  stop_busy "$b" "$1" "$2"
}
reread_table() {
  sync
  blockdev --flushbufs "$DEV" 2>/dev/null || true
  if command -v partx >/dev/null 2>&1 && partx -u "$DEV" 2>/dev/null; then
    :
  elif command -v partprobe >/dev/null 2>&1 && partprobe "$DEV" 2>/dev/null; then
    :
  else
    blockdev --rereadpt "$DEV" 2>/dev/null || true
  fi
  settle
}
# wipe_old_signatures: erase every trace of whatever lived on the stick before,
# so an old Arch Linux install, an EFI+GRUB layout, an old postmarketOS, or any
# other content cannot survive into the new postmarketOS stick.
#
# It wipes:
#   * the first 1 MiB (MBR, GPT primary header, partition table,
#     and the gap where GRUB stage1.5 may live);
#   * the first 4 MiB of each existing partition (filesystem superblocks,
#     boot sectors, old signatures);
#   * the last 1 MiB of the disk (backup GPT header and partition table).
#
# After this, cgpt create writes a clean ChromeOS GPT and nothing from the
# previous layout remains.
# wipe_old_signatures: erase every trace of whatever lived on the stick before,
# so an old Arch Linux install, an EFI+GRUB layout, an old postmarketOS, or any
# other content cannot survive into the new postmarketOS stick.
#
# It wipes:
#   * the first 1 MiB (MBR, GPT primary header, partition table,
#     and the gap where GRUB stage1.5 may live);
#   * the first 4 MiB of each existing partition (filesystem superblocks,
#     boot sectors, old signatures);
#   * the last 1 MiB of the disk (backup GPT header and partition table).
#
# After this, cgpt create writes a clean ChromeOS GPT and nothing from the
# previous layout remains.
#
# Safety contract (every check runs before the first byte is written):
#   * $DEV must be a whole block device (-b test);
#   * no partition of $DEV may be mounted;
#   * every dd error aborts the function (no || true);
#   * partition start sectors are validated against the device size;
#   * blockdev --getsz failure aborts instead of silently skipping the
#     backup-GPT zone;
#   * a final sync guarantees all zeroes are on the media before cgpt create.
wipe_old_signatures() {
  local name start p total end_sectors dev_size
  TARKIN_SYS="${TARKIN_SYS:-/sys}"
  name="$(basename "$DEV")"

  # The target must be a block device. A regular file or a symlink to one is
  # refused here: dd would write to it silently otherwise. Use tarkin_is_block
  # so that TARKIN_TEST_ALLOW_REGULAR=1 (test fixtures) is honoured.
  tarkin_is_block "$DEV" || die "wipe_old_signatures: $DEV is not a block device; refusing to write"

  # No partition of this disk may be mounted. A mounted filesystem's superblock
  # would be corrupted by the zeroing below.
  for p in "$TARKIN_SYS/block/$name/$name"*; do
    [[ -d "$p" ]] || continue
    local pname
    pname="$(basename "$p")"
    if findmnt -rn -S "/dev/$pname" >/dev/null 2>&1; then
      die "wipe_old_signatures: /dev/$pname is mounted; refusing to wipe $DEV"
    fi
  done

  # First 1 MiB: MBR, GPT primary header, partition entries,
  # pre-first-partition gap (where GRUB stage1.5 may live).
  dd if=/dev/zero of="$DEV" bs=512 count=2048 conv=notrunc,fsync status=none \
    || die "wipe_old_signatures: failed to zero the first 1 MiB of $DEV"

  # Size of the device, in 512-byte sectors, for bounds checks below.
  dev_size="$(blockdev --getsz "$DEV" 2>/dev/null)" \
    || die "wipe_old_signatures: cannot read the size of $DEV (blockdev failed)"
  [[ "$dev_size" =~ ^[0-9]+$ ]] \
    || die "wipe_old_signatures: invalid device size for $DEV: '$dev_size'"

  # Start of each existing partition: superblocks, boot sectors, old signatures.
  for p in "$TARKIN_SYS/block/$name/$name"*; do
    [[ -e "$p/start" ]] || continue
    start="$(cat "$p/start" 2>/dev/null)" || continue
    [[ "$start" =~ ^[0-9]+$ ]] || continue
    # The start sector must be inside the device, and the 4 MiB wipe must not
    # run past the end of the disk.
    (( start < dev_size )) \
      || die "wipe_old_signatures: partition start $start exceeds device size $dev_size on $DEV"
    local wipe_end=$(( start + 8192 ))
    (( wipe_end <= dev_size )) \
      || die "wipe_old_signatures: partition wipe would exceed device size on $DEV"
    dd if=/dev/zero of="$DEV" bs=512 seek="$start" count=8192 conv=notrunc,fsync status=none \
      || die "wipe_old_signatures: failed to zero partition starting at sector $start on $DEV"
  done

  # Last 1 MiB: backup GPT header and partition table.
  if (( dev_size > 4096 )); then
    end_sectors=$(( dev_size - 2048 ))
    dd if=/dev/zero of="$DEV" bs=512 seek="$end_sectors" count=2048 conv=notrunc,fsync status=none \
      || die "wipe_old_signatures: failed to zero the last 1 MiB of $DEV"
  fi

  # Guarantee every zeroed byte is on the physical media before cgpt create
  # rewrites the partition table.
  sync
}
echo "== Unmounting existing partitions on $DEV..."
stage "old partitions released"
release_stick "partitioned or formatted" "Nothing was written to it."

tarkin_step "Partitionnement de la cle USB"
if (( RESUMING )) && step_done partition; then
  echo "== [resume] Partition table of $DEV already written; kept."
  cgpt show "$DEV"
else
  stage "partition table written to $DEV"
  echo "== Partitioning $DEV (ChromeOS GPT: p1 kernel, p2 root)..."
  state_del "${FS_STEPS[@]}" STEP_partition STICK_PARTUUID
  total_sectors="$(blockdev --getsz "$DEV")"
  (( total_sectors > 139264 + 4 * 2097152 )) || die "USB device is too small (the system needs about 4 GiB on the stick; 8 GiB or more is recommended, 16 GiB comfortable)."
  wipe_old_signatures
  cgpt create "$DEV" || die "cgpt create $DEV failed: could not write the partition table"
  cgpt boot -p "$DEV" || die "cgpt boot -p $DEV failed: could not set boot priority"
  cgpt add -i 1 -t kernel -b 8192 -s 131072 -l KERN-A -S 1 -T 1 -P 15 "$DEV" \
    || die "cgpt add kernel partition (p1) failed"
  if (( KERNEL_SLOT )); then
    # p3 sits at the end, so p2 keeps a simple geometry; the experimental kernel
    # never lands before the filesystem.
    slot3_start=$((total_sectors - 131072 - 2048))
    cgpt add -i 2 -t data -b 139264 -s $((slot3_start - 139264)) -l PMOS "$DEV" \
      || die "cgpt add root partition (p2) failed"
    cgpt add -i 3 -t kernel -b "$slot3_start" -s 131072 -l KERN-EXP -S 1 -T 1 -P 4 "$DEV" \
      || die "cgpt add experimental kernel partition (p3) failed"
    echo "   Experimental kernel slot reserved: p3 KERN-EXP (64 MiB, priority 4, never tried)"
  else
    cgpt add -i 2 -t data -b 139264 -s $((total_sectors - 139264 - 2048)) -l PMOS "$DEV" \
      || die "cgpt add root partition (p2) failed"
  fi
  expected2=$(( $(cgpt show -i 2 -s "$DEV" 2>/dev/null || echo $((total_sectors - 139264 - 2048)) ) ))
  size2=0
  for _ in 1 2 3 4 5; do
    reread_table
    size2="$(blockdev --getsz "$part2" 2>/dev/null || echo 0)"
    (( size2 >= expected2 - 4096 )) && break
    unmount_all
    sleep 2
  done
  cgpt show "$DEV"
  is_device "$part1" && is_device "$part2" || die "Partition device nodes did not appear for $DEV."
  if (( size2 < expected2 - 4096 )); then
    busy="$(busy_list)"
    [[ -z "$busy" ]] || stop_busy "$busy" "formatted" "The kernel still sees the OLD partition table because of this."
  fi
  (( size2 >= expected2 - 4096 )) \
    || die "The kernel still sees the OLD partition table ($part2 is $size2 sectors, expected about $expected2). Nothing was written to it. Unplug the stick, plug it in again WITHOUT opening the Files app, then run the installer again."
  state_set STICK_PARTUUID "$(cgpt show -i 2 -u "$DEV" | tr '[:upper:]' '[:lower:]')"
  mark_done partition
fi
is_device "$part1" && is_device "$part2" \
  || die "Partition device nodes $part1 / $part2 are missing. Unplug and replug the stick, then run again."

STICK_MARK_DIR="$MNT/var/lib/tarkin"
STICK_MARK="$STICK_MARK_DIR/install-extracted"
if (( RESUMING )) && step_done extract; then
  echo "== [resume] Root filesystem already extracted; mounting it."
  release_stick "mounted" "The extracted files on it are kept."
  mkdir -p "$MNT"
  mount "$part2" "$MNT"
  [[ -f "$STICK_MARK" ]] \
    || die "The progress file says the rootfs was extracted, but $part2 does not carry the marker. Start over without resuming (answer n when asked), which erases the stick again."
else
  echo "== Formatting $part2 as ext4 (label PMOS)..."
  state_del "${FS_STEPS[@]}"
  release_stick "formatted" "The partition table is written; run the same command again to resume."
  if ! mkfs.ext4 -F -L PMOS "$part2"; then
    echo "[!] mkfs.ext4 refused $part2; checking again what holds it..." >&2
    release_stick "formatted" "The partition table is written; run the same command again to resume."
    mkfs.ext4 -F -L PMOS "$part2" \
      || die "mkfs.ext4 still refuses $part2 and no program, mount, swap or device-mapper was found on it. Unplug the stick, plug it in again without opening the Files app, then run the same command again."
  fi
  mkdir -p "$MNT"
  mount "$part2" "$MNT"
  avail_kb="$(df -Pk "$MNT" | awk 'NR==2 {print $4}')"
  (( avail_kb >= 3 * 1048576 )) || die "Only $((avail_kb / 1024)) MiB free on the new root filesystem (need 3 GiB). Unplug and replug the stick, then run the installer again."
  echo "== Extracting the root filesystem..."
  bsdtar -xpf "$ARCHIVE" -C "$MNT" \
    || die "bsdtar extraction of $ARCHIVE into $MNT failed: the root filesystem could not be installed"
  sync
  mkdir -p "$STICK_MARK_DIR"
  date -u +%FT%TZ > "$STICK_MARK"
  sync
  mark_done extract
fi
ROOT_PARTUUID="$(blkid -s PARTUUID -o value "$part2")"
[[ -n "$ROOT_PARTUUID" ]] || die "Could not read PARTUUID for $part2."

echo "== Installing Tarkin configuration..."
stage "root filesystem extracted to $part2"
printf 'PARTUUID=%s / ext4 defaults,noatime 0 1\n' "$ROOT_PARTUUID" > "$MNT/etc/fstab"
echo "google-tarkin" > "$MNT/etc/hostname"
# The desktop account: 'user' by default (TARKIN_USER in scripts/lib-tarkin.sh),
# override with TARKIN_USER=... when running the installer.
HOME_DIR="/home/$TARKIN_USER"
cp -R --no-preserve=ownership "$REPO_ROOT/rootfs/." "$MNT/"

# Service files that must know the desktop account carry @TARKIN_USER@; the
# installer is the only place that knows it. Replace it in every copied file.
while IFS= read -r f; do
  grep -q '@TARKIN_USER@' "$f" 2>/dev/null || continue
  sed -i "s|@TARKIN_USER@|$TARKIN_USER|g" "$f"
done < <(grep -rl '@TARKIN_USER@' "$MNT/etc" 2>/dev/null || true)
( cd "$REPO_ROOT/rootfs" && find . -type f ) | while read -r f; do
  chown 0:0 "$MNT/$f"
  case "$f" in
    ./usr/local/bin/*|./usr/local/sbin/*|./usr/local/libexec/*|./etc/init.d/*|./etc/local.d/*.start) chmod 755 "$MNT/$f" ;;
    *) chmod 644 "$MNT/$f" ;;
  esac
done
( cd "$REPO_ROOT/rootfs" && find . -type l ) | while read -r f; do
  chown -h 0:0 "$MNT/$f"
done

# The eMMC installer, on the stick, where the task says it must be:
# /usr/local/sbin/install-emmc.sh, run as `sudo install-emmc.sh` after booting
# from USB. It is copied, never invoked: this installer never writes to the
# eMMC, and install-emmc.sh's own gates refuse a target that is not internal
# MMC. It needs the libraries and the recovery helpers next to it, because on
# the stick there is no repository checkout to source them from.
echo "== Installing the optional eMMC installer on the stick..."
mkdir -p "$MNT/usr/local/sbin" "$MNT/usr/local/lib/tarkin" \
         "$MNT/usr/local/libexec/tarkin/emmc"
install -m 0755 "$REPO_ROOT/install/install-emmc.sh" \
  "$MNT/usr/local/sbin/install-emmc.sh" \
  || die "Could not copy install-emmc.sh onto the stick."
for lib in lib-tarkin lib-target lib-modules lib-chromeos lib-kernel-recovery; do
  install -m 0644 "$REPO_ROOT/scripts/$lib.sh" \
    "$MNT/usr/local/lib/tarkin/$lib.sh" \
    || die "Could not copy scripts/$lib.sh onto the stick."
done
# scripts/vboot/ is where lib-kernel-recovery.sh looks for its verifier: it
# resolves "<its own directory>/vboot/vboot_kernel.py". The libraries are in
# /usr/local/lib/tarkin, so the verifier goes UNDER that directory, not next to
# the installer script. Putting it anywhere else means the verifier is silently
# not found and tarkin_verify_kernel falls back to futility alone.
if [[ -d "$REPO_ROOT/scripts/vboot" ]]; then
  cp -R --no-preserve=ownership "$REPO_ROOT/scripts/vboot" \
    "$MNT/usr/local/lib/tarkin/" \
    || die "Could not copy the vboot verifiers onto the stick."
fi
# The kernel blob this machine accepted, kept beside the installer: the eMMC
# install needs a signed payload, and the blob that just booted this stick is
# the only one known to be accepted by this machine's firmware.
if [[ -s "$KERNEL_TMP_DIR/kernel.bin" ]]; then
  install -m 0644 "$KERNEL_TMP_DIR/kernel.bin" \
    "$MNT/usr/local/libexec/tarkin/emmc/kernel.bin" \
    || echo "[!] could not keep a copy of the kernel for install-emmc.sh" >&2
fi

# postmarketOS user: create it if the rootfs does not have it
USER_UID="$(awk -F: -v u="$TARKIN_USER" '$1 == u { print $3 }' "$MNT/etc/passwd" 2>/dev/null || true)"
USER_GID="$(awk -F: -v u="$TARKIN_USER" '$1 == u { print $4 }' "$MNT/etc/passwd" 2>/dev/null || true)"
if [[ -z "$USER_UID" ]]; then
  echo "== Creating the '$TARKIN_USER' account..."
  in_chroot adduser -D -u 1000 -G users -s /bin/sh "$TARKIN_USER" 2>/dev/null || \
  in_chroot adduser -D -s /bin/sh "$TARKIN_USER" 2>/dev/null || \
  echo "[!] Could not create user '$TARKIN_USER' with adduser; creating it manually."
  if ! grep -q "^$TARKIN_USER:" "$MNT/etc/passwd"; then
    echo "$TARKIN_USER:x:1000:1000::$HOME_DIR:/bin/sh" >> "$MNT/etc/passwd"
    echo "$TARKIN_USER:x:1000:" >> "$MNT/etc/group"
  fi
  USER_UID=1000; USER_GID=1000
fi
USER_UID="${USER_UID:-1000}"; USER_GID="${USER_GID:-1000}"
[[ -d "$MNT$HOME_DIR" ]] || { mkdir -p "$MNT$HOME_DIR"; chown "$USER_UID:$USER_GID" "$MNT$HOME_DIR"; }

# sudo for the user (wheel group)
[[ -d "$MNT/etc/sudoers.d" ]] || install -d -m 750 "$MNT/etc/sudoers.d"
echo '%wheel ALL=(ALL:ALL) ALL' > "$MNT/etc/sudoers.d/10-wheel"; chmod 440 "$MNT/etc/sudoers.d/10-wheel"

mkdir -p "$MNT/etc/tarkin"
printf 'XKB_DEFAULT_LAYOUT=%s\nTARKIN_SESSION=terminal\nTARKIN_USER=%s\n' "$KEYMAP" "$TARKIN_USER" > "$MNT/etc/tarkin/console.env"
chmod 644 "$MNT/etc/tarkin/console.env"
printf '%s\n' "$TARKIN_VERSION" > "$MNT/etc/tarkin/version"
chmod 644 "$MNT/etc/tarkin/version"
printf '%s\n' "$KVER" > "$MNT/etc/tarkin/kernel-release"
chmod 644 "$MNT/etc/tarkin/kernel-release"
mkdir -p "$MNT/var/log"

if [[ "$(state_get MODULES_KVER)" == "$KVER" ]]; then
  echo "== [resume] ChromeOS kernel modules ($KVER) and firmware already copied."
else
  echo "== Copying ChromeOS kernel modules ($KVER) and firmware..."
  # /lib, not /usr/lib. The kernel's firmware loader (v6.6
  # drivers/base/firmware_loader/main.c) searches /lib/firmware/... and nothing
  # under /usr/lib, and Alpine's modprobe reads /lib/modules only because
  # alpine-baselayout installs /lib as a real directory (Alpine is not
  # usr-merged). lib-modules.sh holds the single definition of both paths.
  # The source trees are the running system's. They are variables only so a
  # test can point at a fixture; on the machine they are the defaults and the
  # installer never sets them.
  tarkin_install_kernel_set "$MNT" "$KVER" "${LIB_MODULES:-/lib/modules}" "${LIB_FIRMWARE:-/lib/firmware}" \
    || die "The kernel set could not be installed under /lib."
  sync
  state_set MODULES_KVER "$KVER"
fi

FW_DIR="$MNT$TARKIN_FIRMWARE_DIR/mediatek/mt7925"
mkdir -p "$FW_DIR"
FW_URL="https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain/mediatek/mt7925"
for blob in WIFI_MT7925_PATCH_MCU_1_1_hdr.bin WIFI_RAM_CODE_MT7925_1_1.bin BT_RAM_CODE_MT7925_1_1_hdr.bin; do
  if [[ ! -s "$FW_DIR/$blob" ]]; then
    echo "   [!] $blob missing from ChromeOS, downloading..."
    curl "${CURL_OPTS[@]}" --max-time 90 "$FW_URL/$blob" -o "$FW_DIR/$blob" \
      || { rm -f "$FW_DIR/$blob"; echo "   [!] $blob unavailable: Wi-Fi may not come up." >&2; }
  fi
done

mkdir -p "$MNT/etc/wpa_supplicant"
WPA_CONF="$MNT/etc/wpa_supplicant/wpa_supplicant-wlan0.conf"
if (( ! SKIP_WIFI )) && [[ -n "$WIFI_SSID" ]]; then
  echo "== Configuring Wi-Fi for '$WIFI_SSID'..."
  ( umask 077
    {
      echo "ctrl_interface=/run/wpa_supplicant"
      echo "update_config=1"
      [[ -z "${WIFI_COUNTRY:-}" ]] || echo "country=$WIFI_COUNTRY"
      echo "network={"
      echo "  ssid=$(printf '%s' "$WIFI_SSID" | od -An -tx1 -v | tr -d ' \n')"
      echo "  psk=\"$WIFI_PASS\""
      echo "  key_mgmt=WPA-PSK"
      echo "}"
    } > "$WPA_CONF" )
  chmod 600 "$WPA_CONF"
fi

tarkin_step "Installation des paquets postmarketOS"
# Packages come from packages/manifest.sh (verified against the aports tree by
# tests/check-packages.sh). Mandatory: without them the stick has no terminal.
# Optional: installed after, a failure is reported as a degraded feature.
PKG_OK=1
if [[ "${ALLOW_NO_PKGS:-0}" == 1 ]]; then
  echo "[i] ALLOW_NO_PKGS=1: skipping the package install entirely (no terminal, no Wi-Fi tools on the stick)."
elif step_done packages && [[ -x "$MNT/usr/bin/cage" && -x "$MNT/usr/bin/foot" && -x "$MNT/sbin/openrc" ]]; then
  echo "== [resume] Packages already installed on the stick."
else
  echo "== Installing the base system in the new rootfs (isolated chroot, needs network)..."
  if [[ -z "${PMOS_REPO:-}" ]]; then
    PMOS_REPO="$(pmos_repo_url)" || PMOS_REPO=""
  fi
  [[ -n "$PMOS_REPO" ]] || echo "   [!] postmarketOS repository unreachable; only the Alpine packages will be installed." >&2
  # Alpine repositories: the mirror the minirootfs came from, else the CDN.
  ALPINE_BRANCH="${ALPINE_BRANCH:-$TARKIN_ALPINE_BRANCH_DEFAULT}"
  ALPINE_REPO="${TARKIN_ALPINE_MIRRORS[0]}/$ALPINE_BRANCH"
  if [[ "$ARCHIVE_URL" =~ ^(https?://[^/]+/.*)/releases/aarch64/[^/]+$ ]]; then
    ALPINE_REPO="${BASH_REMATCH[1]}/$ALPINE_BRANCH"
  fi
  sync
  mkdir -p "$MNT/etc/tarkin"
  printf '%s\n' "$KVER" > "$MNT/etc/tarkin/kernel-release"
  rm -f "$MNT/lib/apk/db/lock" "$MNT/var/lib/apk/db/lock" 2>/dev/null || true
  resolv_saved=0
  if [[ -e "$MNT/etc/resolv.conf" || -L "$MNT/etc/resolv.conf" ]]; then
    mv -f "$MNT/etc/resolv.conf" "$MNT/etc/resolv.conf.orig"; resolv_saved=1
  fi
  cp /etc/resolv.conf "$MNT/etc/resolv.conf" 2>/dev/null || true
  printf 'nameserver 1.1.1.1\nnameserver 9.9.9.9\n' >> "$MNT/etc/resolv.conf"
  mkdir -p "$MNT/etc/apk"
  # main + community are both needed: cage, foot, seatd, sway and xfce live in
  # community, and a missing repository line is the first cause of "package not found".
  {
    printf '%s/main\n%s/community\n' "$ALPINE_REPO" "$ALPINE_REPO"
    [[ -z "$PMOS_REPO" ]] || printf '%s/aarch64\n' "$PMOS_REPO"
  } > "$MNT/etc/apk/repositories"
  echo "   Alpine : $ALPINE_REPO (main + community)"
  echo "   pmOS   : ${PMOS_REPO:-unavailable}"
  # The kernel comes from ChromeOS and is copied below. apk must never pull a
  # kernel package in: its modules would replace the ones matching the signed
  # kernel and the stick would boot without Wi-Fi, sound or GPU.
  # A package installed in /etc/apk/world is marked "pinned" with "@name=<version>"
  # only when it is already there; for the kernel the reliable measure is
  # tarkin-update, which refuses to upgrade while a kernel package is present and
  # re-checks /lib/modules afterwards. Here we only record the intent.
  mkdir -p "$MNT/etc/tarkin"
  {
    echo "# Kernel packages that must never be installed: the kernel comes from ChromeOS."
    for p in $TARKIN_PKGS_PINNED; do printf '%s\n' "$p"; done
  } > "$MNT/etc/tarkin/kernel-packages.conf"
  chmod 644 "$MNT/etc/tarkin/kernel-packages.conf"
  in_chroot apk update \
    || { PKG_OK=0; echo "[!] apk update failed (no network from this shell, or no route to the mirrors?)." >&2; }
  # Network stack: wpa_supplicant + dhcpcd by default; NetworkManager is opt-in.
  # Both never coexist: two DHCP clients on one interface fight over the route.
  if [[ "$NET_MODE" == nm ]]; then
    echo "   Wi-Fi stack: NetworkManager (opt-in)"
    TARKIN_PKGS_MANDATORY="$TARKIN_PKGS_NETWORK_NM $TARKIN_PKGS_MANDATORY"
  else
    TARKIN_PKGS_MANDATORY="$TARKIN_PKGS_MANDATORY"
  fi
  if (( PIPEWIRE )); then
    echo "   Sound: ALSA + PipeWire (per-user daemon)"
    TARKIN_PKGS_MANDATORY="$TARKIN_PKGS_MANDATORY $TARKIN_PKGS_AUDIO_PIPEWIRE"
  fi
  if (( GPU_EXPERIMENTAL )); then
    echo "   Graphics: panfrost Vulkan userspace requested (experimental, see docs/GRAPHICS.md)"
    TARKIN_PKGS_MANDATORY="$TARKIN_PKGS_MANDATORY $TARKIN_PKGS_GPU_EXPERIMENTAL"
  fi
  if (( HWVIDEO )); then
    echo "   Video: hardware-decode userspace + SCP firmware requested (see docs/HARDWARE-VIDEO-DECODING.md)"
    TARKIN_PKGS_MANDATORY="$TARKIN_PKGS_MANDATORY $TARKIN_PKGS_HWVIDEO"
    # The SCP firmware is a dependency of the decoder, not a nicety: without it
    # the SCP never boots and the decoder node never appears. It is installed as
    # a distribution package and never fetched by this script. If the package is
    # not in the configured repositories the install still succeeds -- the
    # kernel side is not ready either -- but the tester is told, rather than
    # discovering "no /dev/video*" and blaming the kernel.
    if ! in_chroot apk info -e linux-firmware-mediatek >/dev/null 2>&1; then
      echo "   [!] linux-firmware-mediatek was not installed: the SCP cannot boot" >&2
      echo "       without mediatek/mt8189/scp.img. Run: tarkin-firmware" >&2
    fi
  fi
  if (( PKG_OK )); then
    # shellcheck disable=SC2086
    if ! in_chroot apk add --no-cache $TARKIN_PKGS_MANDATORY; then
      PKG_OK=0
      echo "[!] The mandatory packages could not all be installed (terminal, seatd, Wi-Fi, base tools)." >&2
    fi
  fi
  if (( PKG_OK )); then
    # Optional set: a failure here degrades a feature but leaves a usable stick.
    # Errors are shown on stderr so the operator sees what failed.
    # shellcheck disable=SC2086
    for pkg in $TARKIN_PKGS_OPTIONAL; do
      if ! in_chroot apk add --no-cache "$pkg"; then
        echo "   [!] optional package not installed: $pkg (feature degraded)" >&2
      fi
    done
    # postmarketOS layer, one by one: a failure must not lose the Alpine base.
    for pkg in $TARKIN_PKGS_PMOS; do
      if in_chroot apk add --no-cache "$pkg"; then
        echo "   postmarketOS package installed: $pkg"
      else
        echo "[!] Could not install $pkg (not in the repository yet?). The stick keeps the Alpine base; it boots, but is not a full postmarketOS userland." >&2
      fi
    done
  fi
  # The chosen desktop. Installed as ONE apk transaction so that the dependency
  # solver sees the whole set: installing sddm, then plasma-desktop, then
  # plasma-workspace one at a time can downgrade or split a dependency in
  # between, and the failure it produces looks like a broken mirror.
  #
  # A desktop that fails to install is NOT silently replaced by another one.
  # The install continues (the base system is already usable and the console
  # works), the failure is recorded, and the final summary says the chosen
  # desktop is not there. Replacing XFCE for Plasma would give the user a
  # machine they did not ask for and no way to tell.
  if (( PKG_OK )) && [[ -n "$DESKTOP_PKGS" ]]; then
    echo "   Desktop: $(desktop_label "$DESKTOP_CHOSEN") ($(wc -w <<<"$DESKTOP_PKGS") packages)"
    # shellcheck disable=SC2086
    if ! in_chroot apk add --no-cache $DESKTOP_PKGS; then
      DESKTOP_OK=0
      echo "[!] The $(desktop_label "$DESKTOP_CHOSEN") packages could not all be installed." >&2
      echo "    The base system is in place and the console works; the desktop is not." >&2
    fi
  fi
  sync
  [[ -x "$MNT/usr/bin/cage" && -x "$MNT/usr/bin/foot" && -x "$MNT/sbin/openrc" ]] || PKG_OK=0
  rm -f "$MNT/etc/resolv.conf"
  if (( resolv_saved )); then mv -f "$MNT/etc/resolv.conf.orig" "$MNT/etc/resolv.conf"; fi
  restore_sysctl
  throttle_writeback
  if (( PKG_OK )); then mark_done packages; fi
  # Recorded so the summary can distinguish "installed" from "asked for".
  state_set DESKTOP_OK "${DESKTOP_OK:-1}"
fi

[[ -x "$MNT/usr/bin/usermod" || -x "$MNT/sbin/adduser" || -x "$MNT/usr/sbin/adduser" ]] \
  || echo "[!] usermod/adduser not found in the rootfs; user creation may have failed."

# Add user to the groups needed for the console and for sudo.
add_user_to_group() {
  local g="$1"
  if in_chroot addgroup "$g" 2>/dev/null; then :; fi          # create it if missing
  grep -q "^$g:" "$MNT/etc/group" || return 0                  # group does not exist here
  if ! in_chroot addgroup "$TARKIN_USER" "$g" 2>/dev/null; then
    # addgroup refuses when the user is already a member; only report real failures
    awk -F: -v g="$g" -v u="$TARKIN_USER" '$1 == g { n = split($4, m, ","); for (i = 1; i <= n; i++) if (m[i] == u) ok = 1 } END { exit !ok }' \
      "$MNT/etc/group" || echo "[!] Could not add user to group $g." >&2
  fi
}
for g in video input render audio seat wheel plugdev; do add_user_to_group "$g"; done

SUDO_OK=0
user_groups=" $(in_chroot id -nG "$TARKIN_USER" 2>/dev/null || true) "
visudo_path=""
for v in /usr/bin/visudo /usr/sbin/visudo /sbin/visudo; do
  [[ -x "$MNT$v" ]] && { visudo_path="$v"; break; }
done
if [[ -x "$MNT/usr/bin/sudo" && -n "$visudo_path" && "$user_groups" == *" wheel "* ]] \
   && in_chroot "$visudo_path" -c >/dev/null 2>&1; then
  SUDO_OK=1
fi

if (( NEED_PASSWORD )); then
  in_chroot_stdin "$(printf '%s:%s\n' "$TARKIN_USER" "$USER_PASS")" chpasswd \
    || die "Could not set the password of $TARKIN_USER on the stick."
  if (( ! SUDO_OK )); then
    in_chroot_stdin "$(printf 'root:%s\n' "$USER_PASS")" chpasswd || die "Could not set the root password on the stick."
    echo "   [!] sudo is not usable on the stick, so root is NOT locked: root now has the same password as $TARKIN_USER."
  fi
  USER_PASS=""
  mark_done password
  echo "   Password set for $TARKIN_USER."
fi
if (( SUDO_OK )); then
  in_chroot passwd -l root >/dev/null 2>&1 || true
  echo "   sudo works for user (wheel group, sudoers checked); root login locked."
fi

if (( ! SKIP_WIFI )) && [[ -f "$WPA_CONF" ]]; then
  mark_done wifi
fi
if [[ -f "$WPA_CONF" && -x "$MNT/usr/bin/wpa_passphrase" ]] && grep -q '^  psk="' "$WPA_CONF"; then
  conf_pass="$(sed -n 's/^  psk="\(.*\)"$/\1/p' "$WPA_CONF" | head -n 1)"
  conf_ssid_hex="$(sed -n 's/^  ssid=\([0-9a-f]*\)$/\1/p' "$WPA_CONF" | head -n 1)"
  hashed=""
  if [[ -n "$conf_pass" && -n "$conf_ssid_hex" ]]; then
    conf_ssid="$(printf '%b' "$(sed 's/\(..\)/\\x\1/g' <<<"$conf_ssid_hex")")"
    hashed="$(in_chroot_stdin "$(printf '%s\n' "$conf_pass")" /usr/bin/wpa_passphrase "$conf_ssid" 2>/dev/null | sed -n 's/^[[:space:]]*psk=\([0-9a-f]\{64\}\)$/\1/p')" || hashed=""
  fi
  if [[ "$hashed" =~ ^[0-9a-f]{64}$ ]]; then
    sed -i "s/^  psk=.*/  psk=$hashed/" "$WPA_CONF"
    echo "   Wi-Fi passphrase stored as a hashed PSK."
  else
    echo "   [!] Could not hash the Wi-Fi passphrase; it stays in the root-only (0600) config file."
  fi
  conf_pass=""
fi
sync

# OpenRC services: enable the Tarkin services and networking
echo "== Enabling OpenRC services..."
stage "postmarketOS packages and services configured"
# rc-update can fail inside a chroot (it needs /run and /proc); the symlink
# fallback does the same thing and is what OpenRC reads anyway.
enable_svc() {
  local svc="$1" level="$2"
  [[ -x "$MNT/etc/init.d/$svc" ]] || { echo "[!] OpenRC service not found: $svc" >&2; return 0; }
  mkdir -p "$MNT/etc/runlevels/$level"
  in_chroot rc-update add "$svc" "$level" 2>/dev/null \
    || ln -sfn "/etc/init.d/$svc" "$MNT/etc/runlevels/$level/$svc"
}
# Base runlevels, in the order postmarketOS/Alpine expect them (this is what
# postmarketos-base-openrc does on an installed system).
# eudev replaces Alpine's mdev: drop the mdev link the minirootfs ships with,
# otherwise two device managers fight over /dev.
if [[ -e "$MNT/lib/udev/udevd" || -e "$MNT/usr/lib/udev/udevd" || -x "$MNT/usr/bin/udevadm" ]]; then
  rm -f "$MNT"/etc/runlevels/*/mdev
fi
for svc in devfs dmesg hwdrivers; do enable_svc "$svc" sysinit; done
for svc in udev udev-trigger udev-settle; do enable_svc "$svc" sysinit; done
for svc in modules sysctl hostname bootmisc swap; do enable_svc "$svc" boot; done
if [[ "$NET_MODE" == nm ]]; then
  # NetworkManager owns the interface: it runs its own DHCP client and starts
  # wpa_supplicant itself. Enabling both stacks is the classic "no route after
  # connect" bug, so only one of them is ever enabled.
  for svc in networking networkmanager; do enable_svc "$svc" default; done
  for svc in wpa_supplicant dhcpcd; do
    rm -f "$MNT"/etc/runlevels/*/"$svc" 2>/dev/null || true
  done
  echo "   Wi-Fi: NetworkManager enabled; wpa_supplicant/dhcpcd left disabled."
else
  for svc in networking wpa_supplicant dhcpcd; do enable_svc "$svc" default; done
  rm -f "$MNT"/etc/runlevels/*/networkmanager 2>/dev/null || true
fi
# Bluetooth: the hardware is present (MT7925 combo); whether the firmware loads
# is only knowable on the board, so the service is enabled and tolerated.
enable_svc bluetooth default
# Power management. upowerd has no OpenRC unit in Alpine's upower package (it
# builds a systemd unit only), so this project ships /etc/init.d/upower and that
# is what is enabled here. dbus must be up first: upowerd exits immediately
# without the system bus, and a service that "is enabled" but cannot start reads
# as a missing battery in every desktop.
for svc in dbus elogind upower; do
  enable_svc "$svc" default
done
for svc in seatd tarkin-touchpad tarkin-audio tarkin-audio-jack tarkin-bootcheck tarkin-firstboot; do
  enable_svc "$svc" default
done
# Exactly one program owns the screen: the chosen desktop's service, or the
# on-screen console when no desktop was chosen or it could not be installed.
# tarkin-console is the fallback because it is the only one verified on this
# board; a machine with no screen owner is a black panel with a working kernel.
if [[ "$DESKTOP_CHOSEN" != minimal && "${DESKTOP_OK:-1}" == 1 && -n "$DESKTOP_SVC" \
      && "$DESKTOP_STARTABLE" == 1 ]]; then
  enable_svc "$DESKTOP_SVC" default
  rm -f "$MNT"/etc/runlevels/*/tarkin-console 2>/dev/null || true
elif [[ "$DESKTOP_CHOSEN" == minimal && "${DESKTOP_OK:-1}" == 1 && "$DESKTOP_STARTABLE" == 1 ]]; then
  enable_svc tarkin-x default
  rm -f "$MNT"/etc/runlevels/*/tarkin-console 2>/dev/null || true
else
  # No desktop can own the screen: the console does. This covers "minimal
  # chosen but packages failed", "KDE or GNOME chosen and no render node", and
  # "nothing chosen". The packages, when they installed, are still there.
  enable_svc tarkin-console default
fi
if (( PIPEWIRE )); then
  enable_svc tarkin-audio-tools default
fi
# What the desktop services read at boot. Written only when a desktop was
# actually installed: an /etc/tarkin/desktop naming a display manager that is
# not there makes tarkin-dm fail at every boot with a message instead of
# falling back, which is honest but noisy for a machine that asked for XFCE and
# got nothing.
# The minimal session has no display manager, so it needs a .xinitrc in the
# desktop account's home: startx reads it, and without it startx opens an
# xterm-or-nothing and tarkin-x's own pre-check refuses to start. Written only
# when that desktop was chosen -- a stray .xinitrc in someone's home on a Plasma
# install is a trap for the next person.
if [[ "$DESKTOP_CHOSEN" == minimal && "${DESKTOP_OK:-1}" == 1 ]]; then
  if [[ -d "$HOME_DIR" ]]; then
    cat > "$HOME_DIR/.xinitrc" <<'XINITRC'
#!/bin/sh
# Written by install/install-usb.sh for the "Minimal" desktop choice.
# startx runs this. It starts a window manager, a panel and a terminal, in that
# order, and on exit leaves the console usable again.
#
# No compositor: on this board there is no DRM render node, so a compositor
# would only add a failure mode. xfwm4 without --compositor=on draws through
# X11, which works here.
xrdb </dev/null 2>/dev/null || true
tint2 >/dev/null 2>&1 &
xfce4-panel >/dev/null 2>&1 &
xfce4-terminal >/dev/null 2>&1 &
exec xfwm4
XINITRC
    chmod 755 "$HOME_DIR/.xinitrc"
    chown "$TARKIN_USER:$TARKIN_USER" "$HOME_DIR/.xinitrc" 2>/dev/null || true
    echo "   Minimal desktop: $HOME_DIR/.xinitrc written (xfwm4 + panel + terminal)"
  else
    echo "[!] $HOME_DIR does not exist; the minimal session has no .xinitrc" >&2
    DESKTOP_OK=0
  fi
fi

if [[ "$DESKTOP_CHOSEN" != minimal && "${DESKTOP_OK:-1}" == 1 && -n "$DESKTOP_DM" ]]; then
  {
    echo "# Written by install/install-usb.sh. Edited by tarkin-desktop."
    echo "DESKTOP=$DESKTOP_CHOSEN"
    echo "DISPLAY_MANAGER=$DESKTOP_DM"
    echo "SERVICE=$DESKTOP_SVC"
    # SESSION_STARTS=0 means: this desktop's packages are installed and the
    # user asked for them, but no service was enabled for it because this
    # kernel cannot run it. tarkin-desktop reads this and says so.
    echo "SESSION_STARTS=$DESKTOP_STARTABLE"
    echo "RENDER_NOTE=$DESKTOP_REASON"
  } > "$MNT/etc/tarkin/desktop"
  chmod 644 "$MNT/etc/tarkin/desktop"
  sed -i "s/^TARKIN_SESSION=.*/TARKIN_SESSION=$DESKTOP_CHOSEN/" "$MNT/etc/tarkin/console.env" 2>/dev/null || true
  echo "   At next boot: $(desktop_label "$DESKTOP_CHOSEN") via $DESKTOP_DM ($DESKTOP_SVC)"
fi

# A desktop that cannot start leaves a note the console and the boot check both
# read, so the reason is on the machine and not only in the installer's output.
if [[ "$DESKTOP_STARTABLE" != 1 && "${DESKTOP_OK:-1}" == 1 ]]; then
  mkdir -p "$MNT/var/lib/tarkin"
  {
    echo "$(desktop_label "$DESKTOP_CHOSEN") is installed but cannot start on this kernel."
    echo
    echo "  $DESKTOP_REASON"
    echo
    echo "What to do, from the terminal on the screen:"
    echo "  sudo tarkin-desktop --xfce     a desktop that can start today"
    echo "  sudo tarkin-desktop --none     the console only"
    echo "  then: sudo reboot"
    echo
    echo "The $(desktop_label "$DESKTOP_CHOSEN") packages are still installed: this"
    echo "changed which session starts, not what is on the disk."
  } > "$MNT/var/lib/tarkin/desktop-cannot-start"
  chmod 644 "$MNT/var/lib/tarkin/desktop-cannot-start"
  echo "   At next boot: console only ($DESKTOP_REASON)"
fi
enable_svc local default
for svc in killprocs mount-ro savecache; do enable_svc "$svc" shutdown; done

# The local service runs /etc/local.d/*.start; keep it enabled only if present.
if [[ ! -x "$MNT/etc/init.d/local" ]]; then
  rm -f "$MNT/etc/runlevels/default/local"
fi

# No getty on tty1: the actual screen owner is cage+foot (tarkin-console).
# Spare virtual terminals stay available on tty2-tty6 for a rescue shell.
if [[ -f "$MNT/etc/inittab" ]]; then
  grep -q '^tty2::' "$MNT/etc/inittab" || cat >> "$MNT/etc/inittab" <<'INITTAB'

# Rescue terminals (Ctrl+Alt+F2 ... F6). tty1 belongs to tarkin-console.
tty2::respawn:/sbin/getty 38400 tty2 linux
tty3::respawn:/sbin/getty 38400 tty3 linux
INITTAB
fi
sync
if [[ -x "$MNT/etc/local.d/tarkin-startup.start" ]]; then
  chmod 755 "$MNT/etc/local.d/tarkin-startup.start"
fi

tarkin_step "Verification finale"
echo "== Writing the signed kernel to $part1..."
# The stage is recorded AFTER the write, not before: a stage entry means "this
# finished", and the failure report prints the entries as such. Recording it
# first would have a failed dd reported as a completed stage.
dd if="$KERNEL_TMP_DIR/kernel.bin" of="$part1" bs=1M conv=fsync status=progress \
  || die "Writing the kernel to $part1 failed. The stick is partially written: the root filesystem is there, the kernel is not. Run the same command again to retry just this step."
sync
stage "kernel written to $part1"

echo "== Verifying what was written to $part1..."
ksize="$(stat -c %s "$KERNEL_TMP_DIR/kernel.bin")"
dd if="$part1" of="$KERNEL_TMP_DIR/readback.bin" bs=1M count=$(( (ksize + 1048575) / 1048576 )) status=none
head -c "$ksize" "$KERNEL_TMP_DIR/readback.bin" > "$KERNEL_TMP_DIR/readback.trim"
[[ "$(sha256sum < "$KERNEL_TMP_DIR/readback.trim" | awk '{print $1}')" == "$(sha256sum < "$KERNEL_TMP_DIR/kernel.bin" | awk '{print $1}')" ]] \
  || die "The kernel read back from $part1 differs from what was written. Try another USB port or stick."
# Verify the bytes that are actually on the stick, with the same verifier that
# passed the file -- not with futility alone, which only says the signature
# parses. No partition-size floor here: this is a blob read back from p1, and
# its size is the vblob's.
VBOOT_MIN_SIZE=1
tarkin_verify_kernel "$KERNEL_TMP_DIR/readback.trim" \
  || die "The kernel read back from $part1 does not verify: $(rc_last)"
cgpt add -i 1 -S 1 -T 1 -P 15 "$DEV"
cgpt show "$DEV"
stage "kernel read back and verified"
echo "   Kernel on $part1: written and verified."

if [[ "$PKG_OK" != 1 && "${ALLOW_NO_PKGS:-0}" != 1 ]]; then
  cat <<'WARN'
!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!
[!] WARNING: the packages (wpa_supplicant, cage, foot, seatd, sudo, ...) could NOT all
    be installed on the stick. The system will probably boot but may have no
    on-screen terminal and no Wi-Fi tools.
    Fix the network (see README, "Troubleshooting") and run the same command again:
        sudo bash install.sh     (it resumes and retries only the package step)
!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!
WARN
  RESUMABLE=0
  exit 1
fi
mark_done complete
RESUMABLE=0
# The desktop verdict, stated separately from "the stick is written": those are
# two different facts and the user needs both.
DESKTOP_VERDICT="$(desktop_label "$DESKTOP_CHOSEN")"
if [[ "${DESKTOP_OK:-1}" != 1 ]]; then
  DESKTOP_VERDICT="$DESKTOP_VERDICT  [NOT INSTALLED: the packages failed; the console works]"
elif [[ "$DESKTOP_STARTABLE" != 1 ]]; then
  DESKTOP_VERDICT="$DESKTOP_VERDICT  [installed, but its session cannot start: $DESKTOP_REASON]"
  DESKTOP_VERDICT="$DESKTOP_VERDICT
    At boot: the console. Recovery shells: Ctrl+Alt+F2..F6."
fi
cat <<EOF
==========================================================
[+] USB written: $DEV   (postmarketOS-sur-Google-Tarkin-CM1406 v$TARKIN_VERSION)
    Desktop: $DESKTOP_VERDICT

What was verified (and what was not):
  [x] the ChromeOS kernel on this machine was read, byte for byte, and saved
      as the recovery copy
  [x] it was re-signed with developer keys found ON THIS MACHINE, and the
      result verifies: $TARKIN_VERIFY_METHOD
  [x] the payload carries the Tarkin device tree and all five overlays
  [x] the kernel on the stick was read back and matches what was written
  [x] the root filesystem on the stick was mounted and checked
  [ ] NOT verified: that this Chromebook's firmware accepts the signature.
      That depends on the GBB root key of this machine and cannot be checked
      from a terminal. See docs/PHASE12-ON-DEVICE.md section 4.
  [ ] NOT verified: that postmarketOS boots. Nothing in this repository has
      ever run on a CM1406. This is the attempt.

Boot it:
 1. Leave the stick plugged in and power the Chromebook off, then on.
 2. At the 'OS verification is OFF' screen press Ctrl+U (or pick "Boot from external disk").
 3. Wait 1-2 minutes: a terminal appears on the screen (the firmware logo may stay up for a while).
    Password (sudo): the one you chose. Root login is locked. Wi-Fi: sudo tarkin-wifi "Network".
    If the screen stays black or frozen on the logo for 3 minutes, power off, then see README, "Troubleshooting".

If nothing works: hold the power button, unplug the stick, then press Ctrl+D to boot ChromeOS.
To see what happened: run  sudo bash scripts/check-usb.sh  in ChromeOS (see README, "Troubleshooting").
After a ChromeOS update, if the stick no longer boots:  sudo bash scripts/repair-boot.sh
The downloaded rootfs stays in $DL_DIR for the next stick (remove it with: sudo rm -rf $DL_DIR).
==========================================================
EOF

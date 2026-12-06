#!/bin/bash
# test-phase10-emmc-runtime.sh - run the eMMC installer against real block
# devices, and prove it refuses the ones it must and completes on the one it
# should.
#
# This suite needs root, losetup, cgpt or sgdisk, mkfs.ext4 and e2fsprogs: it
# creates loop devices, labels them, and runs the real install/install-emmc.sh
# against them. It is therefore run by the GitHub Actions workflow, not by
# `tests/run-all.sh` on a workstation without root.
#
# What it does NOT do, ever: touch a device that is not a loop device this
# script created and will detach.
#
#   bash tests/test-phase10-emmc-runtime.sh          (as root)
#
# Exit 0 = every case behaved as required.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=lib-test.sh
. "$HERE/lib-test.sh"

INSTALLER="$ROOT/install/install-emmc.sh"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/tarkin-emmc-rt.XXXXXX")"
LOOPS=()

detach_disks() {
  local l n
  for l in "${LOOPS[@]:-}"; do
    [[ -n "$l" ]] || continue
    losetup -d "$l" 2>/dev/null || true
  done
  LOOPS=()
  rm -f /dev/mmcblk0 2>/dev/null || true
  return 0
}

cleanup_all() {
  detach_disks
  rm -rf "$WORK"
}

trap 'stage_root_clean; cleanup_all' EXIT

have() { command -v "$1" >/dev/null 2>&1; }

# --- prerequisites --------------------------------------------------------
if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
  echo "this suite must run as root (it creates loop devices)"
  exit 77
fi
for t in losetup mkfs.ext4 e2fsck blkid; do
  have "$t" || { echo "missing tool: $t"; exit 77; }
done
losetup -f >/dev/null 2>&1 || { echo "no free loop device"; exit 77; }

# The table writer: cgpt or sgdisk when the environment has one, and a minimal
# GPT writer written for these tests when it has neither (the development
# sandbox has no package manager that works offline). The substitute is used
# only for the fixtures; the installer itself is the real script.
GPTTOOL=""
if have cgpt; then GPTTOOL=cgpt
elif have sgdisk; then GPTTOOL=sgdisk
elif python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import gpt' \
        "$ROOT/tests/tools" >/dev/null 2>&1; then GPTTOOL=testgpt
else echo "no way to write a GPT (cgpt, sgdisk, or tests/tools/gpt.py)"; exit 77
fi

# make_loop_disk <name> <mib>  -> echoes /dev/loopN, registered for cleanup
make_loop_disk() {
  local name="$1" mib="$2" img="$WORK/$1.img" dev
  truncate -s "${mib}M" "$img" || return 1
  dev="$(losetup --find --show "$img")" || return 1
  LOOPS+=("$dev")
  printf '%s\n' "$dev"
}

# gpt_label_kernel <loop>: give the loop device a ChromeOS-looking GPT with a
# kernel partition that holds something of the right shape, so the installer's
# "source" and "target" checks see realistic devices.
gpt_label() {
  local dev="$1" kind="${2:-data}"
  if [[ "$GPTTOOL" == testgpt ]]; then
    local secs img
    img="$(losetup -n -O BACK-FILE "$dev" 2>/dev/null || true)"
    if [[ -n "$img" && -f "$img" ]]; then
      secs=$(( $(stat -c %s "$img") / 512 ))
    else
      secs=$(( $(blockdev --getsize64 "$dev") / 512 ))
    fi
    (( secs > 0 )) || { echo "cannot size $dev"; return 1; }
    python3 "$ROOT/tests/tools/gpt.py" create "$dev" "$secs" >/dev/null || return 1
    if [[ "$kind" == kernel ]]; then
      python3 "$ROOT/tests/tools/gpt.py" add "$dev" 1 8192 4096 \
        fe3a2a5d-4f32-41a7-b725-accc3285a309 KERN-A 0x011f000000000000 \
        "$secs" >/dev/null
    else
      python3 "$ROOT/tests/tools/gpt.py" add "$dev" 1 8192 4096 \
        ebd0a0a2-b9e5-4433-87c0-68b6b72699c7 PMOS 0 "$secs" >/dev/null
    fi
    partprobe "$dev" 2>/dev/null || partx -u "$dev" 2>/dev/null || true
    sleep 0.3
    return 0
  fi
  if have cgpt; then
    cgpt create -z "$dev" >/dev/null
    cgpt boot -p "$dev" >/dev/null
    if [[ "$kind" == kernel ]]; then
      cgpt add -i 1 -t kernel -b 8192 -s 4096 -l KERN-A -S 1 -T 1 -P 15 "$dev" >/dev/null
    else
      cgpt add -i 1 -t data -b 8192 -s 4096 -l PMOS "$dev" >/dev/null
    fi
  else
    sgdisk -o "$dev" >/dev/null
    if [[ "$kind" == kernel ]]; then
      sgdisk -n 1:8192:12287 -t "1:fe3a2a5d-4f32-41a7-b725-accc3285a309" -c 1:KERN-A "$dev" >/dev/null
      for b in 48 49 50 51 52 56; do sgdisk -A "1:set:$b" "$dev" >/dev/null; done
    else
      sgdisk -n 1:8192:12287 -t "1:ebd0a0a2-b9e5-4433-87c0-68b6b72699c7" -c 1:PMOS "$dev" >/dev/null
    fi
  fi
  partprobe "$dev" 2>/dev/null || partx -u "$dev" 2>/dev/null || true
  sleep 0.3
}

# --- a fake "machine" for the installer -----------------------------------
# The installer reads /proc/device-tree/compatible through
# tarkin_is_tarkin_board, and finds disks through $TARKIN_SYS. Both are given to
# it through the environment, which is how the same script is tested on a
# machine that is not a Chromebook.
FAKE_SYS="$WORK/sys"
FAKE_PROC="$WORK/proc"

# fresh_machine: a machine with nothing on it. Called before each case, so one
# case's disks cannot leak into the next one's "how many internal disks are
# there" answer -- which is exactly how an earlier version of this suite
# produced "several internal disks" and blamed the installer.
fresh_machine() {
  # release the previous case's disks: loop devices are a finite resource and
  # the suite makes several per case.
  detach_disks
  rm -rf "$FAKE_SYS" "$FAKE_PROC"
  mkdir -p "$FAKE_SYS/class/block" "$FAKE_SYS/block" "$FAKE_SYS/devices" "$FAKE_PROC/1"
  : > "$FAKE_PROC/1/mountinfo"
  printf 'Filename\tType\tSize\tUsed\tPriority\n' > "$FAKE_PROC/swaps"
  FAKE_MI=200
  SOURCE_LOOP=""
  EMMC_NAME=""
}

# describe_loop_as <loopdev> <iface>: create the sysfs the installer reads, with
# the transport the test wants it to believe.
describe_loop_as() {
  local dev="$1" iface="$2" name="${3:-}" major="${4:-7}" minor="${5:-${FAKE_MI:-200}}" mib dir
  [[ -n "$name" ]] || name="$(basename "$dev")"
  case "$iface" in
    mmc)  dir="$FAKE_SYS/devices/platform/soc/11230000.mmc/mmc_host/mmc0/mmc0:0001/block/$name" ;;
    usb)  dir="$FAKE_SYS/devices/pci0000:00/0000:00:14.0/usb1/1-1/1-1:1.0/host0/target0:0:0/0:0:0:0/block/$name" ;;
    *)    dir="$FAKE_SYS/devices/virtual/block/$name" ;;
  esac
  mkdir -p "$dir/device" "$dir/holders"
  mib="$(blockdev --getsize64 "$dev" 2>/dev/null || echo 0)"
  printf '%s\n' $(( mib / 512 )) > "$dir/size"
  printf 'Fake device\n' > "$dir/device/model"
  printf '%s %s\n' "$major" "$minor" > "$dir/dev"
  ln -sfn "../../${dir#"$FAKE_SYS/"}" "$FAKE_SYS/class/block/$name"
  ln -sfn "../devices/${dir#"$FAKE_SYS/devices/"}" "$FAKE_SYS/block/$name"
  # The kernel's partitions, copied from the real loop device. They belong
  # inside the disk's own directory -- which is where sysfs puts them and where
  # the library looks. Put next to the loop device instead, and the loop device
  # itself is read as a partition.
  partx -u "$dev" 2>/dev/null || true
  local p n=0
  for p in "$dev"p*; do
    [[ -b "$p" ]] || continue
    n=$((n + 1))
    mkdir -p "$dir/$(basename "$p")/holders"
    printf '%s %s\n' 259 "$(( minor + n ))" > "$dir/$(basename "$p")/dev"
    printf '%s\n' "$n" > "$dir/$(basename "$p")/partition"
  done
  FAKE_MI=$(( minor + 20 ))
  return 0
}

# A disk with the name the installer requires. The installer insists that the
# internal eMMC is called mmcblk*; no loop device ever is. So the name is given
# in the fake sysfs (plus a /dev/mmcblk0 symlink), while the bytes are written
# through the loop device the test actually owns. Nothing in the kernel is
# renamed and no real disk is involved.
present_as() {
  local loop="$1" name="$2" iface="$3"
  ln -sfn "$(basename "$loop")" "/dev/$name" || return 1
  describe_loop_as "$loop" "$iface" "$name" 259 3 || return 1
  printf '%s\n' "/dev/$name"
}


# The installer's artefact checks look at the running root: /lib/modules,
# /lib/firmware/updates, /etc/tarkin/kernel-release, and at the vermagic of every
# module it finds. For an install to complete here, that root has to look like
# what the USB image ships. It is built in STAGE_ROOT and copied into the paths
# the checks read, for the duration of the suite only; stage_root_clean removes
# it again. Nothing outside those three paths is written, and the suite refuses
# to start if any of them already exists with content of its own.
STAGE_ROOT=""
STAGED_PATHS=(/lib/modules /lib/firmware/updates /etc/tarkin)

STAGE_MARKER="/lib/firmware/updates/.tarkin-runtime-test"

stage_root() {
  # Idempotent across the per-case subshells: the marker says the content is
  # this suite's own, so re-staging is allowed. In a directory with content and
  # no marker, the suite refuses rather than overwrite somebody's files.
  if [[ -f "$STAGE_MARKER" ]]; then
    STAGE_ROOT="${WORK}/stage"
    return 0
  fi
  [[ -n "$STAGE_ROOT" ]] && return 0
  local p
  for p in "${STAGED_PATHS[@]}"; do
    if [[ -d "$p" ]] && [[ -n "$(ls -A "$p" 2>/dev/null)" ]]; then
      echo "refusing to stage: $p already exists and is not empty"
      return 1
    fi
  done
  STAGE_ROOT="$WORK/stage"
  local rel; rel="$(uname -r)"
  mkdir -p "$STAGE_ROOT/lib/modules/$rel" "$STAGE_ROOT/lib/firmware/updates" \
           "$STAGE_ROOT/etc/tarkin"
  printf '%s\n' "$rel" > "$STAGE_ROOT/etc/tarkin/kernel-release"
  # a module with an aarch64 machine field (ELF e_machine 183) and a vermagic
  # string, which is what the identity check reads.
  python3 - "$STAGE_ROOT/lib/modules/$rel/fake.ko" "$rel" <<'MOD'
import struct, sys
path, rel = sys.argv[1], sys.argv[2]
hdr = bytearray(64)
hdr[0:4] = b"\x7fELF"
hdr[4] = 2          # 64-bit
hdr[5] = 1          # little endian
struct.pack_into("<H", hdr, 18, 183)   # EM_AARCH64
open(path, "wb").write(bytes(hdr) + b"vermagic=%s SMP\0" % rel.encode())
MOD
  # modules.dep must be non-empty: the identity check treats an empty one as
  # "depmod was never run", which is exactly right.
  printf 'kernel/fake.ko:\n' > "$STAGE_ROOT/lib/modules/$rel/modules.dep"
  : > "$STAGE_ROOT/lib/modules/$rel/modules.alias"
  : > "$STAGE_ROOT/lib/modules/$rel/modules.order"
  for p in "${STAGED_PATHS[@]}"; do
    mkdir -p "$p"
    cp -a "$STAGE_ROOT$p/." "$p"/ || return 1
  done
  : > "$STAGE_MARKER"
  return 0
}

stage_root_clean() {
  # Only if the marker is there: without it, these files are not ours and the
  # suite has no business deleting them.
  [[ -f "$STAGE_MARKER" ]] || return 0
  rm -f "$STAGE_MARKER"
  local p
  for p in "${STAGED_PATHS[@]}"; do
    rm -rf "${p:?}/"* 2>/dev/null || true
  done
  return 0
}

# SOURCE_LOOP: the disk the "running system" is on. On a real machine the
# installer resolves this from findmnt; here it is a disk handed over with
# --source, which the installer treats the same way (and refuses to write to,
# because it is also the source).
SOURCE_LOOP=""
EMMC=""
EMMC_LOOP=""

# run_installer <args...>: the real script, against the fake machine.
# run_installer_with_path <dir> [args...]: the same, with <dir> first on PATH, so
# a test can supply a stand-in for one tool.
run_installer_with_path() {
  local extra="$1"; shift
  local payload="${TARKIN_EMMC_PAYLOAD:-$(make_payload)}"
  TARKIN_EMMC_PAYLOAD="$payload" TARKIN_SYS="$FAKE_SYS" TARKIN_PROC="$FAKE_PROC" \
    PATH="$extra:$PATH" bash "$INSTALLER" --compatible "google,tarkin" \
      ${SOURCE_LOOP:+--source "$SOURCE_LOOP"} "$@" 2>&1
}

# start_installer <logfile> [extra-path] -- args...: run the installer in the
# background and leave its PID in $!. The installer is started directly, not
# through a shell function: the PID must be the installer's own, or a signal
# sent to it reaches a wrapper and the trap under test never runs.
start_installer() {
  local log="$1" extra="${2:-}"; shift 2
  [[ "${1:-}" == "--" ]] && shift
  local payload; payload="${TARKIN_EMMC_PAYLOAD:-$(make_payload)}"
  env TARKIN_EMMC_PAYLOAD="$payload" TARKIN_SYS="$FAKE_SYS" TARKIN_PROC="$FAKE_PROC" \
      TARKIN_EMMC_TEST_PAUSE_S="${TARKIN_EMMC_TEST_PAUSE_S:-}" \
      ${extra:+PATH="$extra:$PATH"} \
      bash "$INSTALLER" --compatible "google,tarkin" \
      ${SOURCE_LOOP:+--source "$SOURCE_LOOP"} "$@" >"$log" 2>&1 &
  INSTALLER_PID=$!
}

INSTALLER_PID=""

run_installer() {
  # Always point at an explicit payload. Left to itself the installer makes one
  # from "/" -- which on the machine running these tests is the wrong root, and
  # on a test machine would be a pointless multi-gigabyte tar.
  local payload="${TARKIN_EMMC_PAYLOAD:-$(make_payload)}"
  TARKIN_EMMC_PAYLOAD="$payload" TARKIN_SYS="$FAKE_SYS" TARKIN_PROC="$FAKE_PROC" \
    bash "$INSTALLER" --compatible "google,tarkin" \
      ${SOURCE_LOOP:+--source "$SOURCE_LOOP"} "$@" 2>&1
}

# need_source: a USB-ish disk holding a signed-kernel-shaped blob on p1, so the
# artefact checks that read the source have something to read.
need_source() {
  stage_root || return 1
  [[ -n "$SOURCE_LOOP" ]] && return 0
  SOURCE_LOOP="$(make_loop_disk source 120)" || return 1
  gpt_label "$SOURCE_LOOP" kernel || return 1
  describe_loop_as "$SOURCE_LOOP" usb || return 1
  local kp="${SOURCE_LOOP}p1"
  [[ -b "$kp" ]] || { echo "the source disk has no p1"; return 1; }
  # A *genuinely signed* vboot kernel partition, not a blob with the right
  # magic. The installer now verifies p1 with the real vboot checks before it
  # copies anything, so a fabricated blob would (correctly) stop an install
  # that has already passed the point of no return. The key is a throwaway
  # generated here: the board's own devkeys never exist outside the Chromebook,
  # and this suite is about the install path, not about key custody.
  local key="$WORK/source-signing.pem" kernel="$WORK/source-kernel.bin"
  local cmdline="$WORK/source-cmdline"
  [[ -s "$key" ]] || openssl genrsa -out "$key" 2048 2>/dev/null || {
    echo "cannot generate a test signing key"; return 1; }
  if [[ ! -s "$kernel" ]]; then
    python3 - "$kernel" <<'PY2'
import sys
d = bytearray(1024 * 1024)
d[56:60] = b"ARM\x64"
d[16:24] = (0x80080000).to_bytes(8, "little")
open(sys.argv[1], "wb").write(d)
PY2
  fi
  printf 'console= root=PARTUUID=%%U/PARTNROFF=1 rootwait rw\n' > "$cmdline"
  TARKIN_VBOOT_REPO="$ROOT" python3 - "$key" "$key" "$kernel" "$cmdline" "$WORK/source.part" <<'PY2' || return 1
import sys, os
sys.path.insert(0, "%s/scripts/vboot" % os.environ["TARKIN_VBOOT_REPO"])
import vboot_blob as V
dk, sk, kernel, cmd, out = sys.argv[1:6]
part = V.sign_kernel_partition(open(kernel, "rb").read(),
                               open(cmd, "rb").read().strip(), dk, sk, flags=0)
open(out, "wb").write(part)
PY2
  dd if="$WORK/source.part" of="$kp" bs=1M conv=fsync status=none || {
    echo "writing the signed partition to $kp failed"; return 1; }
  return 0
}

# NOT_APPLICABLE: a case's reason for returning 77, i.e. "the machine cannot
# host this test", as opposed to a failure.
NOT_APPLICABLE=""

# A case that needs the installer to have a partition table tool cannot run
# where there is none: the installer refuses (correctly) at its tool check. The
# CI workflow installs gdisk, so this only skips on a bare machine.
need_installer_gpt_tool() {
  if ! command -v cgpt >/dev/null 2>&1 && ! command -v sgdisk >/dev/null 2>&1; then
    printf 'no cgpt or sgdisk here, so the installer would refuse at its tool check; run this suite with gdisk installed (CI does)
'
    return 1
  fi
  return 0
}

# --- the cases ------------------------------------------------------------


# make_emmc <mib>: a disk the installer will accept as the internal eMMC. It has
# to be called mmcblk*, which no loop device ever is, so the loop is presented
# through device-mapper under that name. Its partitions follow the kernel
# convention for that name (mmcblk0p1), which the installer depends on.
make_emmc() {
  # The disk the tests will write to is a loop device they own. It is described
  # to the installer under the name mmcblk0, which is the only name the
  # installer will write to; the /dev/mmcblk0 node is a symlink to the loop
  # device, so the disk and the fixture sysfs describe the same bytes.
  local mib="$1" loop
  loop="$(make_loop_disk "emmc$$" "$mib")" || return 1
  gpt_label "$loop" data || return 1
  present_as "$loop" "mmcblk0" mmc >/dev/null || return 1
  # EMMC_LOOP is the disk the test owns (for reading and for test doubles);
  # the caller gets the name the installer must be given.
  EMMC_LOOP="$loop"
  printf '%s\n' "/dev/mmcblk0"
}

# A payload that is a real rootfs-shaped tarball: three files, one of them
# sbin/init, which is what the installer verifies.
make_payload() {
  local f="$WORK/payload.tar.gz"
  [[ -s "$f" ]] && { printf '%s\n' "$f"; return 0; }
  mkdir -p "$WORK/fakeroot/sbin" "$WORK/fakeroot/etc" \
           "$WORK/fakeroot/lib/modules/$(uname -r)" \
           "$WORK/fakeroot/lib/firmware/updates"
  printf '#!/bin/sh\n' > "$WORK/fakeroot/sbin/init"; chmod +x "$WORK/fakeroot/sbin/init"
  printf 'tarkin\n' > "$WORK/fakeroot/etc/hostname"
  # The installer verifies the root it just wrote holds modules for the running
  # kernel. A payload with no /lib/modules/$(uname -r) makes that check fail --
  # correctly -- so the fixture carries one, which is what the real rootfs has.
  printf 'kernel modules for the test\n' \
    > "$WORK/fakeroot/lib/modules/$(uname -r)/modules.dep"
  : > "$WORK/fakeroot/lib/modules/$(uname -r)/modules.alias"
  : > "$WORK/fakeroot/lib/modules/$(uname -r)/modules.order"
  printf '#!/bin/sh\n' > "$WORK/fakeroot/lib/firmware/updates/.tarkin-runtime-test"
  # One aarch64 module with the right vermagic: the identity check reads the
  # ELF machine and the vermagic string, and refuses a tree with no *.ko at all.
  python3 - "$WORK/fakeroot/lib/modules/$(uname -r)/tarkin-test.ko" "$(uname -r)" <<'PY3'
import struct, sys
path, rel = sys.argv[1], sys.argv[2]
vermagic = ("vermagic=%s SMP preempt mod_unload aarch64" % rel).encode() + b"\0"
shstr = b"\0.modinfo\0.shstrtab\0"
name_off = shstr.index(b".modinfo")
str_off = shstr.index(b".shstrtab")
# ELF64 header, 2 section headers, no program headers
ehsize, shentsize = 64, 64
modinfo_off = ehsize
shstr_off = modinfo_off + len(vermagic)
shoff = shstr_off + len(shstr)
eh = b"\x7fELF" + bytes([2, 1, 1, 0]) + b"\0" * 8
eh += struct.pack("<HHIQQQIHHHHHH", 2, 183, 1, 0, 0, shoff, 0,
                  ehsize, 0, 0, shentsize, 2, 1)
def sh(name, typ, flags, addr, off, size, link, info, align, entsize):
    return struct.pack("<IIQQQQIIQQ", name, typ, flags, addr, off, size,
                       link, info, align, entsize)
secs = b"\0" * 64
secs += struct.pack("<IIQQQQIIQQ", name_off, 1, 0, 0, modinfo_off,
                    len(vermagic), 0, 0, 1, 0)
secs += struct.pack("<IIQQQQIIQQ", str_off, 3, 0, 0, shstr_off,
                    len(shstr), 0, 0, 1, 0)
open(path, "wb").write(eh + vermagic + shstr + secs)
PY3
  tar -C "$WORK/fakeroot" -czf "$f" . || return 1
  printf '%s\n' "$f"
}

test_refuses_a_usb_target() {
  fresh_machine
  need_source || { echo "could not make the source disk"; return 1; }
  local usb out
  usb="$(make_loop_disk usbtarget 64)" || { echo "could not make a loop disk"; return 1; }
  gpt_label "$usb" data
  describe_loop_as "$usb" usb
  out="$(run_installer --dry-run --target "$usb")"
  # A target that is not internal is refused either as "not one of the internal
  # disks" (when an internal disk exists) or as "no internal eMMC" (when none
  # does). Both are refusals; neither is a write.
  grep -qi 'not one of the internal\|does not have the mmcblk naming\|No internal eMMC' <<<"$out" \
    || { echo "the refusal does not explain itself: $out"; return 1; }
  return 0
}

test_refuses_an_absent_target() {
  fresh_machine
  need_source || { echo "could not make the source disk"; return 1; }
  local out
  out="$(run_installer --dry-run --target /dev/does-not-exist)"
  grep -qiE 'not a block|not one of the internal|no internal' <<<"$out" \
    || { echo "the refusal is not explained: $out"; return 1; }
  return 0
}

test_refuses_without_confirmation() {
  local why
  why="$(need_installer_gpt_tool)" || { printf '%s\n' "$why"; return 77; }
  fresh_machine
  need_source || { echo "could not make the source disk"; return 1; }
  local emmc out before after
  emmc="$(make_emmc 300)" || return 1
  before="$(dd if="$emmc" bs=512 count=40 status=none | sha256sum)"
  out="$(run_installer --target "$emmc" --yes 'yes')"
  after="$(dd if="$emmc" bs=512 count=40 status=none | sha256sum)"
  grep -qi 'confirmation phrase did not match' <<<"$out" \
    || { echo "the refusal is not about confirmation: $out"; return 1; }
  [[ "$before" == "$after" ]] || { echo "the disk changed despite the refusal"; return 1; }
  return 0
}

test_dry_run_changes_nothing() {
  local why
  why="$(need_installer_gpt_tool)" || { printf '%s\n' "$why"; return 77; }
  fresh_machine
  need_source || { echo "could not make the source disk"; return 1; }
  local emmc before after out
  emmc="$(make_emmc 300)" || return 1
  before="$(dd if="$emmc" bs=512 count=40 status=none | sha256sum)"
  out="$(run_installer --dry-run --target "$emmc")"
  after="$(dd if="$emmc" bs=512 count=40 status=none | sha256sum)"
  grep -q 'DRY RUN: stopping here' <<<"$out" || { echo "the dry run did not say it stopped: $out"; return 1; }
  [[ "$before" == "$after" ]] || { echo "the dry run modified the partition table"; return 1; }
  return 0
}

test_missing_tools_stop_it_before_any_write() {
  # cgpt is not on a postmarketOS image and sgdisk may not be either. The tool
  # check has to happen before the disk is touched, because the table is built
  # after the start of the disk has been zeroed: failing there leaves a machine
  # with no partition table at all.
  fresh_machine
  need_source || { echo "could not make the source disk"; return 1; }
  local emmc out before after rc
  emmc="$(make_emmc 300)" || return 1
  before="$(dd if="$emmc" bs=512 count=40 status=none | sha256sum)"
  # a PATH with everything except the GPT tools
  local bare="$WORK/barebin"
  rm -rf "$bare"; mkdir -p "$bare"
  local t
  for t in bash dd blockdev sync partx sleep findmnt uname cat mkfs.ext4 tar mount \
           umount stat dirname basename ls grep sed awk tr cut head tail lsblk sha256sum \
           readlink find printf od xz gzip zstd sort wc cp mkdir rm chmod touch \
           hostname unshare mktemp; do
    command -v "$t" >/dev/null 2>&1 && ln -sf "$(command -v "$t")" "$bare/$t"
  done
  local payload; payload="$(make_payload)" || return 1
  out="$(PATH="$bare" TARKIN_EMMC_PAYLOAD="$payload" TARKIN_SYS="$FAKE_SYS" \
        TARKIN_PROC="$FAKE_PROC" bash "$INSTALLER" --compatible "google,tarkin" \
        --source "$SOURCE_LOOP" --target "$emmc" \
        --yes "ERASE $(basename "$emmc")" 2>&1)"; rc=$?
  after="$(dd if="$emmc" bs=512 count=40 status=none | sha256sum)"
  (( rc != 0 )) || { echo "it carried on without a partition table tool"; return 1; }
  grep -q 'required tool(s) are missing' <<<"$out" \
    || { echo "the failure is not explained as a missing tool: $out"; return 1; }
  [[ "$before" == "$after" ]] || { echo "the disk was modified before the tool check"; return 1; }
  return 0
}

test_completes_with_sgdisk_and_verifies() {
  local why
  why="$(need_installer_gpt_tool)" || { printf '%s\n' "$why"; return 77; }
  # The whole install, on a disposable disk, through the sgdisk backend (the
  # one that exists on Ubuntu and on a postmarketOS image when gdisk is
  # installed). This is the case that proves the installer works, not merely
  # that it refuses.
  fresh_machine
  need_source || { echo "could not make the source disk"; return 1; }
  local emmc payload out rc
  emmc="$(make_emmc 400)" || return 1
  payload="$(make_payload)" || { echo "could not make a payload"; return 1; }
  TARKIN_EMMC_PAYLOAD="$payload" out="$(run_installer --target "$emmc" \
      --yes "ERASE $(basename "$emmc")" --keep-stock-kernel)"; rc=$?
  if (( rc != 0 )); then
    echo "the install failed ($rc):"
    printf '%s\n' "$out" | tail -25
    return 1
  fi
  grep -q 'Done: postmarketOS is installed' <<<"$out" || { echo "no completion line"; printf '%s\n' "$out" | tail -20; return 1; }
  # and the table it built must be the layout our builder produces: read it
  # back independently, with the tests' own reader.
  local shown
  shown="$(python3 "$ROOT/tests/tools/gpt.py" show "$emmc" 2>/dev/null)"
  grep -q 'fe3a2a5d-4f32-41a7-b725-accc3285a309' <<<"$shown" \
    || { echo "p1 is not a ChromeOS kernel partition: $shown"; return 1; }
  grep -q 'ebd0a0a2-b9e5-4433-87c0-68b6b72699c7' <<<"$shown" \
    || { echo "p2 is not the data partition: $shown"; return 1; }
  grep -q '0x011f000000000000' <<<"$shown" \
    || { echo "the kernel attributes are not priority 15 / tries 1 / successful: $shown"; return 1; }
  # The root filesystem really is there, and it really contains an init. The
  # partition nodes are named after the device the kernel created them for, not
  # after the /dev/mmcblk0 symlink: the installer resolves that (and says so),
  # so the test resolves it the same way rather than assuming the link's name.
  local p2=""
  p2="$(ls "${emmc}"p2 2>/dev/null | head -1)"
  if [[ ! -b "$p2" ]]; then
    local real; real="$(readlink -f "$emmc")"
    p2="$(ls "${real}"p* 2>/dev/null | sed -n '2p')"
  fi
  [[ -b "$p2" ]] || { echo "p2 did not appear"; return 1; }
  mkdir -p "$WORK/mnt"
  mount -o ro "$p2" "$WORK/mnt" || { echo "p2 does not mount"; return 1; }
  local ok=1
  [[ -e "$WORK/mnt/sbin/init" ]] || { echo "no /sbin/init on the new root"; ok=0; }
  [[ -e "$WORK/mnt/etc/fstab" ]] || { echo "no /etc/fstab on the new root"; ok=0; }
  # fstab gets the explicit PARTUUID of the partition that was just made (the
  # kernel command line is the one that uses PARTNROFF=1). An fstab that said
  # PARTNROFF=1 would be wrong: fstab has no such syntax.
  grep -qE '^PARTUUID=[0-9a-f-]{36}[[:space:]]+/[[:space:]]+ext4' "$WORK/mnt/etc/fstab" 2>/dev/null \
    || { echo "fstab does not address the root by an explicit PARTUUID: $([[ -r $WORK/mnt/etc/fstab ]] && cat "$WORK/mnt/etc/fstab")"; ok=0; }
  umount "$WORK/mnt"
  return $(( ok == 1 ? 0 : 1 ))
}

test_the_new_table_survives_an_interrupted_install() {
  # Interrupt the installer after it has started writing, and check the three
  # things that make the state describable afterwards: a non-zero exit, a
  # message saying where things stand, and a copy of the table it replaced --
  # made before it was destroyed.
  fresh_machine
  need_source || { echo "could not make the source disk"; return 1; }
  local emmc payload out rc p2 outfile="$WORK/interrupted.log" shim="$WORK/shim" real_gpt=0
  # Signal handling has nothing to do with the partition tool. When the real one
  # is installed, use it; otherwise a labelled stand-in gets the test far enough
  # to interrupt it. The full-install case never does this.
  if command -v sgdisk >/dev/null 2>&1 || command -v cgpt >/dev/null 2>&1; then
    real_gpt=1
  else
    mkdir -p "$shim" && ln -sf "$ROOT/tests/tools/sgdisk-shim" "$shim/sgdisk"
  fi
  emmc="$(make_emmc 400)" || return 1
  p2="${emmc}p2"
  payload="$(make_payload)" || { echo "could not make a payload"; return 1; }
  local extra=""
  (( real_gpt )) || extra="$shim"
  TARKIN_EMMC_PAYLOAD="$payload" TARKIN_EMMC_TEST_PAUSE_S=1 \
    start_installer "$outfile" "$extra" \
      -- --target "$emmc" --yes "ERASE $(basename "$emmc")" --keep-stock-kernel
  local pid="$INSTALLER_PID"
  # Interrupt at the moment that matters: the table is being replaced, which is
  # the window in which the machine is in a state no cleanup can restore. The
  # installer's test hook holds it there for a second, so the signal is
  # delivered deterministically instead of racing a `dd` that takes
  # microseconds. Without the hook this test would be flaky, and a flaky test of
  # an interruption is worse than none: it passes for the wrong reason.
  local i
  for i in $(seq 1 500); do
    if grep -q 'TEST HOOK: pausing' "$outfile" 2>/dev/null; then break; fi
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.01
  done
  # the hook is entered; give it a moment to be inside its sleep
  sleep 0.15
  kill -TERM "$pid" 2>/dev/null
  wait "$pid"; rc=$?
  out="$(cat "$outfile")"

  (( rc != 0 )) || { echo "an interrupted install reported success"; printf '%s\n' "$out" | tail -5; return 1; }
  local flat; flat="$(tr '\n' ' ' <<<"$out" | tr -s ' ')"
  grep -q 'STOPPED AFTER THE POINT OF NO RETURN' <<<"$flat" \
    || { echo "no message says where things stand; installer said: $(tail -6 "$outfile" | tr '\n' '|')"; return 1; }
  grep -qi 'install is incomplete and will NOT boot' <<<"$flat" \
    || { echo "the message does not say the system will not boot as it stands"; return 1; }
  grep -qi 'EMMC_RECOVERY.md' <<<"$flat" \
    || { echo "the message does not point at the recovery document"; return 1; }
  grep -qi 'Ctrl+U still works' <<<"$flat" \
    || { echo "the message does not say the USB system is intact"; return 1; }
  # and it must not have claimed success anywhere
  if grep -q 'Done: postmarketOS is installed' <<<"$flat"; then
    echo "an interrupted install claimed to have finished"; return 1
  fi
  # the old table was recorded before it was destroyed
  local statedir; statedir="$(dirname "$payload")"
  [[ -s "$statedir/chromeos-gpt-before.bin" ]] \
    || { echo "no copy of the old table was saved before the write"; return 1; }
  return 0
}

echo "== eMMC installer on real, disposable block devices"
t_run "a USB-transport target is refused"                  test_refuses_a_usb_target
t_run "an absent target is refused"                        test_refuses_an_absent_target
t_run "a wrong confirmation phrase stops it"               test_refuses_without_confirmation
t_run "a dry run leaves the partition table alone"         test_dry_run_changes_nothing
t_run "missing tools stop it before any write"             test_missing_tools_stop_it_before_any_write
t_run "a full install completes and verifies"              test_completes_with_sgdisk_and_verifies
t_run "an interrupted install reports failure"             test_the_new_table_survives_an_interrupted_install

t_summary

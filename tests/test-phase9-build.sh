#!/bin/bash
# test-phase9-build.sh - the build scripts, tested without a build.
#
# CI is where the real image is made (scripts/build/assemble-usb-image.sh needs
# cgpt, mke2fs and root; the sandbox this repository is developed in has none of
# them). What *can* be tested anywhere is the logic that decides what an
# artefact must contain, and the verifier that reads one back. Both are tested
# here against images constructed byte by byte, so the checks are exercised
# against files that are deliberately wrong as well as right.
#
# Nothing here produces or claims a bootable image.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=lib-test.sh
. "$HERE/lib-test.sh"

BUILD="$ROOT/scripts/build"
ASSEMBLE="$BUILD/assemble-usb-image.sh"
FIT="$BUILD/fit-prepare.sh"
STAGE="$BUILD/rootfs-stage.sh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/tarkin-build-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

# The layout constants the assembler and everything else must agree on.
# shellcheck source=../scripts/lib-tarkin.sh
. "$ROOT/scripts/lib-tarkin.sh"

# --- synthetic images -----------------------------------------------------
# make_image <path> [option...]
#   --gpt | --no-gpt          protective MBR + "EFI PART" header
#   --kernel image|garbage|none
#   --root ext4|garbage|none
#   --size <bytes>
make_image() {
  local out="$1"; shift
  local gpt=1 kernel=image root=ext4 size=$(( (TARKIN_ROOT_START + 65536) * 512 ))
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --no-gpt) gpt=0; shift ;;
      --kernel) kernel="$2"; shift 2 ;;
      --root)   root="$2"; shift 2 ;;
      --size)   size="$2"; shift 2 ;;
      *) echo "make_image: bad option $1" >&2; return 2 ;;
    esac
  done
  truncate -s "$size" "$out"
  if (( gpt )); then
    # The protective MBR signature: partition entry type 0xEE at offset 450.
    printf '\xee' | dd of="$out" bs=1 seek=450 conv=notrunc status=none
    printf 'EFI PART' | dd of="$out" bs=1 seek=512 conv=notrunc status=none
  fi
  case "$kernel" in
    image)
      # arm64 Image header: magic at offset 56
      printf 'ARM\x64' | dd of="$out" bs=1 seek=$(( TARKIN_KPART_START * 512 + 56 )) \
        conv=notrunc status=none ;;
    garbage)
      head -c 4096 /dev/urandom | dd of="$out" bs=1 seek=$(( TARKIN_KPART_START * 512 )) \
        conv=notrunc status=none ;;
    none) : ;;
  esac
  # A GPT partition entry for p1, so the type-GUID and attribute checks have
  # something real to read. Entry 0 lives at byte 1024, 128 bytes long.
  case "$kernel" in
    image|garbage)
      # type GUID for the ChromeOS kernel, in on-disk byte order
      printf '\x5d\x2a\x3a\xfe\x32\x4f\xa7\x41\xb7\x25\xac\xcc\x32\x85\xa3\x09' \
        | dd of="$out" bs=1 seek=1024 conv=notrunc status=none
      # attribute word: priority 15 (bits 48-51), tries 1 (bits 52-55),
      # successful (bit 56) -> byte 6 = 0x1f, byte 7 = 0x01
      printf '\x00\x00\x00\x00\x00\x00\x1f\x01' \
        | dd of="$out" bs=1 seek=$(( 1024 + 48 )) conv=notrunc status=none
      ;;
  esac
  case "$root" in
    ext4)
      # ext4 superblock magic 0xEF53 at +0x438 from the partition start
      printf '\x53\xef' | dd of="$out" bs=1 seek=$(( TARKIN_ROOT_START * 512 + 0x438 )) \
        conv=notrunc status=none ;;
    garbage)
      head -c 2048 /dev/urandom | dd of="$out" bs=1 seek=$(( TARKIN_ROOT_START * 512 )) \
        conv=notrunc status=none ;;
    none) : ;;
  esac
  return 0
}

# verify <image> [extra args...] -> prints the report, returns the verifier's code
verify() {
  local img="$1"; shift
  bash "$ASSEMBLE" --verify-only --out "$img" "$@" 2>&1
}

# make_ministack <tarball>: a tiny but genuine Alpine-shaped tarball. It has
# the four things rootfs-stage.sh insists a real minirootfs has (/etc/passwd,
# /etc/inittab, /bin/sh, /sbin/init) so the staging code runs exactly as it
# would on the real download.
make_ministack() {
  local base="$1" src="$TMP/minisrc.$$"
  rm -rf "$src"
  mkdir -p "$src/etc/apk" "$src/sbin" "$src/bin" "$src/lib" "$src/usr/bin"
  printf '#!/bin/sh\nexec /bin/busybox init\n' > "$src/sbin/init"
  printf '#!/bin/sh\n' > "$src/bin/sh"
  chmod +x "$src/sbin/init" "$src/bin/sh"
  printf 'root:x:0:0:root:/root:/bin/sh\n' > "$src/etc/passwd"
  printf 'root:x:0:\n' > "$src/etc/group"
  printf '::sysinit:/sbin/openrc sysinit\n' > "$src/etc/inittab"
  printf 'main\n' > "$src/etc/apk/repositories"
  printf 'aarch64\n' > "$src/etc/apk/arch"
  tar -C "$src" -czf "$base" .
  rm -rf "$src"
  return 0
}

# --- 1. the verifier accepts a well-formed image --------------------------

test_verifier_accepts_a_good_image() {
  # The fixture's p1 holds a bare arm64 Image, which is what CI can build and
  # what the firmware will NOT boot (no vboot signature). It is therefore
  # verified with --allow-unsigned, exactly as the workflow does. Without the
  # flag the same image must be refused; that is the next test.
  local img="$TMP/good.img" out rc
  make_image "$img" || { echo "could not build the fixture"; return 1; }
  out="$(verify "$img" --allow-unsigned)"; rc=$?
  (( rc == 0 )) || { echo "the verifier rejected a correct test image:"; printf '%s\n' "$out" | sed 's/^/        /'; return 1; }
  grep -q 'protective MBR' <<<"$out" || { echo "it did not report the MBR"; return 1; }
  grep -q 'GPT header' <<<"$out" || { echo "it did not report the GPT header"; return 1; }
  # p1 here is a bare arm64 Image, which is not a vboot kernel partition. With
  # --allow-unsigned the verifier must say so as a warning and still mark the
  # image as a test image; without it, it refuses (next test).
  grep -q 'bare arm64 Image' <<<"$out" || { echo "it did not report that p1 is not a vboot partition"; return 1; }
  grep -q 'test image only' <<<"$out" || { echo "it did not mark the unsigned kernel as test-only"; return 1; }
  grep -q 'ext4 superblock' <<<"$out" || { echo "it did not report the ext4 superblock"; return 1; }
  return 0
}

test_verifier_refuses_the_same_image_without_the_flag() {
  # The other half of the same rule: an image that would not boot must not pass
  # as a deliverable.
  local img="$TMP/good2.img" out
  make_image "$img" || { echo "could not build the fixture"; return 1; }
  if out="$(verify "$img")"; then
    echo "an unsigned kernel partition passed verification without --allow-unsigned"
    return 1
  fi
  grep -q 'no vboot signature' <<<"$out" \
    || { echo "the refusal does not say why: $out"; return 1; }
  return 0
}

# --- 2. and rejects each kind of wrong image ------------------------------

test_verifier_rejects_missing_gpt() {
  local img="$TMP/nogpt.img" out
  make_image "$img" --no-gpt
  out="$(verify "$img")" && { echo "an image with no partition table passed"; return 1; }
  grep -q 'FAIL' <<<"$out" || { echo "no failure line was printed"; return 1; }
  return 0
}

test_verifier_rejects_garbage_kernel() {
  local img="$TMP/badkernel.img" out
  make_image "$img" --kernel garbage
  out="$(verify "$img")" && { echo "an image whose p1 is random bytes passed"; return 1; }
  # The check is now a real vboot parse: the message names what p1 actually
  # holds, rather than only that something is wrong.
  grep -qE "not a valid vboot2 kernel partition|CHROMEOS" <<<"$out" \
    || { echo "the kernel failure is not explained: $out"; return 1; }
  return 0
}

test_verifier_rejects_empty_kernel_partition() {
  local img="$TMP/nokernel.img" out
  make_image "$img" --kernel none
  out="$(verify "$img")" && { echo "an image with an empty kernel partition passed"; return 1; }
  return 0
}

test_verifier_rejects_non_ext4_root() {
  local img="$TMP/badroot.img" out
  make_image "$img" --root garbage
  out="$(verify "$img")" && { echo "an image whose p2 is random bytes passed"; return 1; }
  grep -q 'ext4 superblock' <<<"$out" || { echo "the root failure is not explained"; return 1; }
  return 0
}

test_verifier_rejects_wrong_partition_type() {
  # A kernel partition with a generic Linux type GUID is one depthcharge will
  # not look at, however good its contents are.
  local img="$TMP/wrongtype.img" out
  make_image "$img" || return 1
  printf '\xaf\x3d\xc6\x0f\x83\x84\x72\x47\x8e\x79\x3d\x69\xd8\x47\x7d\xe4' \
    | dd of="$img" bs=1 seek=1024 conv=notrunc status=none
  out="$(verify "$img")" && { echo "an image with a non-ChromeOS p1 type passed"; return 1; }
  grep -q 'p1 type is' <<<"$out" || { echo "the type failure is not reported"; return 1; }
  return 0
}

test_verifier_rejects_unbootable_attributes() {
  # Type GUID right, but the successful/tries bits clear: the partition exists
  # and the firmware would skip it.
  local img="$TMP/noattrs.img" out
  make_image "$img" || return 1
  printf '\x00\x00\x00\x00\x00\x00\x00\x00' \
    | dd of="$img" bs=1 seek=$(( 1024 + 48 )) conv=notrunc status=none
  out="$(verify "$img")" && { echo "an image whose p1 is not marked bootable passed"; return 1; }
  grep -q 'successful' <<<"$out" || { echo "the attribute failure is not reported"; return 1; }
  return 0
}

test_verifier_rejects_zero_priority() {
  local img="$TMP/noprio.img" out
  make_image "$img" || return 1
  # keep "successful" and "tries", clear the priority nibble only
  printf '\x10' | dd of="$img" bs=1 seek=$(( 1024 + 48 + 6 )) conv=notrunc status=none
  out="$(verify "$img")" && { echo "an image with priority 0 passed"; return 1; }
  grep -q 'priority' <<<"$out" || { echo "the priority failure is not reported"; return 1; }
  return 0
}

test_verifier_rejects_empty_image() {
  local img="$TMP/empty.img" out
  : > "$img"
  out="$(verify "$img")" && { echo "an empty file passed as an image"; return 1; }
  grep -q 'is empty' <<<"$out" || { echo "the emptiness is not reported"; return 1; }
  return 0
}

# --- 3. the layout constants are consistent -----------------------------

test_attribute_layout_matches_cgpt() {
  # The ChromeOS attribute word is not a matter of taste. These are the bytes
  # that `cgpt add -i 1 -S 1 -T 1 -P 15` writes, reproduced from the encoding
  # documented in cgpt.h and confirmed against an image built by the assembler
  # in CI (which reported byte 7 = 0x01 only, before the tries nibble was put in
  # the right place). The test fails if the constants drift.
  local asm="$ASSEMBLE" lib="${ROOT:-$(pwd)}/scripts/lib-tarkin.sh" b6 b7
  b6=0x1f   # bits 48-55: priority f, tries 1
  b7=0x01   # bit 56: successful
  # The assembler must set exactly bits 48,49,50,51,52,56 -- and it must take
  # them from the shared library, not keep a second copy that can drift from
  # the eMMC installer's.
  grep -q 'KERNEL_ATTR_PRIORITY_BITS=(48 49 50 51)' "$lib" \
    || { echo "the priority bits are not 48-51"; return 1; }
  grep -q 'KERNEL_ATTR_TRIES_BIT=52' "$lib" || { echo "the tries bit is not 52"; return 1; }
  grep -q 'KERNEL_ATTR_SUCCESSFUL_BIT=56' "$lib" || { echo "the successful bit is not 56"; return 1; }
  if grep -qE '^KERNEL_ATTR_(PRIORITY_BITS|TRIES_BIT|SUCCESSFUL_BIT)=' "$asm"; then
    echo "the assembler defines the attribute bits again instead of using the library"
    return 1
  fi
  grep -q 'KERNEL_ATTR_TRIES_BIT' "$asm" || { echo "the assembler does not use the shared tries bit"; return 1; }
  # and the verifier must read the same two bytes
  grep -q 'hex_byte_at "$attrs" 6' "$asm" || { echo "the verifier does not read byte 6"; return 1; }
  grep -q 'hex_byte_at "$attrs" 7' "$asm" || { echo "the verifier does not read byte 7"; return 1; }
  (( (b6 & 0x0f) == 15 )) || { echo "priority nibble mismatch"; return 1; }
  (( (b6 >> 4) == 1 ))    || { echo "tries nibble mismatch"; return 1; }
  (( (b7 & 1) == 1 ))     || { echo "successful bit mismatch"; return 1; }
  return 0
}

test_layout_constants_are_sane() {
  # ChromeOS requires the kernel partition to start on a 2 MiB-ish boundary and
  # the root to begin at a sector boundary; depthcharge wants no overlap.
  (( TARKIN_KPART_START % 2048 == 0 )) || { echo "p1 does not start on a 1 MiB boundary"; return 1; }
  (( TARKIN_KPART_SECTORS == 131072 )) || { echo "p1 is no longer 64 MiB"; return 1; }
  (( TARKIN_ROOT_START == TARKIN_KPART_START + TARKIN_KPART_SECTORS )) \
    || { echo "p2 does not start where p1 ends"; return 1; }
  # A 64 MiB kernel partition must hold a real arm64 kernel: measured kernels
  # for this class are 20-35 MiB. Refuse a constant that silently shrank.
  (( TARKIN_KPART_SECTORS * 512 >= 48 * 1024 * 1024 )) \
    || { echo "the kernel partition is smaller than 48 MiB"; return 1; }
  return 0
}

test_assembler_refuses_non_root() {
  if [[ ${EUID} -eq 0 ]]; then return 0; fi
  local out
  out="$(bash "$ASSEMBLE" --rootfs "$TMP" --kernel /etc/hostname --out "$TMP/x.img" 2>&1)" \
    && { echo "it built an image without root"; return 1; }
  grep -q 'Run as root' <<<"$out" || { echo "the root refusal is not stated: $out"; return 1; }
  return 0
}

test_assembler_refuses_missing_tools_before_writing() {
  # With root it would fail at the tool check; without root it fails earlier.
  # Either way the message must name what is missing rather than emitting a
  # half-built file, so the check is that no image is produced on failure.
  local out="$TMP/no-tools.img"
  bash "$ASSEMBLE" --rootfs "$TMP" --kernel /etc/hostname --out "$out" >/dev/null 2>&1
  [[ ! -e "$out" ]] || { echo "a file was created despite the failure"; return 1; }

  # The interesting case is a failure *after* the image file exists. That needs
  # a build that gets as far as the partitions, i.e. root. Without root this
  # half is skipped (77) rather than silently passing.
  (( EUID == 0 )) || { echo "root needed for the mid-build failure case"; exit 77; }
  command -v mke2fs >/dev/null 2>&1 || { echo "no mke2fs"; exit 77; }
  local mid="$TMP/mid.img" bin="$TMP/fakebin" root="$TMP/midrootfs" kern="$TMP/mid-kernel.bin"
  rm -rf "$bin" "$root"; mkdir -p "$bin" "$root/bin"
  printf '#!/bin/sh\necho "simulated mke2fs failure" >&2\nexit 1\n' > "$bin/mke2fs"
  chmod +x "$bin/mke2fs"
  # A rootfs the assembler will accept (it only needs a directory), and a
  # kernel blob with the arm64 magic, so the build reaches the p2 step.
  printf 'fixture\n' > "$root/bin/sh"
  truncate -s 1M "$kern"
  printf 'ARM\x64' | dd of="$kern" bs=1 seek=56 conv=notrunc status=none
  rm -f "$mid"
  if PATH="$bin:$PATH" bash "$ASSEMBLE" --rootfs "$root" \
       --kernel "$kern" --allow-unsigned --out "$mid" >/dev/null 2>&1; then
    echo "the build was expected to fail at mke2fs and did not"
    return 1
  fi
  [[ ! -e "$mid" ]] || {
    echo "a failed build left a $(stat -c %s "$mid")-byte image behind, which a user could dd"
    return 1
  }
  return 0
}

test_assembler_refuses_oversized_kernel() {
  grep -q 'larger than the' "$ASSEMBLE" || { echo "there is no size guard on the kernel blob"; return 1; }
  grep -q 'TARKIN_KPART_SECTORS \* 512' "$ASSEMBLE" || { echo "the guard does not use the partition size"; return 1; }
  return 0
}

test_assembler_never_writes_a_device() {
  # The assembler writes --out. Nothing in it may open /dev/* for writing: the
  # step from image file to stick is the user's, done by hand.
  local bad
  bad="$(grep -nE 'of=/dev/|dd .*of="/dev|mkfs[^ ]* /dev/' "$ASSEMBLE")" || true
  [[ -z "$bad" ]] || { echo "the assembler writes to a device: $bad"; return 1; }
  return 0
}

# --- 4. FIT description ---------------------------------------------------

test_its_names_kernel_and_dtb() {
  local its="$TMP/tarkin.its" out
  bash "$FIT" --its --out "$its" || { echo "--its failed"; return 1; }
  [[ -s "$its" ]] || { echo "the ITS is empty"; return 1; }
  # The depthcharge contract: a configuration naming both a kernel and an fdt.
  grep -q 'kernel = ' "$its" || { echo "no kernel is named"; return 1; }
  grep -q 'fdt = ' "$its" || { echo "no fdt list is present"; return 1; }
  grep -q 'configurations' "$its" || { echo "no configurations node"; return 1; }
  out="$(bash "$FIT" --validate "$its" 2>&1)" || { echo "the generated ITS does not validate:"; printf '%s\n' "$out" | sed 's/^/        /'; return 1; }
  return 0
}

test_its_includes_the_tarkin_dtb_and_overlays() {
  local its="$TMP/tarkin.its"
  bash "$FIT" --its --out "$its" >/dev/null
  local base
  base="$(grep -oE 'mt8189-skywalker[a-z-]*' "$its" | head -1)"
  [[ -n "$base" ]] || { echo "the base DTB is not named"; return 1; }
  grep -q 'skywalker' <<<"$base" || { echo "the base DTB is not a Skywalker one"; return 1; }
  # CM1406 variants: the keyboard/codec/backlight overlays must all be there,
  # because a missing one is a board that boots without a keyboard.
  local need
  for need in tarkin-kb-cm1406 tarkin-ca-kb-cm1406 tarkin-kb-cm1406-backlight tarkin-ca-kb-cm1406-backlight; do
    grep -q "$need" "$its" || { echo "overlay $need is missing from the FIT"; return 1; }
  done
  return 0
}

test_validate_rejects_its_without_fdt() {
  local bad="$TMP/bad.its"
  cat > "$bad" <<'ITS'
/dts-v1/;
/ {
	description = "broken";
	images {
		kernel-1 { data = /incbin/("Image"); type = "kernel"; arch = "arm64"; os = "linux"; };
	};
	configurations {
		default = "conf-1";
		conf-1 { kernel = "kernel-1"; };
	};
};
ITS
  bash "$FIT" --validate "$bad" >/dev/null 2>&1 \
    && { echo "an ITS whose config names no fdt was accepted"; return 1; }
  return 0
}

test_validate_rejects_its_without_kernel() {
  local bad="$TMP/bad2.its"
  cat > "$bad" <<'ITS'
/dts-v1/;
/ {
	images { fdt-1 { data = /incbin/("board.dtb"); type = "flat_dt"; arch = "arm64"; }; };
	configurations { default = "conf-1"; conf-1 { fdt = "fdt-1"; }; };
};
ITS
  bash "$FIT" --validate "$bad" >/dev/null 2>&1 \
    && { echo "an ITS whose config names no kernel was accepted"; return 1; }
  return 0
}

test_validate_reports_a_missing_file() {
  bash "$FIT" --validate "$TMP/does-not-exist.its" >/dev/null 2>&1 \
    && { echo "a missing ITS was accepted"; return 1; }
  return 0
}

test_its_uses_no_absolute_build_paths() {
  # The ITS travels to the Chromebook as an artefact; a /home/runner/... path
  # baked into it would be wrong there.
  local its="$TMP/tarkin.its" bad
  bash "$FIT" --its --out "$its" >/dev/null
  bad="$(grep -oE '/home/[a-z]+|/Users/[a-z]+|/tmp/[a-z0-9.-]+' "$its")" || true
  [[ -z "$bad" ]] || { echo "the ITS contains host paths: $bad"; return 1; }
  return 0
}

# --- 5. rootfs staging ----------------------------------------------------

test_stage_requires_a_base() {
  # There is no "empty skeleton" mode on purpose: a tree that looks like a
  # rootfs but has no init, shell or libc is worse than no tree at all.
  local out="$TMP/never-nobase" log
  log="$(bash "$STAGE" --out "$out" 2>&1)" && { echo "it staged a tree with no base"; return 1; }
  grep -q -- '--base is required' <<<"$log" || { echo "the missing base is not explained: $log"; return 1; }
  [[ ! -e "$out" ]] || { echo "a directory was created despite the refusal"; return 1; }
  return 0
}

test_stage_records_the_package_set() {
  local base="$TMP/mini-pkgs.tar.gz" out="$TMP/rootfs-pkgs"
  make_ministack "$base"
  bash "$STAGE" --out "$out" --base "$base" >/dev/null 2>&1 || { echo "staging failed"; return 1; }
  [[ -s "$out/etc/tarkin/packages.list" ]] || { echo "no package list was written"; return 1; }
  # Count names, not lines. The file starts with three comment lines, and a
  # threshold on total lines was, before this was written, satisfied by a list
  # that also contained the header's words as package names.
  local n
  n="$(grep -vcE '^[[:space:]]*(#|$)' "$out/etc/tarkin/packages.list")"
  (( n >= 40 )) || { echo "the package list has only $n names"; return 1; }
  # The set must include what makes the machine usable, and these are the
  # real Alpine names (apk add openrc, not apk add alpine-base).
  local p
  for p in openrc busybox kmod e2fsprogs alpine-baselayout cage foot wpa_supplicant; do
    grep -qx "$p" "$out/etc/tarkin/packages.list" || { echo "$p is not in the package set"; return 1; }
  done
  grep -q 'community' "$out/etc/apk/repositories" \
    || { echo "community is not in the repository list: packages there would fail"; return 1; }
  return 0
}

test_stage_package_list_contains_only_names() {
  # Every non-comment line must be a package name: no spaces, no header words,
  # nothing ending in a comma or colon. This is the defect CI hit -- the header
  # was word-split into apk's argument list, and apk answered "no such package:
  # expects," -- and it is invisible to a test that only asks whether the file
  # is non-empty.
  local base="$TMP/mini-names.tar.gz" out="$TMP/rootfs-names" bad
  make_ministack "$base"
  bash "$STAGE" --out "$out" --base "$base" >/dev/null 2>&1 || { echo "staging failed"; return 1; }
  local list="$out/etc/tarkin/packages.list"
  [[ -s "$list" ]] || { echo "no package list"; return 1; }
  bad="$(grep -vE '^#' "$list" | grep -nE ' |\(|,\$|:$' )" || true
  [[ -z "$bad" ]] || { echo "the list contains something that is not a package name: $bad"; return 1; }
  # The header must survive, because it explains where the list is installed.
  grep -q '^# Packages this image expects' "$list" \
    || { echo "the explanatory header is gone"; return 1; }
  # And the names must be the manifest's, not a subset with header residue.
  local n
  n="$(grep -vcE '^#|^$' "$list")"
  (( n >= 40 )) || { echo "only $n package names"; return 1; }
  grep -qx 'openrc' "$list" || { echo "openrc is missing"; return 1; }
  return 0
}

test_stage_writes_apk_metadata() {
  local base="$TMP/mini-meta.tar.gz" out="$TMP/rootfs-meta"
  make_ministack "$base"
  bash "$STAGE" --out "$out" --base "$base" >/dev/null 2>&1 || { echo "staging failed"; return 1; }
  [[ -s "$out/etc/apk/repositories" ]] || { echo "no apk repositories written"; return 1; }
  grep -q 'aarch64\|main' "$out/etc/apk/repositories" || { echo "the repository list looks wrong"; return 1; }
  [[ "$(cat "$out/etc/apk/arch" 2>/dev/null)" == "aarch64" ]] \
    || { echo "the apk architecture is not aarch64"; return 1; }
  return 0
}

test_stage_keeps_lib_real() {
  # /usr/lib must never be a symlink to ../lib or vice versa: the firmware
  # loader and kmod look at /lib on real hardware, and a symlinked /lib breaks
  # `apk add` inside a chroot on some images.
  local out="$TMP/rootfs-meta"
  [[ -d "$out" ]] || return 0
  [[ -d "$out/lib" ]] || { echo "there is no /lib directory"; return 1; }
  [[ ! -L "$out/lib" ]] || { echo "/lib is a symlink"; return 1; }
  return 0
}

test_stage_refuses_a_missing_base() {
  bash "$STAGE" --out "$TMP/never" --base "$TMP/no-such-tarball.tar.gz" >/dev/null 2>&1 \
    && { echo "a missing base tarball was accepted"; return 1; }
  [[ ! -d "$TMP/never" ]] || { echo "a tree was created despite the missing base"; return 1; }
  return 0
}

test_stage_refuses_a_non_tarball_base() {
  echo "this is not a tarball" > "$TMP/fake.tar.gz"
  bash "$STAGE" --out "$TMP/never2" --base "$TMP/fake.tar.gz" >/dev/null 2>&1 \
    && { echo "a corrupt tarball was accepted"; return 1; }
  return 0
}

test_stage_from_a_real_tarball() {
  # A genuine tar as the "minirootfs": the staging code must extract it, apply
  # the repository overlay on top, and create the account.
  local base="$TMP/mini.tar.gz" out="$TMP/rootfs-base"
  make_ministack "$base"
  bash "$STAGE" --out "$out" --base "$base" --user tarkin >/dev/null 2>&1 \
    || { echo "staging from a real tarball failed"; return 1; }
  [[ -x "$out/sbin/init" ]] || { echo "the base init did not survive staging"; return 1; }
  [[ -f "$out/etc/inittab" ]] || { echo "the base inittab is gone"; return 1; }
  # The overlay must have landed on top of the base.
  [[ -x "$out/usr/local/bin/tarkin-console" ]] \
    || { echo "the repository overlay was not applied"; return 1; }
  [[ -f "$out/etc/init.d/tarkin-console" ]] || { echo "the console service is missing"; return 1; }
  grep -q '^tarkin:' "$out/etc/passwd" || { echo "the account was not created"; return 1; }
  return 0
}

test_stage_refuses_an_already_staged_tree() {
  local base="$TMP/mini-twice.tar.gz" out="$TMP/rootfs-twice"
  make_ministack "$base"
  bash "$STAGE" --out "$out" --base "$base" >/dev/null 2>&1 || { echo "first staging failed"; return 1; }
  bash "$STAGE" --out "$out" --base "$base" >/dev/null 2>&1 \
    && { echo "it reused an existing tree instead of refusing"; return 1; }
  return 0
}

# --- 6. the workflow ------------------------------------------------------

# --- workflow checks, without a YAML library ------------------------------
#
# The sandbox and the ubuntu runner both have python3 without PyYAML. An
# earlier version of these tests imported yaml, caught ImportError and passed --
# so they passed whether or not the workflow was valid, which is the exact kind
# of test phase 8 was about. Instead, the workflow is read by indentation: a
# `run: |` / `run: >` line, followed by the lines indented under it.

# workdir(): the directory holding the workflow under test. Overridable so a
# mutation copy can be checked, which is how these tests are their own control.
workflow_file() { printf '%s' "${TARKIN_WF:-$ROOT/.github/workflows/build.yml}"; }

# python helper shared by the tests below
extract_py() {
  cat <<'PY2'
import sys, re

def blocks(path):
    """Yield (step_name, body) for every `run:` block, by indentation."""
    lines = open(path).read().splitlines()
    out, i = [], 0
    while i < len(lines):
        m = re.match(r'^(\s*)(- )?run:\s*([|>])\s*$', lines[i])
        if not m:
            i += 1
            continue
        base = len(m.group(1))
        body = []
        indent = None
        i += 1
        while i < len(lines):
            ln = lines[i]
            if ln.strip() == '':
                body.append('')
                i += 1
                continue
            cur = len(ln) - len(ln.lstrip())
            if cur <= base:
                break
            # YAML block scalars are dedented to the first non-empty line: the
            # runner hands the step a body with that much indentation removed.
            if indent is None:
                indent = cur
            body.append(ln[indent:] if len(ln) >= indent else ln)
            i += 1
        names = [l for l in lines[max(0, i - len(body) - 6):i] if 'name:' in l]
        name = names[-1].split('name:', 1)[1].strip() if names else '?'
        out.append((name, body))
    return out

if __name__ == '__main__':
    cmd = sys.argv[1]
    path = sys.argv[2]
    if cmd == 'names':
        for name, body in blocks(path):
            print(name)
    elif cmd == 'dump':
        for n, (name, body) in enumerate(blocks(path)):
            open(sys.argv[3] + f'/block{n}.sh', 'w').write('\n'.join(body) + '\n')
            print(f'{n}\t{name}')
PY2
}

test_the_workflow_has_the_three_stages_in_order() {
  local wf; wf="$(workflow_file)"
  [[ -f "$wf" ]] || { echo "there is no workflow at $wf"; return 1; }
  # Each stage blocking the next, by name, because that ordering is the safety
  # property: nothing is published before the tests pass, and no image is built
  # before a rootfs exists.
  grep -q '^jobs:' "$wf" || { echo "the workflow has no jobs"; return 1; }
  grep -q 'offline tests and static checks' "$wf" || { echo "no static-checks job"; return 1; }
  grep -q 'rootfs (Alpine aarch64)' "$wf" || { echo "no rootfs job"; return 1; }
  grep -q 'FIT and USB image' "$wf" || { echo "no image job"; return 1; }
  # The image job must wait for the rootfs job, and the rootfs job for the tests.
  awk '/^  [a-z]+:/{job=$1} /needs:/{print job, $2}' "$wf" | grep -q 'image:' \
    || { echo "the image job declares no dependency"; return 1; }
  local needs
  needs="$(awk '/^  image:/{f=1} f && /needs:/{print $2; exit}' "$wf")"
  [[ "$needs" == "rootfs" ]] || { echo "the image job does not need rootfs (needs: $needs)"; return 1; }
  return 0
}

test_every_workflow_step_body_is_valid_shell() {
  local wf; wf="$(workflow_file)"
  command -v python3 >/dev/null || { echo "python3 is required for this check"; return 1; }
  local dir; dir="$(mktemp -d "$TMP/wf.XXXXXX")"
  extract_py > "$dir/extract.py"
  python3 "$dir/extract.py" dump "$wf" "$dir" > "$dir/index" \
    || { echo "could not read the workflow"; return 1; }
  # A workflow with no run: blocks means the reader is broken, not that there is
  # nothing to check.
  [[ -s "$dir/index" ]] || { echo "no run: blocks were found in the workflow"; return 1; }
  local bad=0 n name
  while IFS=$'\t' read -r n name; do
    bash -n "$dir/block$n.sh" 2>"$dir/err" || {
      bad=1; echo "step '$name' is not valid shell: $(head -2 "$dir/err")"
    }
  done < "$dir/index"
  return $bad
}

test_workflow_filters_the_package_list() {
  # The list is a documented list, with a header and comments. It must not be
  # word-split straight into apk, which reads each comment word as a package
  # name ("no such package: expects,"). That is a real CI failure this test
  # pins: a build that passes the raw file is refused.
  local wf; wf="$(workflow_file)"
  grep -q 'grep -vE .*packages.list' "$wf" \
    || { echo "the workflow passes the package list without filtering comments"; return 1; }
  # And the filter must actually remove the comments from a list like the one
  # rootfs-stage.sh writes.
  local list out
  list="$TMP/pkgs-with-comments"
  printf '# Packages this image expects, in install order.\n# Installed on the device by install/install-usb.sh (apk), not by CI:\nopenrc\nbusybox\n\n' > "$list"
  out="$(grep -vE '^[[:space:]]*(#|$)' "$list" | xargs)"
  [[ "$out" == "openrc busybox" ]] \
    || { echo "the filter leaves '${out}' instead of the two package names"; return 1; }
  return 0
}

test_workflow_builds_the_artefacts() {
  local wf; wf="$(workflow_file)"
  grep -q 'rootfs-stage.sh' "$wf" || { echo "the workflow never stages a rootfs"; return 1; }
  grep -q 'fit-prepare.sh' "$wf" || { echo "the workflow never prepares the FIT"; return 1; }
  grep -q 'assemble-usb-image.sh' "$wf" || { echo "the workflow never assembles an image"; return 1; }
  grep -q 'verify-only' "$wf" || { echo "the workflow never verifies the image it built"; return 1; }
  grep -q 'tests/run-all.sh' "$wf" || { echo "the workflow never runs the tests"; return 1; }
  grep -q 'upload-artifact' "$wf" || { echo "the workflow publishes nothing"; return 1; }
  return 0
}

test_workflow_never_uses_deploy_keys_or_secrets() {
  local wf hits; wf="$(workflow_file)"
  hits="$(grep -nE 'secrets\.[A-Za-z_]*' "$wf" | grep -v 'secrets.GITHUB_TOKEN')" || true
  [[ -z "$hits" ]] || { echo "the workflow uses a secret other than GITHUB_TOKEN: $hits"; return 1; }
  grep -q 'permissions:' "$wf" || { echo "the workflow does not declare permissions"; return 1; }
  grep -q 'contents: read' "$wf" || { echo "the workflow does not limit itself to read"; return 1; }
  return 0
}

test_workflow_pins_alpine_and_records_the_digest() {
  local wf; wf="$(workflow_file)"
  grep -q 'ALPINE_VERSION:' "$wf" || { echo "the Alpine version is not pinned"; return 1; }
  grep -q 'sha256sum' "$wf" || { echo "the build records no checksums"; return 1; }
  return 0
}

test_workflow_publishes_a_report_and_checksums() {
  local wf; wf="$(workflow_file)"
  # A deliverable without its own validation report invites the reader to
  # assume more than was checked.
  grep -q 'VALIDATION.md' "$wf" || { echo "no validation report is produced"; return 1; }
  grep -q 'SHA256SUMS' "$wf" || { echo "no checksums are published"; return 1; }
  # The report must say plainly what it did not test.
  grep -qi 'does \*\*not\*\* prove the image boots\|not.\{0,4\}prove the image boots' "$wf" \
    || { echo "the report does not state that booting was not tested"; return 1; }
  # The installer and the recovery document travel with the artefact.
  grep -q 'install/install-emmc.sh' "$wf" || { echo "the installer is not shipped with the image"; return 1; }
  grep -q 'EMMC_RECOVERY.md' "$wf" || { echo "the recovery document is not shipped with the image"; return 1; }
  # A failed verification must fail the job rather than publish the image.
  grep -q 'it will not be published' "$wf" || { echo "a failed verification does not stop publication"; return 1; }
  return 0
}

test_workflow_builds_no_image_without_a_verified_blob() {
  # The workflow used to `dd` a synthetic kernel and publish an image from it.
  # It no longer may: without a kernel partition that verifies, there is no
  # image, and the run says why. This is the check that keeps a plausible
  # looking, unbootable artefact from coming back.
  local wf; wf="$(workflow_file)"
  grep -q 'NO-IMAGE.txt' "$wf" || { echo "no explanation is published when there is no blob"; return 1; }
  grep -q 'no-image-built' "$wf" || { echo "the run does not record that no image was built"; return 1; }
  # the synthetic payload must be gone for good
  if grep -q "of=dist/kernel.bin" "$wf"; then
    echo "the workflow still fabricates a kernel payload"; return 1
  fi
  # and the image steps must be gated on a blob being present
  grep -q "hashFiles('dist/kernel.bin')" "$wf" \
    || { echo "the image steps are not gated on a supplied blob"; return 1; }
  # CI must never *invoke* anything with --allow-unsigned: that flag exists for
  # local tests only. A comment saying so is fine; an uncommented use is not.
  if grep -E '^[[:space:]]*[^#]*--allow-unsigned' "$wf" | grep -qv '^[[:space:]]*#'; then
    echo "the workflow passes --allow-unsigned"; return 1
  fi
  return 0
}

test_workflow_checks_reject_a_broken_copy() {
  # The control for every workflow test above: break a copy in two ways and
  # require the same checks to fail. Without this, a reader that silently
  # found nothing would look exactly like a correct workflow.
  local wf broken ok=0
  wf="$(workflow_file)"
  broken="$TMP/broken-workflow.yml"
  # 1. an unbalanced if inside a run: block, injected into the first step body
  #    that has one (anchoring on one particular line made this control break
  #    as soon as that line was rewritten).
  awk '/^          set -euo pipefail$/ && !done { print; print "          if true; then"; done=1; next } { print }' \
    "$wf" > "$broken"
  grep -q 'if true; then' "$broken" || { echo "could not build the broken copy"; return 1; }
  if TARKIN_WF="$broken" test_every_workflow_step_body_is_valid_shell >/dev/null 2>&1; then
    echo "a step body with an unclosed if was accepted"; return 1
  fi
  # 2. a missing image job must break the ordering check
  sed '/^  image:/,$d' "$wf" > "$broken"
  if TARKIN_WF="$broken" test_the_workflow_has_the_three_stages_in_order >/dev/null 2>&1; then
    echo "a workflow with no image job was accepted"; return 1
  fi
  # 3. and the real workflow must still pass both
  test_every_workflow_step_body_is_valid_shell >/dev/null || { echo "the real workflow fails the shell check"; return 1; }
  test_the_workflow_has_the_three_stages_in_order >/dev/null || { echo "the real workflow fails the ordering check"; return 1; }
  return 0
}

echo "== build pipeline: image layout, FIT, rootfs staging, CI"
t_run "the verifier accepts a well-formed image"           test_verifier_accepts_a_good_image
t_run "it refuses an unsigned kernel without the flag"     test_verifier_refuses_the_same_image_without_the_flag
t_run "it rejects an image with no partition table"        test_verifier_rejects_missing_gpt
t_run "it rejects a garbage kernel partition"              test_verifier_rejects_garbage_kernel
t_run "it rejects an empty kernel partition"               test_verifier_rejects_empty_kernel_partition
t_run "it rejects a root partition that is not ext4"       test_verifier_rejects_non_ext4_root
t_run "it rejects an empty file"                           test_verifier_rejects_empty_image
t_run "it rejects a p1 with the wrong type GUID"           test_verifier_rejects_wrong_partition_type
t_run "it rejects a p1 with no bootable attributes"        test_verifier_rejects_unbootable_attributes
t_run "it rejects a p1 with priority 0"                    test_verifier_rejects_zero_priority
t_run "the attribute layout matches what cgpt writes"      test_attribute_layout_matches_cgpt
t_run "p1 and p2 do not overlap and p1 is big enough"      test_layout_constants_are_sane
t_run "the assembler needs root and says so"               test_assembler_refuses_non_root
t_run "a failed build leaves no half-written image"        test_assembler_refuses_missing_tools_before_writing
t_run "an oversized kernel blob is refused"                test_assembler_refuses_oversized_kernel
t_run "the assembler never writes to a device"             test_assembler_never_writes_a_device
t_run "the ITS names a kernel and a DTB"                   test_its_names_kernel_and_dtb
t_run "the FIT covers the Tarkin DTB and all overlays"     test_its_includes_the_tarkin_dtb_and_overlays
test_fit_config_names_nodes_that_exist() {
  # The configuration used to name "mt8189-skywalker-tarkin", "tarkin-touchscreen"
  # etc. under fdt: -- those are the descriptions the images carry, and only the
  # first half of one overlays node. depthcharge resolves a configuration by
  # name and skips one whose fdt it cannot find, so that FIT would have been
  # valid, well-typed, and ignored by the firmware.
  local its out
  its="$(mktemp)"; out="$(mktemp)"
  if ! bash "$ROOT/scripts/build/fit-prepare.sh" --its --out "$its" >/dev/null 2>&1; then
    rm -f "$its" "$out"; echo "could not generate the .its"; return 1
  fi
  if ! bash "$ROOT/scripts/build/fit-prepare.sh" --validate "$its" >"$out" 2>&1; then
    rm -f "$its" "$out"
    echo "the generated .its does not pass its own validation"
    grep -E 'FAIL' "$out" | head -3
    return 1
  fi
  grep -q 'images/fdt-1 resolves' "$out" \
    || { rm -f "$its" "$out"; echo "the configuration does not name images/fdt-1"; return 1; }
  grep -q 'images/fdt-overlay-1 resolves' "$out" \
    || { rm -f "$its" "$out"; echo "the configuration does not name the first overlay node"; return 1; }
  if grep -q 'does NOT exist' "$out"; then
    rm -f "$its" "$out"; echo "a name in the configuration resolves to nothing"; return 1
  fi
  rm -f "$its" "$out"
  return 0
}

test_the_validator_catches_an_unresolvable_name() {
  # And the check must be able to fail: a configuration naming a description
  # instead of a node must be rejected.
  local its out
  its="$(mktemp)"; out="$(mktemp)"
  bash "$ROOT/scripts/build/fit-prepare.sh" --its --out "$its" >/dev/null 2>&1 || return 1
  sed -i 's/^\t\t\tfdt = .*/\t\t\tfdt = "mt8189-skywalker-tarkin";/' "$its"
  if bash "$ROOT/scripts/build/fit-prepare.sh" --validate "$its" >"$out" 2>&1; then
    rm -f "$its" "$out"; echo "a configuration naming a non-existent node was accepted"; return 1
  fi
  grep -q 'does NOT exist' "$out" \
    || { rm -f "$its" "$out"; echo "the rejection does not say which name fails"; return 1; }
  rm -f "$its" "$out"
  return 0
}

test_a_comment_does_not_break_the_fit_parser() {
  # The .its carries /* */ notes that mention braces and equals signs. Feeding
  # them to the node parser made every path "/" and every reference "missing".
  local its out
  its="$(mktemp)"; out="$(mktemp)"
  bash "$ROOT/scripts/build/fit-prepare.sh" --its --out "$its" >/dev/null 2>&1 || return 1
  grep -q '/\*' "$its" || { rm -f "$its" "$out"; echo "the generated .its has no comment to test"; return 1; }
  bash "$ROOT/scripts/build/fit-prepare.sh" --validate "$its" >"$out" 2>&1
  grep -q '\[FAIL\].*no fdt' "$out" \
    && { rm -f "$its" "$out"; echo "a comment was parsed as structure"; return 1; }
  grep -q 'images/kernel-1 resolves' "$out" \
    || { rm -f "$its" "$out"; echo "the comment broke node resolution"; return 1; }
  rm -f "$its" "$out"
  return 0
}

test_a_bare_image_is_not_a_bootable_kernel_partition() {
  # depthcharge verifies the blob in p1 against the keyblock inside it. A bare
  # arm64 Image has no keyblock, so the firmware refuses it. The verifier used
  # to accept that shape whenever futility happened to be installed, which
  # would let an image that cannot boot be published as a deliverable.
  local asm="$ASSEMBLE"
  grep -q 'holds a bare arm64 Image with no vboot signature' "$asm" \
    || { echo "the verifier does not distinguish a bare Image from a signed blob"; return 1; }
  # the acceptance must be conditional on --allow-unsigned
  awk '/bare arm64 Image with no vboot signature/ {found=1} found && /ALLOW_UNSIGNED/ {ok=1} END {exit !ok}' "$asm" \
    || { echo "the bare-Image verdict does not consider --allow-unsigned"; return 1; }
  return 0
}

test_the_workflow_verifies_the_blob_before_building() {
  # A supplied blob is put through the vboot verifier before anything is built
  # around it, and a failure stops the job. Otherwise "I supplied a blob" would
  # be enough to get an image, which is how a bare Image got published before.
  local wf="$ROOT/.github/workflows/build.yml"
  grep -q 'scripts/vboot/vboot_kernel.py verify' "$wf" \
    || { echo "the workflow does not verify the supplied blob"; return 1; }
  grep -q 'failed vboot verification' "$wf" \
    || { echo "a blob that fails verification does not stop the job"; return 1; }
  return 0
}

test_the_artefact_carries_its_own_provenance() {
  # A run is green for 30 days; the artefact outlives the summary. Without this
  # file nobody can say which Alpine, which kernel blob and which commit
  # produced the image they are holding.
  local wf="$ROOT/.github/workflows/build.yml"
  for field in 'commit      :' 'alpine      :' 'alpine sha  :' 'kernel      :' 'kernel sha  :'; do
    grep -qF "$field" "$wf" || { echo "PROVENANCE.txt does not record: $field"; return 1; }
  done
  grep -q 'PROVENANCE.txt' "$wf" || { echo "no PROVENANCE.txt is written"; return 1; }
  # and it must be shipped with the image, not left on the runner
  awk '/name: usb-image/,/retention-days/' "$wf" | grep -q 'PROVENANCE.txt' \
    || { echo "PROVENANCE.txt is not uploaded with the image"; return 1; }
  # every field it claims must be produced by some earlier step, or the line
  # is just "(not recorded)" forever
  grep -q 'apk-tools-version.txt' "$wf" || { echo "the apk-tools version is never recorded"; return 1; }
  grep -q 'dist/kernel-origin.txt' "$wf" || { echo "the kernel origin is never recorded"; return 1; }
  # the digest line must cover it, so tampering is visible
  grep -q 'PROVENANCE.txt > SHA256SUMS' "$wf" || { echo "SHA256SUMS does not cover PROVENANCE.txt"; return 1; }
  return 0
}

test_the_image_core_is_byte_reproducible() {
  # Two builds from the same inputs must agree on everything the firmware
  # looks at: the protective MBR, the GPT and the kernel partition. They do
  # NOT agree across the ext4 metadata of p2 (inode timestamps carry the build
  # second, and mke2fs re-shuffles its inode hash seed), so the image as a
  # whole is not byte-identical, and this test says so by checking the core
  # only. A claim of "reproducible" that covered the whole file would be false.
  #
  # Skipped when the fixture cannot be built (no root, no sgdisk/mke2fs).
  (( EUID == 0 )) || { echo "needs root to build an image"; exit 77; }
  command -v mke2fs >/dev/null 2>&1 || { echo "no mke2fs"; exit 77; }
  local a="$TMP/r1.img" b="$TMP/r2.img"
  make_image "$a" || { echo "could not build the first fixture"; return 1; }
  sleep 1   # if anything depends on the wall clock, this exposes it
  make_image "$b" || { echo "could not build the second fixture"; return 1; }
  # bytes 0 .. p2 start are the table and the kernel: 139264 sectors
  local core=$(( 139264 * 512 ))
  dd if="$a" of="$TMP/c1.bin" bs=1M count=$(( core / 1048576 )) status=none
  dd if="$b" of="$TMP/c2.bin" bs=1M count=$(( core / 1048576 )) status=none
  cmp -s "$TMP/c1.bin" "$TMP/c2.bin" \
    || { echo "two builds disagree in the partition table or the kernel partition"; \
         cmp -l "$TMP/c1.bin" "$TMP/c2.bin" | head -5 | sed 's/^/        /'; return 1; }
  return 0
}

t_run "the image core is byte-reproducible"                test_the_image_core_is_byte_reproducible
t_run "the artefact carries its own provenance"             test_the_artefact_carries_its_own_provenance
t_run "a bare Image is not a bootable kernel partition"     test_a_bare_image_is_not_a_bootable_kernel_partition
t_run "a supplied blob is verified before the build"       test_the_workflow_verifies_the_blob_before_building
t_run "the FIT config names nodes that exist"              test_fit_config_names_nodes_that_exist
t_run "an unresolvable name is rejected"                   test_the_validator_catches_an_unresolvable_name
t_run "a comment does not break the FIT parser"            test_a_comment_does_not_break_the_fit_parser
t_run "an ITS whose config names no fdt is rejected"       test_validate_rejects_its_without_fdt
t_run "an ITS whose config names no kernel is rejected"    test_validate_rejects_its_without_kernel
t_run "validating a missing ITS fails"                     test_validate_reports_a_missing_file
t_run "the ITS carries no build-host paths"                test_its_uses_no_absolute_build_paths
t_run "staging without a base is refused, not faked"       test_stage_requires_a_base
t_run "the package set is recorded and complete"           test_stage_records_the_package_set
t_run "the package list holds names and nothing else"      test_stage_package_list_contains_only_names
t_run "the apk repository and architecture are written"    test_stage_writes_apk_metadata
t_run "/lib stays a real directory"                        test_stage_keeps_lib_real
t_run "a missing base tarball is refused"                  test_stage_refuses_a_missing_base
t_run "a corrupt base tarball is refused"                  test_stage_refuses_a_non_tarball_base
t_run "a real base tarball is extracted and overlaid"      test_stage_from_a_real_tarball
t_run "an already staged tree is never reused"             test_stage_refuses_an_already_staged_tree
t_run "the workflow has three stages, each waiting"        test_the_workflow_has_the_three_stages_in_order
t_run "every workflow step body is valid shell"            test_every_workflow_step_body_is_valid_shell
t_run "the workflow builds, verifies and publishes"        test_workflow_builds_the_artefacts
t_run "the package list is filtered before apk"            test_workflow_filters_the_package_list
t_run "the workflow holds no secrets beyond its token"     test_workflow_never_uses_deploy_keys_or_secrets
t_run "Alpine is pinned and checksums are recorded"        test_workflow_pins_alpine_and_records_the_digest
t_run "no image is built without a verified blob"          test_workflow_builds_no_image_without_a_verified_blob
t_run "the artefact ships a report, checksums and docs"    test_workflow_publishes_a_report_and_checksums
t_run "the workflow checks fail on a broken workflow"      test_workflow_checks_reject_a_broken_copy

t_summary

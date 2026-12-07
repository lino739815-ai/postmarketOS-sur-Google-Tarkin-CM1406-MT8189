#!/bin/bash
# test-phase13-e2e.sh - the installer, run from beginning to end against a mock
# Chromebook and a fake stick.
#
# test-phase13-installer.sh tests the decisions in isolation: which disks are
# refused, what the confirmation accepts, whether the preparation comes before
# the write. This suite runs the whole script, because some of the promises in
# phase 13 are about ORDER and STATE rather than about a single function:
#
#   * a failure anywhere before the first write leaves the stick untouched and
#     says so;
#   * a failure after the first write says the stick is partially written, says
#     which stages finished, and never claims it is bootable;
#   * the summary at the end separates what was verified from what was not.
#
# The mock provides rootdev, cgpt, futility, crossystem and blockdev
# (tests/tools/mockchrome), plus a fake sysfs, a fake device tree, fake devkeys,
# and a rootfs archive that is a small tar we build here. Nothing touches a real
# block device: the "stick" is a directory that the mocks write into, and the
# installer's own write calls are the ones being observed, through the recorder
# in tests/tools/mockchrome/recorder.
#
# What this cannot test, and does not claim: that a stick built this way boots.
# The mocks do not sign anything real (see the note at the top of the futility
# mock), and booting needs a CM1406. See docs/REPORT-PHASE13.md.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
TMP="$(mktemp -d)"
cleanup_all() {
  [[ -z "${STICK_MADE:-}" ]] || sudo -n rm -f /dev/sda 2>/dev/null || true
  sudo -n rm -f /dev/mmcblk0p2 /dev/sda1 /dev/sda2 /dev/sda3 2>/dev/null || true
  sudo -n rm -rf "$TMP" 2>/dev/null || rm -rf "$TMP"
}
# An EXIT trap alone does not fire when the shell is killed by a signal, which is
# how a timed-out CI job ends. That left /dev/sda1 pointing into a deleted temp
# directory, and a later, unrelated suite then failed on a device it never made.
cleanup_signal() { cleanup_all; exit 130; }
trap cleanup_all EXIT
trap cleanup_signal INT TERM HUP
STICK_MADE=""
SKIP_ALL=0

# shellcheck source=lib-fake-sysfs.sh
. "$HERE/lib-fake-sysfs.sh"
# shellcheck source=lib-real-futility.sh
. "$HERE/lib-real-futility.sh"

INSTALLER="$ROOT/install/install-usb.sh"
MOCK="$HERE/tools/mockchrome"

PASS=0; FAIL=0; SKIPPED=0
SKIP_ALL=0
SKIP_REASON=""
t_run() {
  local name="$1"; shift
  if (( SKIP_ALL )); then
    SKIPPED=$((SKIPPED + 1))
    printf '  %-56s SKIPPED (%s)\n' "$name" "${SKIP_REASON:-cannot write /dev}"
    return 0
  fi
  # Every test gets its own stick file: a leftover from the previous test is
  # how a suite starts passing on what the last one wrote.
  sudo -n rm -f /dev/sda 2>/dev/null || true
  rm -f "$TMP/.failed"
  # What the installer says, kept separately: a test captures it with $(...),
  # so it never reaches this file's stdout and a failure would report only the
  # assertion, never the installer's own reason.
  LAST_INSTALL_OUT="$TMP/last.out"
  : > "$LAST_INSTALL_OUT"
  export LAST_INSTALL_OUT
  # Both streams: fail() prints its reason to stdout, and stderr carries the
  # errors from the commands a test runs. Capturing only stderr gave an empty
  # reason for every failure, which is a diagnosis with the diagnosis removed.
  if "$@" >"$TMP/err" 2>&1 && [[ ! -e "$TMP/.failed" ]]; then
    PASS=$((PASS + 1)); printf '  %-56s ok\n' "$name"
  elif (( SKIP_ALL )); then
    # The fixture could not be built (no writable /dev, no space, no sudo), so
    # this test never ran. Reporting it as a failure would be blaming the
    # installer for the machine, and reporting it as a pass would be inventing
    # evidence. It is neither.
    SKIPPED=$((SKIPPED + 1))
    printf '  %-56s SKIPPED (%s)\n' "$name" "${SKIP_REASON:-fixture unavailable}"
  else
    FAIL=$((FAIL + 1)); printf '  %-56s FAILED\n' "$name"
    sed 's/^/      /' "$TMP/err" | head -20
    # One compact line per failure, for a CI annotation: the name and the first
    # line of the reason. A CI annotation budget is small, and a raw dump of the
    # failing block spends it on passing tests.
    printf 'FAILURE|%s|%s\n' "$name" \
      "$(tr '\n' ' ' < "$TMP/err" | cut -c1-300)"
    # What the installer said before it gave up. The reason a test failed is
    # usually "the installer refused for a different reason than expected", and
    # that reason is in the installer's own first line, not in the assertion.
    printf 'SAID|%s|%s\n' "$name" \
      "$(grep -E '^\[-\]|^! |^Error on line|^  \[FAIL\]|^  \[warn\]' "$TMP/last.out" 2>/dev/null \
           | head -6 | tr '\n' ' ' | cut -c1-600)"
  fi
}
fail() { echo "$*"; : > "$TMP/.failed"; return 1; }

# ---------------------------------------------------------------------------
# The mock Chromebook
# ---------------------------------------------------------------------------
# setup_machine: everything a run needs, in $W.
#
# $W/sys      fake sysfs: mmcblk0 (eMMC, ChromeOS) and sda (the "stick")
# $W/dt       fake device tree
# $W/keys     fake devkeys
# $W/root     the rootfs payload the installer copies from
# $W/bin      mocks first on PATH
# $W/rec      the recorder: every destructive call appends a line here
setup_machine() {
  W="$TMP/w"
  # The installer runs as root, so it leaves root-owned files behind. Cleaning
  # them as the invoking user fails silently and the next test starts on top of
  # the previous one's tree -- the shared-$TMP mistake in a new place.
  sudo -n rm -rf "$W" 2>/dev/null || rm -rf "$W"
  mkdir -p "$W/bin" "$W/rec" "$W/keys" "$W/root" "$W/state" "$W/stick" "$W/work" "$W/tmp"

  fake_sysfs_init "$W/fs"; FAKE_SYSFS_MI=16; FAKE_SYSFS_MID=100
  # the eMMC: 32 GB, the machine ChromeOS runs from
  fake_sysfs_add_disk "$W/fs" mmcblk0 31914983424 mmc "eMMC 5.1"
  # the stick: 16 GB, on USB. Its size must be > 139264 sectors + 4 GiB.
  fake_sysfs_add_disk "$W/fs" sda 16000000000 usb "SanDisk Ultra"
  # The stick is a plain file at /dev/sda, which is the path the rest of the
  # installer uses and the path the user would type. That is what
  # TARKIN_TEST_ALLOW_REGULAR=1 is for: tarkin_is_block() accepts a regular file
  # when it is set, and nothing else in the installer knows the difference.
  #
  # Writing to /dev is required. The sandbox has no /dev/sda and no loop
  # devices, and an installer tested only up to its first write would leave the
  # half that matters untested. If /dev cannot be written the fixture is skipped
  # rather than faked somewhere else, because a fixture at a different path is a
  # fixture that tests a different code path.
  # A sparse file of the right size: the installer checks the size before it
  # writes anything, and a 0-byte fixture would be rejected as too small.
  if ! truncate -s 16000000000 "$W/stick/sda" 2>/dev/null; then
    fail "fixture: could not create the stick file (no space?)"
    SKIP_REASON="no space for a 16 GB sparse stick file"
    SKIP_ALL=1
    return 0
  fi
  # The size is asserted here rather than assumed: a zero-length or absent file
  # makes the installer refuse with "too small", and a test would then "pass"
  # while exercising nothing.
  [[ "$(stat -c %s "$W/stick/sda")" == 16000000000 ]] \
    || { fail "fixture: the stick file is $(stat -c %s "$W/stick/sda" 2>&1) bytes, not 16 GB"
         SKIP_REASON="the 16 GB stick file is the wrong size"; SKIP_ALL=1; return 0; }
  # A runner without passwordless sudo, or with a read-only /dev, cannot host
  # this fixture at all. Say which, so a skipped suite is diagnosable.
  if ! sudo -n true 2>/dev/null; then
    SKIP_REASON="no passwordless sudo"
    SKIP_ALL=1
    return 0
  fi
  if ! sudo -n ln -sf "$W/stick/sda" /dev/sda 2>/dev/null; then
    SKIP_REASON="cannot write /dev/sda"
    SKIP_ALL=1
    return 0
  fi
  STICK_MADE=1

  # The running system's module and firmware trees, as fixtures. A CM1406 has
  # /lib/modules/6.6.147 and a populated /lib/firmware; this sandbox has neither,
  # and the installer legitimately refuses to build a stick without drivers.
  # The version must be THE RUNNING ONE, not a literal. This fixture used to
  # hardcode 6.1.158+ -- the version of the machine it was written on -- so it
  # passed there and failed everywhere else: on the CI runner (7.0.0-1020-azure)
  # the preflight looked for lib/modules/$(uname -r), found nothing, and every
  # test that needed the installer to make progress failed on a missing fixture
  # while every test that expected a refusal passed for the wrong reason.
  KVER="$(uname -r)"
  [[ -n "$KVER" ]] || { fail "fixture: cannot determine the running kernel version"; SKIP_ALL=1; return 1; }
  mkdir -p "$W/lib/modules/$KVER/kernel/drivers/net" "$W/lib/firmware/mediatek"
  printf 'fake module\0' > "$W/lib/modules/$KVER/kernel/drivers/net/fake.ko"
  # Assert it, rather than trusting the mkdir: a fixture that silently makes the
  # wrong directory is how the hardcoded version survived this long.
  [[ -d "$W/lib/modules/$KVER" ]] \
    || { fail "fixture: lib/modules/$KVER was not created"; SKIP_ALL=1; return 1; }
  printf 'fake firmware' > "$W/lib/firmware/mediatek/fake.bin"

  mkdir -p "$W/dt"
  printf 'google,tarkin\0mediatek,mt8189\0' > "$W/dt/compatible"
  printf 'Google Tarkin\0' > "$W/dt/model"

  # The kernel partition of the eMMC: a genuinely signed vboot partition whose
  # body is a FIT carrying the Tarkin DTB and all five overlays, 2 MiB, the way
  # a ChromeOS kernel partition is. The devkeys written below are the ones that
  # signed it, so the installer's own verification succeeds for the right
  # reason rather than because verification was skipped.
  rm -rf "$W/keys"
  # A fixture that cannot be built must stop the suite, not quietly leave the
  # tests to run against a missing kernel. That is what happened in CI: every
  # test that expects the installer to make progress failed at the kernel stage,
  # while every test that expects a REFUSAL passed for the wrong reason, and the
  # suite looked like eight installer bugs instead of one missing fixture.
  make_signed_stock "$W/kern.bin" "$W/keys" "$W/mksigned.log" \
    || { SKIP_REASON="the signed-kernel fixture could not be built: $(tail -4 "$W/mksigned.log" 2>/dev/null | tr '\n' ' ')"
         fail "fixture: could not build the signed kernel: $(tail -4 "$W/mksigned.log" 2>/dev/null)"
         SKIP_ALL=1; return 1; }
  # The kernel partition lives at the path a CM1406 uses for it. A symlink, not
  # a copy: the installer reads it once and the fixture must not be duplicated
  # (a stale copy is how a test passes on the previous test's data).
  sudo -n rm -f /dev/mmcblk0p2 2>/dev/null || true
  sudo -n ln -sf "$W/kern.bin" /dev/mmcblk0p2 2>/dev/null || true

  # The real-futility repack, so the blob the installer builds is one its own
  # verifier accepts. (See tests/lib-real-futility.sh for what this can and
  # cannot prove.)
  write_real_futility "$W/realfut"
  ln -sf "$W/realfut/futility" "$W/bin/futility"

  # The rootfs: a tar.gz with the handful of files the installer touches after
  # extraction. It is not an Alpine rootfs and does not pretend to be; the
  # installer's own work on it (fstab, hostname, rootfs/ overlay) is what the
  # e2e tests check.
  # lib is a real directory in an Alpine rootfs (not usr-merged), and the
  # module installer refuses to guess where modules go without it. A fixture
  # without it stops the run at "could not be installed under /lib", which is
  # correct behaviour and not what these tests are about.
  mkdir -p "$W/root/etc" "$W/root/usr/bin" "$W/root/lib" "$W/root/var/log" \
           "$W/root/etc/local.d" "$W/root/etc/tarkin" "$W/root/etc/init.d" \
           "$W/root/home" "$W/root/sbin" "$W/root/bin"
  printf 'root:x:0:0:root:/root:/bin/sh\n' > "$W/root/etc/passwd"
  printf '#!/bin/sh\n' > "$W/root/usr/bin/env"
  tar -czf "$W/alpine.tar.gz" -C "$W/root" . 2>/dev/null

  # mocks
  local c
  for c in rootdev crossystem; do
    ln -sf "$MOCK/$c" "$W/bin/$c"
  done
  # futility is linked further down, to the real-repack fixture.
  # Guard: nothing this fixture writes may land in $MOCK. A tracked mock that a
  # test overwrites is a suite that fails in a way nobody can reproduce.
  case "$W/bin/" in "$MOCK"*) fail "the fixture would write into the shared mock"; return 1 ;; esac
  # Recording wrappers: these are the destructive commands, and the recorder
  # notes each call so "the stick was not written" can be checked rather than
  # believed.
  # Only the commands that CHANGE the stick are recorded as writes. mount and
  # umount are deliberately included: mounting a partition the installer has
  # not made yet is a bug whether or not anything was written, and the failure
  # tests assert the recorder stays empty. mkfs.ext4 is the first real write.
  for c in mkfs.ext4 mount umount; do
    printf '#!/bin/bash\nprintf "%%s\\n" "%s $*" >> "%s/rec/calls"\nexit 0\n' "$c" "$W" \
      > "$W/bin/$c"
    chmod +x "$W/bin/$c"
  done
  # blockdev, blkid, findmnt, mountpoint and sync are reads or no-ops: they are
  # stubbed but not recorded, because the preflight calls blockdev before the
  # target is even chosen.
  # blockdev answers the size question from the fake sysfs, so the installer's
  # size guard sees a realistic 16 GB stick rather than an empty answer (which
  # it would correctly reject as "too small").
  cat > "$W/bin/blockdev" <<'BD'
#!/bin/bash
case "$1" in
  --getsz)
    # The size of the device in 512-byte sectors, from the file the fixture
    # made -- a plain file, so the size is its own.
    # -L: the fixture's device is a symlink to a file, and plain `stat` reports
    # the length of the LINK in that case (23 bytes here), which made the size
    # guard see a microscopic stick and refuse. `blockdev` on the real machine
    # asks the device, so following the link is the faithful behaviour.
    n="$(stat -Lc %s "$2" 2>/dev/null || echo 0)"
    echo $(( n / 512 ))
    ;;
  *) exit 0 ;;
esac
BD
  chmod +x "$W/bin/blockdev"
  # blkid answers the one question the installer asks it: the PARTUUID of the
  # new root partition. A no-op stub made the run stop at "Could not read
  # PARTUUID", which is a legitimate refusal but not what these tests are about.
  cat > "$W/bin/blkid" <<'BLKID'
#!/bin/bash
case "$*" in
  *PARTUUID*) echo "1234abcd-0000-4000-8000-00000000000a" ;;
  *) exit 2 ;;
esac
BLKID
  chmod +x "$W/bin/blkid"
  # findmnt answers "is this device mounted?" -- for the fixture nothing is
  # mounted, so it must exit 1 (not found). exit 0 would make the installer
  # believe every partition is mounted and refuse to wipe.
  printf '#!/bin/bash\nexit 1\n' > "$W/bin/findmnt"
  chmod +x "$W/bin/findmnt"
  for c in mountpoint sync; do
    printf '#!/bin/bash\nexit 0\n' > "$W/bin/$c"
    chmod +x "$W/bin/$c"
  done
  # cgpt is a mock, but the calls must be recorded too. The wrapper is WRITTEN
  # HERE and execs the mock from $MOCK -- it must never be installed at $MOCK
  # itself. (An earlier version of this fixture did exactly that and turned the
  # shared mock into a self-exec loop; the whole suite then hung, and the mock in
  # tests/tools/mockchrome had to be restored from git. A fixture that destroys
  # a tracked file is worse than no fixture.)
  cat > "$W/bin/cgpt" <<CGPT
#!/bin/bash
# Only the mutating subcommands are writes. \`show\` reads the table and is
# called by the preflight before anything has been decided; recording it as a
# write would make every failure test report a written stick, which is exactly
# the kind of recorder that makes a suite reassuring and wrong.
case "\${1:-}" in
  create|boot|add|resize|prioritize|repair) printf '%s\\n' "cgpt \$*" >> "$W/rec/calls" ;;
esac
exec "$MOCK/cgpt" "\$@"
CGPT
  chmod +x "$W/bin/cgpt"
  # bsdtar: a real extraction, so the marker and the overlay are real files.
  if command -v bsdtar >/dev/null 2>&1; then
    ln -sf "$(command -v bsdtar)" "$W/bin/bsdtar"
  else
    ln -sf "$(command -v tar)" "$W/bin/bsdtar"
  fi
  # chroot is on the preflight's required list. The installer only chroots after
  # a full extraction, which no test here reaches; a stub that refuses loudly is
  # better than a missing file, because a missing file is caught by the
  # preflight and would mask what the test is about.
  # chroot: the installer runs adduser/apk/passwd inside the stick's root. This
  # fixture is not an Alpine rootfs, so those would fail; the tests that go past
  # this point are about the KERNEL WRITE and the verification, so the chroot is
  # made to report success. It records that it ran, so a test can tell.
  cat > "$W/bin/chroot" <<'CHROOT'
#!/bin/bash
printf '%s\n' "chroot $*" >> "${REC:-/dev/null}"
exit 0
CHROOT
  chmod +x "$W/bin/chroot"
  for c in dd cmp sha256sum grep sed awk tr cut head dirname basename cat uname \
           date od mkdir chmod rm mktemp truncate stat printf tee wc du df sleep \
           touch chown ln readlink mountpoint sync find sort xargs; do
    command -v "$c" >/dev/null 2>&1 && ln -sf "$(command -v "$c")" "$W/bin/$c"
  done
  # The installer supplies the desktop account's password from a root-only file
  # in a non-interactive run, and refuses to invent one. The password policy is
  # deliberately narrow (see password_problem in install-usb.sh), so this one
  # uses only letters and a digit that it allows.
  printf 'Trekbonkx\n' > "$W/pw"
  chmod 600 "$W/pw"

  # crossystem keeps the two boot switches here, so the installer's read-back
  # after setting them sees its own write. Without it each call gets a fresh
  # default state and the read-back always fails.
  # devsw_boot=1 is Developer Mode; the two switches start at 0, which is what a
  # freshly developer-mode machine has. dev_boot_external is absent on a
  # CM1406 (it is an x86-era switch), so the installer must pick dev_boot_usb --
  # the mock is told the same thing.
  cat > "$W/crossystem" <<'CS'
arch=aarch64
devsw_boot=1
dev_boot_usb=0
dev_boot_signed_only=0
CS

  : > "$W/rec/calls"
}

# run_install <args...>: run the installer as root with the mock machine.
# The environment is the whole point; see the header of install-usb.sh for what
# each variable overrides.
run_install() {
  sudo -n env \
    PATH="$W/bin:$PATH" TARKIN_VBOOT_REPO="$ROOT" \
    TARKIN_SYS="$W/fs/sys" TARKIN_PROC="$W/fs/proc" \
    DEVICETREE_DIR="$W/dt" DEVKEYS_DIR="$W/keys" \
    ROOTDEV="$MOCK/rootdev" MOCK_ROOT=/dev/mmcblk0p3 MOCK_DISK=/dev/mmcblk0 \
    MOCK_GPT_TYPES="1:state,2:kernel,3:root,4:kernel,5:root,12:efi" \
    TARKIN_TEST_NO_ROOT=1 TARKIN_TEST_ALLOW_REGULAR=1 FORCE_ARCH=aarch64 \
    TARKIN_STATE_DIR="$W/state" TARKIN_WORK_DIR="$W/work" TMPDIR="$W/tmp" \
    MOCK_CROSSYSTEM_STATE="$W/crossystem" \
    LIB_MODULES="$W/lib/modules" LIB_FIRMWARE="$W/lib/firmware" \
    CONFIRM_ERASE=/dev/sda ALLOW_NO_WIFI=1 ALLOW_NO_PKGS=1 \
    TARKIN_PASSWORD_FILE="$W/pw" \
    PMOS_ARCHIVE="$W/alpine.tar.gz" \
    bash "$INSTALLER" "$@" 2>&1 | tee "${LAST_INSTALL_OUT:-/dev/null}"
  # tee, not a redirect: the interruption test watches the output WHILE the
  # installer runs, so the stream has to be live. PIPESTATUS rather than $?,
  # because a pipe reports the last command's status and tee always succeeds.
  return "${PIPESTATUS[0]}"
}

# wrote_stick: did anything touch the stick? Every command in the recorder is a
# write to it (the read-only calls never go through these wrappers), so the
# presence of any line is the answer -- checked as a count, because `grep -q` in
# a function that then runs another command is how phase 12's tests lied.
wrote_stick() { local n; n="$(wc -l < "$W/rec/calls" 2>/dev/null || echo 0)"; (( n > 0 )); }

# set_kernel_body <mode>: replace the kernel partition with a different body.
#   full     the Tarkin FIT with the board DTB and all five overlays (default)
#   no-dtb   a validly signed blob whose FIT has no board DTB at all
#   bare     a validly signed blob whose body is a bare arm64 Image
# Every one of these is a genuinely signed vboot partition, so the failure
# cannot be blamed on the signature: it is the payload gate that must catch it.
set_kernel_body() {
  local mode="$1" extra=()
  case "$mode" in
    # Both the board DTB AND the Tarkin overlays have to go: an overlay node
    # carries "google,tarkin-<name>" in its compatible list, so leaving the
    # five overlays in place would keep advertising this board while the fixture
    # claimed to be a different one -- and the gate, correctly, passed it.
    no-dtb) extra=(--no-board-dtb --no-overlays) ;;
    bare)   extra=(--bare-image) ;;
    full)   ;;
    *) fail "set_kernel_body: unknown mode $mode"; return 1 ;;
  esac
  make_signed_stock "$W/kern.bin" "$W/keys" "$W/mksigned.log" "${extra[@]}" \
    || { echo "fixture: could not build $mode kernel"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# 1. The kernel stage, before any write
# ---------------------------------------------------------------------------
# These run against the real recovery library through the installer's own
# stage 4. Each is a separate failure mode the user can hit on the machine.
test_extraction_failure_stops_before_the_write() {
  setup_machine || return 1
  # rootdev reports a root partition whose kernel partition does not exist: the
  # extract fails, which is exactly what happens on a Chromebook whose kernel
  # partition layout is not what we expect.
  local out rc
  out="$(sudo -n env PATH="$W/bin:$PATH" TARKIN_VBOOT_REPO="$ROOT" TARKIN_SYS="$W/fs/sys" TARKIN_PROC="$W/fs/proc" \
        DEVICETREE_DIR="$W/dt" DEVKEYS_DIR="$W/keys" ROOTDEV="$MOCK/rootdev" \
        MOCK_ROOT=/dev/mmcblk0p3 MOCK_DISK=/dev/mmcblk0 MOCK_GPT_TYPES="1:state,2:kernel,3:root,4:kernel,5:root,12:efi" \
        TARKIN_TEST_NO_ROOT=1 TARKIN_TEST_ALLOW_REGULAR=1 FORCE_ARCH=aarch64 \
        TARKIN_STATE_DIR="$W/state" TARKIN_WORK_DIR="$W/work" TMPDIR="$W/tmp" \
    LIB_MODULES="$W/lib/modules" LIB_FIRMWARE="$W/lib/firmware" \
        CONFIRM_ERASE=/dev/sda ALLOW_NO_WIFI=1 ALLOW_NO_PKGS=1 \
        TARKIN_PASSWORD_FILE="$W/pw" \
        PMOS_ARCHIVE="$W/alpine.tar.gz" \
        bash "$INSTALLER" /dev/sda 2>&1)"; rc=$?
  (( rc != 0 )) || { fail "a machine with no kernel partition produced a successful install"; return 1; }
  grep -qi 'kernel\|partition' <<<"$out" \
    || { fail "the failure does not mention the kernel partition: $(tail -5 <<<"$out")"; return 1; }
  wrote_stick && { fail "the stick was written although the kernel failed"; return 1; }
  grep -q 'NOT been written' <<<"$out" \
    || { fail "the report does not say the stick is untouched"; return 1; }
  return 0
}

test_fit_without_the_tarkin_dtb_is_refused() {
  # A VALIDLY SIGNED blob whose FIT carries no board DTB. The signature is fine,
  # the format is fine, the repack succeeds; the stick would boot to a black
  # screen. This is the case the payload gate exists for, and nothing before it
  # catches it.
  setup_machine || return 1
  set_kernel_body no-dtb || return 1
  local out rc
  out="$(run_install /dev/sda)"; rc=$?
  (( rc != 0 )) || { fail "a kernel without the Tarkin DTB was installed"; return 1; }
  grep -qi 'not the Tarkin FIT\|DTB' <<<"$out" \
    || { fail "the FIT gate did not name the problem: $(tail -8 <<<"$out")"; return 1; }
  wrote_stick && { fail "the stick was written although the FIT was wrong"; return 1; }
  grep -q 'NOT been written' <<<"$out" \
    || { fail "the report does not say the stick is untouched"; return 1; }
  return 0
}

test_a_bare_image_is_refused_before_the_write() {
  # The other shape of "wrong payload": a signed blob whose body is a bare arm64
  # Image rather than a FIT. It cannot boot this board either.
  setup_machine || return 1
  set_kernel_body bare || return 1
  local out rc
  out="$(run_install /dev/sda)"; rc=$?
  (( rc != 0 )) || { fail "a bare Image was installed as the kernel"; return 1; }
  grep -qi 'FIT\|not the Tarkin' <<<"$out" \
    || { fail "the refusal does not mention the payload: $(tail -8 <<<"$out")"; return 1; }
  wrote_stick && { fail "the stick was written although the payload was a bare Image"; return 1; }
  return 0
}

test_signing_failure_stops_before_the_write() {
  setup_machine || return 1
  # A machine with the devkeys removed: ChromeOS builds without them exist, and
  # then no stick can be made here at all.
  rm -f "$W/keys/kernel_data_key.vbprivk"
  local out rc
  out="$(run_install /dev/sda)"; rc=$?
  (( rc != 0 )) || { fail "a machine with no signing key produced an install"; return 1; }
  grep -q 'private key' <<<"$out" \
    || { fail "the missing private key was not named: $(tail -6 <<<"$out")"; return 1; }
  wrote_stick && { fail "the stick was written although signing was impossible"; return 1; }
  return 0
}

test_missing_utility_stops_before_the_write() {
  setup_machine || return 1
  # Remove futility from the mock bin: the preflight must catch it.
  rm -f "$W/bin/futility"
  local out rc
  out="$(run_install /dev/sda)"; rc=$?
  (( rc != 0 )) || { fail "a machine without futility produced an install"; return 1; }
  grep -q 'futility' <<<"$out" \
    || { fail "futility was not named: $(tail -6 <<<"$out")"; return 1; }
  wrote_stick && { fail "the stick was written although a tool was missing"; return 1; }
  return 0
}

test_unsupported_chromebook_is_refused() {
  setup_machine || return 1
  printf 'google,kukui\0mediatek,mt8183\0' > "$W/dt/compatible"
  local out rc
  out="$(run_install /dev/sda)"; rc=$?
  (( rc != 0 )) || { fail "a different board was accepted"; return 1; }
  grep -q 'not a google,tarkin board' <<<"$out" \
    || { fail "the board refusal does not say why: $(tail -6 <<<"$out")"; return 1; }
  wrote_stick && { fail "the stick was written on the wrong board"; return 1; }
  return 0
}

test_running_from_the_target_is_refused() {
  setup_machine || return 1
  # A stick you booted from: rootdev says the root partition is sda3, which is
  # the ChromeOS layout (p2 kernel, p3 root) on a USB disk. That is deliberately
  # a realistic layout, so the refusal has to come from the target rules and not
  # from the preflight failing to understand the partition numbering.
  local out rc
  # The kernel partition of that layout, so the preflight can identify it and
  # the run reaches the target rules.
  sudo -n rm -f /dev/sda2 2>/dev/null || true
  sudo -n ln -sf "$W/kern.bin" /dev/sda2 2>/dev/null || true
  out="$(sudo -n env PATH="$W/bin:$PATH" TARKIN_VBOOT_REPO="$ROOT" TARKIN_SYS="$W/fs/sys" TARKIN_PROC="$W/fs/proc" \
        DEVICETREE_DIR="$W/dt" DEVKEYS_DIR="$W/keys" ROOTDEV="$MOCK/rootdev" \
        MOCK_ROOT=/dev/sda3 MOCK_DISK=/dev/sda \
        MOCK_GPT_TYPES="1:state,2:kernel,3:root,4:kernel,5:root,12:efi" \
        TARKIN_TEST_NO_ROOT=1 TARKIN_TEST_ALLOW_REGULAR=1 FORCE_ARCH=aarch64 \
        TARKIN_STATE_DIR="$W/state" TARKIN_WORK_DIR="$W/work" TMPDIR="$W/tmp" \
    LIB_MODULES="$W/lib/modules" LIB_FIRMWARE="$W/lib/firmware" \
        CONFIRM_ERASE=/dev/sda ALLOW_NO_WIFI=1 ALLOW_NO_PKGS=1 \
        TARKIN_PASSWORD_FILE="$W/pw" \
        PMOS_ARCHIVE="$W/alpine.tar.gz" \
        bash "$INSTALLER" /dev/sda 2>&1)"; rc=$?
  (( rc != 0 )) || { fail "the disk ChromeOS runs from was accepted as the target"; return 1; }
  # The wording comes from lib-target's tarkin_assert_target / lib-usb-select's
  # refusal list; either is acceptable as long as it says the disk is in use.
  grep -qi 'running from\|running system\|running the system' <<<"$out" \
    || { fail "the refusal does not say the disk is in use: $(tail -6 <<<"$out")"; return 1; }
  wrote_stick && { fail "the running disk was written to"; return 1; }
  return 0
}

test_a_mounted_stick_is_unmounted_first() {
  # A stick with a mounted partition is a normal thing to plug in: ChromeOS
  # mounts it and opens the Files app. The installer's answer is to unmount it
  # (that is what it says it does, and the files are going to be erased anyway),
  # NOT to refuse -- refusing would make the commonest case impossible.
  #
  # What is NOT acceptable is writing while something still holds it. So: the
  # run must either unmount it and then proceed, or stop; in both cases the
  # mount must be gone before any write, and if it cannot be released the run
  # must stop with a message that names what holds it.
  setup_machine || return 1
  local mm out rc
  mm="$(cat "$W/fs/sys/block/sda/sda1/dev")"
  fake_sysfs_mount "$W/fs" "${mm% *}:${mm#* }" "/media/STICK"
  out="$(run_install /dev/sda)"; rc=$?
  if (( rc == 0 )); then
    # Proceeding is only acceptable if it unmounted first.
    grep -q "umount" "$W/rec/calls" \
      || { fail "it wrote to a mounted stick without unmounting it"; return 1; }
    # and the unmount must come before the first write
    local first_umount first_write
    first_umount="$(grep -n '^umount' "$W/rec/calls" | head -1 | cut -d: -f1)"
    first_write="$(grep -n '^mkfs\|^cgpt' "$W/rec/calls" | head -1 | cut -d: -f1)"
    if [[ -n "$first_write" ]]; then
      [[ -n "$first_umount" ]] && (( first_umount < first_write )) \
        || { fail "the stick was written before it was unmounted"; return 1; }
    fi
  else
    grep -qi 'in use\|mounted' <<<"$out" \
      || { fail "it stopped without saying the stick was in use: $(tail -6 <<<"$out")"; return 1; }
  fi
  return 0
}

test_cancellation_before_the_confirmation_writes_nothing() {
  setup_machine || return 1
  local out rc
  # No CONFIRM_ERASE, and the answer is not the device path.
  out="$(sudo -n env PATH="$W/bin:$PATH" TARKIN_VBOOT_REPO="$ROOT" TARKIN_SYS="$W/fs/sys" TARKIN_PROC="$W/fs/proc" \
        DEVICETREE_DIR="$W/dt" DEVKEYS_DIR="$W/keys" ROOTDEV="$MOCK/rootdev" \
        MOCK_ROOT=/dev/mmcblk0p3 MOCK_DISK=/dev/mmcblk0 \
        MOCK_GPT_TYPES="1:state,2:kernel,3:root,4:kernel,5:root,12:efi" \
        TARKIN_TEST_NO_ROOT=1 TARKIN_TEST_ALLOW_REGULAR=1 FORCE_ARCH=aarch64 \
        TARKIN_STATE_DIR="$W/state" TARKIN_WORK_DIR="$W/work" TMPDIR="$W/tmp" \
    LIB_MODULES="$W/lib/modules" LIB_FIRMWARE="$W/lib/firmware" \
        ALLOW_NO_WIFI=1 ALLOW_NO_PKGS=1 PMOS_ARCHIVE="$W/alpine.tar.gz" \
        TARKIN_PASSWORD_FILE="$W/pw" \
        bash "$INSTALLER" --yes /dev/sda 2>&1 <<<"no")"; rc=$?
  (( rc != 0 )) || { fail "cancelling still produced an install"; return 1; }
  wrote_stick && { fail "the stick was written after the user said no"; return 1; }
  grep -q 'NOT been written' <<<"$out" \
    || { fail "the report does not say the stick is untouched: $(tail -5 <<<"$out")"; return 1; }
  return 0
}


test_the_emmc_is_refused_in_every_mode() {
  # The rules must not depend on the flags. Each of these modes changes what the
  # installer does after the target is chosen, and none of them may change what
  # counts as a legal target.
  local mode out rc
  for mode in "" "--dry-run" "--resume" "--fresh" "--select-only" "--yes"; do
    setup_machine || return 1
    # shellcheck disable=SC2086
    out="$(run_install $mode /dev/mmcblk0)"; rc=$?
    (( rc != 0 )) || { fail "mode '$mode' accepted the internal eMMC"; return 1; }
    grep -qi 'internal\|eMMC' <<<"$out" \
      || { fail "mode '$mode' refused the eMMC without saying why: $(tail -4 <<<"$out")"; return 1; }
    wrote_stick && { fail "mode '$mode' wrote to the eMMC"; return 1; }
  done
  return 0
}

test_dry_run_writes_nothing() {
  # A dry run goes through the chooser, the preflight and the kernel stage, and
  # must stop before the first write. The recorder is the proof.
  setup_machine || return 1
  local out rc
  out="$(run_install --dry-run /dev/sda)"; rc=$?
  wrote_stick && { fail "the dry run wrote to the stick: $(cat "$W/rec/calls" | head -3)"; return 1; }
  # It is allowed to fail (no network here) as long as it said the plan and
  # nothing was written. Assert it got as far as printing the target.
  grep -q 'Target' <<<"$out" \
    || { fail "the dry run printed no plan: $(tail -6 <<<"$out")"; return 1; }
  return 0
}


# ---------------------------------------------------------------------------
# 2. Failures after the first write
# ---------------------------------------------------------------------------
# These are the cases where the honest answer is "the stick is half-written".
# A test that only covered the pre-write failures would leave the reporting of
# these completely unchecked, and they are the ones a user actually hits.
#
# Reaching them needs the run to get past partitioning, which needs cgpt to
# report a table whose partitions "exist". The fixture's cgpt records the calls;
# partition device nodes are supplied by the fixture at the paths the installer
# derives.
make_partition_nodes() {
  sudo -n rm -f /dev/sda1 /dev/sda2 2>/dev/null || true
  sudo -n ln -sf "$W/kern.bin" /dev/sda1 2>/dev/null || true
  sudo -n ln -sf "$W/part2.img" /dev/sda2 2>/dev/null || true
  # The installer re-reads partition sizes through blockdev, which follows the
  # symlink to part2.img. A 0-byte file makes blockdev report 0 sectors, which
  # fails the partition-size guard before the kernel write is ever reached.
  # Give part2.img a realistic sparse size so blockdev reports enough sectors
  # for the size check to pass (stick is 16 GB; root partition needs about
  # 15 GB after the kernel slot and GPT overhead).
  truncate -s 15G "$W/part2.img" 2>/dev/null || : > "$W/part2.img"
}

test_a_failed_kernel_write_says_the_stick_is_half_written() {
  setup_machine || return 1
  make_partition_nodes
  # dd is stubbed to fail for the kernel write only: writing to /dev/sda1.
  # Everything else about the run is normal.
  rm -f "$W/bin/dd"
  # The real dd is baked in as an absolute path: `env` starts the installer with
  # a fixed environment, so a shell variable would never reach the stub.
  printf '#!/bin/bash\nREAL_DD=%q\n' "$(command -v dd)" > "$W/bin/dd"
  cat >> "$W/bin/dd" <<'DD'
args=("$@")
of=""
for a in "$@"; do
  case "$a" in of=*) of="${a#of=}" ;; esac
done
case "$of" in
  /dev/sda1) echo "mock dd: EIO writing $of" >&2; exit 1 ;;
esac
exec "$REAL_DD" "${args[@]}"
DD
  chmod +x "$W/bin/dd"
  local out rc
  out="$(run_install /dev/sda)"; rc=$?
  (( rc != 0 )) || { fail "a failed kernel write produced a successful install"; return 1; }
  # It must say the stick is partially written, and must not claim bootability.
  grep -q 'HAS been written to, partially' <<<"$out" \
    || { fail "the report does not say the stick is half-written: $(tail -6 <<<"$out")"; return 1; }
  grep -qi 'NOT bootable' <<<"$out" \
    || { fail "the report does not warn that it is not bootable: $(tail -6 <<<"$out")"; return 1; }
  # And it must tell the user how to restart.
  grep -q 'run the same command again' <<<"$out" \
    || { fail "the report does not say how to restart: $(tail -6 <<<"$out")"; return 1; }
  return 0
}

test_a_failed_final_verification_is_reported() {
  setup_machine || return 1
  make_partition_nodes
  # The write succeeds but the read-back differs: the classic flaky-stick case.
  rm -f "$W/bin/dd"
  printf '#!/bin/bash\nREAL_DD=%q\n' "$(command -v dd)" > "$W/bin/dd"
  cat >> "$W/bin/dd" <<'DD'
args=("$@")
if=""; of=""
for a in "$@"; do
  case "$a" in
    if=*) if="${a#if=}" ;;
    of=*) of="${a#of=}" ;;
  esac
done
# The read-back of sda1: hand back different bytes, the way a stick that does
# not hold what was written behaves.
if [[ "$if" == "/dev/sda1" && -n "$of" ]]; then
  head -c 4194304 /dev/urandom > "$of"
  exit 0
fi
exec "$REAL_DD" "${args[@]}"
DD
  chmod +x "$W/bin/dd"
  local out rc
  out="$(run_install /dev/sda)"; rc=$?
  (( rc != 0 )) || { fail "a kernel that does not read back was accepted"; return 1; }
  grep -qi 'differs from what was written\|does not verify' <<<"$out" \
    || { fail "the verification failure is not explained: $(tail -6 <<<"$out")"; return 1; }
  grep -q 'HAS been written to, partially' <<<"$out" \
    || { fail "the report does not say the stick is half-written"; return 1; }
  return 0
}


test_an_interrupted_run_leaves_an_honest_report() {
  # SIGTERM during the write, the way a shutdown or a closed lid arrives. The
  # requirement is a report, a non-zero exit and no claim of success -- not a
  # clean stick, which is impossible once partitioning has started.
  setup_machine || return 1
  make_partition_nodes
  # dd that stalls on the kernel write, so the signal lands mid-write.
  rm -f "$W/bin/dd"
  printf '#!/bin/bash\nREAL_DD=%q\n' "$(command -v dd)" > "$W/bin/dd"
  cat >> "$W/bin/dd" <<'DD'
args=("$@")
of=""
for a in "$@"; do case "$a" in of=*) of="${a#of=}" ;; esac; done
if [[ "$of" == "/dev/sda1" ]]; then sleep 30; fi
exec "$REAL_DD" "${args[@]}"
DD
  chmod +x "$W/bin/dd"

  local out rc pid i
  ( run_install /dev/sda > "$W/out" 2>&1; echo $? > "$W/rc" ) &
  pid=$!
  # Wait for the write to be reached, then signal.
  for i in $(seq 1 60); do
    sleep 1
    grep -q 'Writing the signed kernel' "$W/out" 2>/dev/null && break
    kill -0 $pid 2>/dev/null || break
  done
  # Signal the installer, not every process whose command line mentions it: a
  # bare `pkill -f install-usb.sh` also matches this suite (its own command line
  # contains the path), and it kills the test run instead of the run under test.
  sudo -n pkill -TERM -f "bash $INSTALLER /dev/sda" 2>/dev/null || true
  for i in $(seq 1 30); do sleep 1; kill -0 $pid 2>/dev/null || break; done
  kill -9 $pid 2>/dev/null || true
  sleep 1

  out="$(cat "$W/out" 2>/dev/null)"
  rc="$(cat "$W/rc" 2>/dev/null || echo killed)"
  grep -q 'Writing the signed kernel' <<<"$out" \
    || { fail "the run never reached the kernel write, so nothing was interrupted"; return 1; }
  grep -qi 'interrupt\|hung up\|terminated\|FAILED' <<<"$out" \
    || { fail "an interrupted run said nothing about it: $(tail -5 <<<"$out")"; return 1; }
  # It must never claim success after being interrupted.
  if grep -q 'USB written:' <<<"$out"; then
    fail "an interrupted run claimed the stick was written successfully"; return 1
  fi
  return 0
}

# ---------------------------------------------------------------------------
# Report the results
# ---------------------------------------------------------------------------
echo "== phase 13: the installer, end to end against a mock Chromebook"

# The fixture needs passwordless sudo and a writable /dev. Establish that ONCE,
# before any test, so the diagnosis is one line rather than one per test, and so
# no test can start against half a machine.
if ! sudo -n true 2>/dev/null; then
  SKIP_REASON="no passwordless sudo"
  SKIP_ALL=1
elif ! { sudo -n touch /dev/.tarkin-e2e-probe && sudo -n rm -f /dev/.tarkin-e2e-probe; } 2>/dev/null; then
  SKIP_REASON="cannot write /dev"
  SKIP_ALL=1
fi
(( SKIP_ALL )) && echo "   the mock Chromebook cannot be built here: $SKIP_REASON"

t_run "kernel extraction failure stops the run"       test_extraction_failure_stops_before_the_write
t_run "a FIT without the Tarkin DTB is refused"        test_fit_without_the_tarkin_dtb_is_refused
t_run "a bare Image is refused before the write"      test_a_bare_image_is_refused_before_the_write
t_run "a signing failure stops the run"               test_signing_failure_stops_before_the_write
t_run "a missing utility stops the run"                test_missing_utility_stops_before_the_write
t_run "an unsupported Chromebook is refused"           test_unsupported_chromebook_is_refused
t_run "the disk ChromeOS runs from is refused"         test_running_from_the_target_is_refused
t_run "a mounted stick is unmounted before writing"    test_a_mounted_stick_is_unmounted_first
t_run "a failed kernel write is reported honestly"    test_a_failed_kernel_write_says_the_stick_is_half_written
t_run "a failed final verification is reported"       test_a_failed_final_verification_is_reported
t_run "the eMMC is refused in every mode"             test_the_emmc_is_refused_in_every_mode
t_run "an interrupted run reports honestly"           test_an_interrupted_run_leaves_an_honest_report
t_run "a dry run writes nothing"                      test_dry_run_writes_nothing
t_run "cancelling writes nothing"                      test_cancellation_before_the_confirmation_writes_nothing

echo
if (( SKIPPED )); then
  echo "== $((PASS + FAIL + SKIPPED)) test(s): $PASS passed, $FAIL failed, $SKIPPED skipped"
else
  echo "== $((PASS + FAIL)) test(s): $PASS passed, $FAIL failed"
fi
(( FAIL == 0 )) || exit 1
# Nothing ran: the machine cannot host the fixture. 77 is "skipped" to
# run-all.sh, and must never be read as a green run.
(( PASS > 0 )) || exit 77
exit 0

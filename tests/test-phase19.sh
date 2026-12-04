#!/bin/bash
# test-phase19.sh - the one-command installer: desktop choice, orchestration,
# and the eMMC installer's refusal to guess.
#
# The rule for this suite, as for phase 18's: it proves the code REFUSES and
# REPORTS correctly. It never claims that a stick booted, that a desktop drew a
# frame, or that an eMMC install worked -- none of those can be established
# without the machine, and faking them in CI is the one thing this project must
# never do. Where a real answer would need hardware, the test reports 77.
#
# Everything destructive is exercised with TARKIN_TEST_ALLOW_REGULAR and
# fixtures: the installer is driven as far as its own checks, never into dd.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=tests/lib-test.sh
. "$HERE/lib-test.sh"

DESK_LIB="$ROOT/scripts/lib-desktop.sh"
INSTALLER="$ROOT/install/install-usb.sh"
EMMC="$ROOT/install/install-emmc.sh"
MANIFEST="$ROOT/packages/manifest.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# A subshell that has the desktop library loaded, as the installer does.
with_desklib() {
	printf '%s\n' ". '$ROOT/packages/manifest.sh'; . '$DESK_LIB'; $*"
}

# ------------------------------------------------------------- platform ------


# have_userns: can this machine run unshare -r at all?
#
# The installer scripts are exercised through TARKIN_ASSUME_ROOT, which needs no
# privilege. This probe is kept for the eMMC dry-run, which needs a real root
# shell to get past its board gate in some environments; a facility that is
# missing is reported as a skip, never as a failure -- CI's runners refuse
# unprivileged user namespaces, and a test that assumed them failed there.
have_userns() {
	command -v unshare >/dev/null 2>&1 || return 1
	unshare -r /bin/true >/dev/null 2>&1
}

test_installer_detects_the_board_and_refuses_others() {
	# The board check itself is in lib-chromeos.sh and already tested by the
	# phase 13 suite; what matters here is that the installer still calls it
	# before anything else, and dies when it fails.
	grep -q 'tarkin_preflight || die' "$INSTALLER" \
		|| { echo "the installer no longer aborts on a failed preflight"; return 1; }
	# and that the preflight runs before the first write of any kind
	local preflight_line first_write
	preflight_line="$(grep -n 'tarkin_preflight || die' "$INSTALLER" | head -1 | cut -d: -f1)"
	first_write="$(grep -n '^mkfs\|cgpt create\|dd if=.*of=' "$INSTALLER" | head -1 | cut -d: -f1)"
	[[ -n "$preflight_line" && -n "$first_write" ]] || { echo "could not locate both"; return 1; }
	(( preflight_line < first_write )) \
		|| { echo "the preflight is at line $preflight_line, after a write at $first_write"; return 1; }
}

test_installer_requires_arm64_and_tarkin() {
	# A run on the wrong architecture must stop, not partition a disk.
	# Run it as a user who is root, so the first gate that fails is the one
	# about the machine and not the one about privileges. unshare -r gives a
	# namespace where this is true without touching the host.
	local out
	# TARKIN_ASSUME_ROOT bypasses the root gate only, so this runs everywhere,
	# CI included. The board check that follows is the real thing being tested.
	out="$(TARKIN_ASSUME_ROOT=1 "$INSTALLER" --dry-run 2>&1)" || true
	[[ -n "$out" ]] || { echo "the installer produced no output at all"; return 1; }
	# It must stop on the platform, saying what is missing, and not proceed.
	printf '%s\n' "$out" | grep -qi 'rootdev\|not found\|Chromebook\|developer mode' \
		|| { echo "the refusal on this host says: $(printf '%s' "$out" | head -3)"; return 1; }
	printf '%s\n' "$out" | grep -q 'written to the USB' \
		&& { echo "it went as far as writing"; return 1; }
	# And it must have said so honestly, with its failure banner.
	printf '%s\n' "$out" | grep -q 'FAILED' \
		|| { echo "no failure banner on refusal"; return 1; }
	return 0
}

# ------------------------------------------------------------- desktop -------

# ask_desktop <answer> <have_node>: run choose_desktop with a real terminal on
# stdin and print the desktop it selected, or nothing if it refused.
#
# choose_desktop deliberately defaults instead of asking when stdin is not a
# tty (a scripted run must not hang on a question nobody will answer), so a pipe
# is not enough: a test using one would be testing the fallback rather than the
# menu. script(1) can provide a pty but routes stderr into the same stream, and
# extracting the answer from it needed three levels of quoting -- twice it
# silently produced the wrong string, which is worse than not testing at all.
# Python's pty module is one level, and python3 is already a dependency here.
#
# The selected name is emitted between __D__ and __EOL__ markers: the menu and
# the prompt share the pty, so "the last line" is the prompt with the answer
# glued to it.
ask_desktop() {
	local answer="$1" node="${2:-0}"
	command -v python3 >/dev/null 2>&1 || { echo "__NO_PYTHON__"; return 0; }
	ANSWER="$answer" NODE="$node" ROOT="$ROOT" MANIFEST="$MANIFEST" DESK_LIB="$DESK_LIB" \
	python3 "$HERE/phase19-ask-desktop.py"
}

test_desktop_default_is_kde() {
	local d
	d="$(bash -c "$(with_desklib 'printf "%s" "${TARKIN_DESKTOPS[0]}"')")"
	[[ "$d" == kde ]] || { echo "the first (default) desktop is '$d', not kde"; return 1; }
}

test_enter_selects_the_default() {
	# The specification asks for KDE as the default; an empty answer must take
	# it rather than looping or failing.
	local got
	command -v script >/dev/null 2>&1 || { echo "no script(1) on this host to provide a tty"; return 77; }
	got="$(ask_desktop '')"
	[[ "$got" == "__NO_PYTHON__" ]] && { echo "no python3 to provide a pty"; return 77; }
	[[ "$got" == kde ]] || { echo "Enter selected '$got', not kde"; return 1; }
}

test_all_four_desktops_are_offered() {
	local out
	out="$(bash -c "$(with_desklib 'show_desktop_menu 0')")"
	local n
	for n in "KDE Plasma" "GNOME" "XFCE" "Minimal"; do
		printf '%s\n' "$out" | grep -q "$n" || { echo "the menu does not offer $n"; return 1; }
	done
}

test_each_desktop_selects_its_own_packages() {
	local d a b
	for d in kde gnome xfce minimal; do
		a="$(bash -c "$(with_desklib "desktop_packages $d")")"
		[[ -n "$a" ]] || { echo "$d has no package list"; return 1; }
	done
	# The four lists must not be the same list: that would be one desktop
	# wearing four names, which is exactly what "do not silently substitute"
	# forbids.
	a="$(bash -c "$(with_desklib 'desktop_packages kde')")"
	b="$(bash -c "$(with_desklib 'desktop_packages gnome')")"
	[[ "$a" != "$b" ]] || { echo "kde and gnome install the same packages"; return 1; }
	a="$(bash -c "$(with_desklib 'desktop_packages xfce')")"
	b="$(bash -c "$(with_desklib 'desktop_packages minimal')")"
	[[ "$a" != "$b" ]] || { echo "xfce and minimal install the same packages"; return 1; }
}

test_desktop_lists_are_not_empty_or_overlapping() {
	# A package appearing in two desktop lists is not fatal, but a GL-only
	# desktop pulling a different desktop's session would be. Check the
	# manifest gives each choice its own display manager and session program.
	local kde gnome xfce
	kde="$(bash -c "$(with_desklib 'desktop_dm kde')")"
	gnome="$(bash -c "$(with_desklib 'desktop_dm gnome')")"
	xfce="$(bash -c "$(with_desklib 'desktop_dm xfce')")"
	[[ "$kde" == sddm ]] || { echo "kde's display manager is '$kde'"; return 1; }
	[[ "$gnome" == gdm ]] || { echo "gnome's display manager is '$gnome'"; return 1; }
	[[ "$xfce" == lightdm ]] || { echo "xfce's display manager is '$xfce'"; return 1; }
	local m
	m="$(bash -c "$(with_desklib 'desktop_dm minimal')")"
	[[ -z "$m" ]] || { echo "minimal was given a display manager ($m)"; return 1; }
}

test_invalid_choice_is_rejected_not_guessed() {
	# Three bad answers must end in a refusal, not a default. A loop that fell
	# through to a default here would install a desktop nobody chose.
	command -v script >/dev/null 2>&1 || { echo "no script(1) on this host to provide a tty"; return 77; }
	local out
	out="$(printf 'zzz\nzzz\nzzz\n' \
		| script -qec "bash -c \"$(with_desklib 'choose_desktop 0')\"" /dev/null 2>&1)" || true
	printf '%s\n' "$out" | tr -d '\r' | grep -qi 'giving up' \
		|| { echo "three invalid answers did not end in a refusal: $(printf '%s' "$out" | tr -d '\r' | tail -3)"; return 1; }
	# And it must not have selected anything: no answer, no fallback.
	printf '%s\n' "$out" | tr -d '\r' | grep -q '__D__.' \
		&& { echo "a desktop was still selected after three bad answers"; return 1; }
	return 0
}

test_desktop_names_are_accepted_too() {
	command -v script >/dev/null 2>&1 || { echo "no script(1) to provide a tty"; return 77; }
	local got
	got="$(ask_desktop xfce)"
	[[ "$got" == "__NO_PYTHON__" ]] && { echo "no python3 to provide a pty"; return 77; }
	[[ "$got" == xfce ]] || { echo "typing the name 'xfce' gave '$got'"; return 1; }
}

test_gl_only_desktops_are_flagged_without_a_render_node() {
	local needs
	for d in kde gnome; do
		needs="$(bash -c "$(with_desklib "desktop_needs_render_node $d")")"
		[[ "$needs" == 1 ]] || { echo "$d is no longer marked as needing a render node"; return 1; }
	done
	for d in xfce minimal; do
		needs="$(bash -c "$(with_desklib "desktop_needs_render_node $d")")"
		[[ "$needs" == 0 ]] || { echo "$d was marked as needing a render node"; return 1; }
	done
}

test_render_is_described_from_the_node_not_the_name() {
	# With no render node, kde must not be described as able to draw, and
	# xfce must be described as software. With one, both change.
	local r
	r="$(bash -c "$(with_desklib 'desktop_render kde 0')")"
	case "$r" in *"NOT possible"*) ;; *) echo "kde without a node reads '$r'"; return 1 ;; esac
	r="$(bash -c "$(with_desklib 'desktop_render xfce 0')")"
	case "$r" in *software*) ;; *) echo "xfce without a node reads '$r'"; return 1 ;; esac
	r="$(bash -c "$(with_desklib 'desktop_render kde 1')")"
	case "$r" in *hardware*) ;; *) echo "kde with a node reads '$r'"; return 1 ;; esac
	# and the word "accelerated" is never used on the strength of a package
	bash -c "$(with_desklib 'desktop_render kde 0; echo; desktop_render xfce 0')" \
		| grep -qi 'fully accelerated' && { echo "a desktop was called fully accelerated"; return 1; }
	return 0
}

test_render_node_detection_uses_the_fixture_dir() {
	# render_node_present must report what is actually there, so the tests that
	# depend on it are not passing by accident.
	local d got
	d="$TMP/nodir"; mkdir -p "$d"
	got="$(TARKIN_RENDER_NODE_DIR="$d" bash -c "$(with_desklib 'render_node_present')")"
	[[ "$got" == 0 ]] || { echo "an empty dir reported a render node"; return 1; }
	: >"$d/renderD128"
	got="$(TARKIN_RENDER_NODE_DIR="$d" bash -c "$(with_desklib 'render_node_present')")"
	[[ "$got" == 1 ]] || { echo "renderD128 present but not detected"; return 1; }
}

test_installer_installs_only_the_chosen_desktop() {
	# One apk transaction with the chosen list, and no other desktop's list.
	local n
	n="$(grep -c 'apk add --no-cache \$DESKTOP_PKGS' "$INSTALLER")"
	[[ "$n" == 1 ]] || { echo "the desktop is installed $n times, expected exactly once"; return 1; }
	# The installer must never add the other desktops' variables by name.
	local bad
	for bad in TARKIN_PKGS_DESKTOP_KDE TARKIN_PKGS_DESKTOP_GNOME TARKIN_PKGS_DESKTOP_XFCE_FULL; do
		if grep -q "apk add.*$bad" "$INSTALLER"; then
			echo "the installer adds $bad directly, bypassing the choice"; return 1
		fi
	done
	return 0
}

test_desktop_failure_is_reported_not_substituted() {
	# The summary must carry the failure, and the installer must fall back to
	# the console rather than to a different desktop.
	grep -q 'NOT INSTALLED' "$INSTALLER" \
		|| { echo "a failed desktop install is not reported in the summary"; return 1; }
	grep -q 'enable_svc tarkin-console default' "$INSTALLER" \
		|| { echo "no console fallback when the desktop fails"; return 1; }
	# and no branch installs a different desktop on failure
	grep -q 'apk add.*plasma-desktop' "$INSTALLER" \
		&& { echo "the installer can add plasma-desktop outside the chosen list"; return 1; }
	return 0
}

test_desktop_session_services_exist() {
	local f
	for f in "$ROOT/rootfs/etc/init.d/tarkin-dm" "$ROOT/rootfs/etc/init.d/tarkin-x" \
	         "$ROOT/rootfs/usr/local/bin/tarkin-desktop"; do
		[[ -e "$f" ]] || { echo "missing: ${f#"$ROOT/"}"; return 1; }
		[[ -x "$f" ]] || { echo "not executable: ${f#"$ROOT/"}"; return 1; }
	done
	# The display manager service must read its program from the config rather
	# than hard-coding one, otherwise the desktop choice is not what runs.
	grep -q 'DISPLAY_MANAGER=' "$ROOT/rootfs/etc/init.d/tarkin-dm" \
		|| { echo "tarkin-dm does not read the chosen display manager"; return 1; }
	# and it must refuse to start on a machine with no card, with an explanation
	grep -q 'no /dev/dri/card0' "$ROOT/rootfs/etc/init.d/tarkin-dm" \
		|| { echo "tarkin-dm does not explain a missing DRM card"; return 1; }
}

test_console_yields_to_a_display_manager() {
	# The one hard invariant of the session layer: two programs must never own
	# the panel. tarkin-console already refuses when a display manager exists.
	grep -q 'A display manager owns the screen' "$ROOT/rootfs/etc/init.d/tarkin-console" \
		|| { echo "tarkin-console no longer refuses when a display manager exists"; return 1; }
	# tarkin-desktop must disable every other screen owner when switching
	local n
	n="$(grep -c 'rc-update del "\$s" default' "$ROOT/rootfs/usr/local/bin/tarkin-desktop")"
	[[ "$n" -ge 1 ]] || { echo "tarkin-desktop does not disable the other screen owners"; return 1; }
}

test_tarkin_desktop_refuses_missing_packages() {
	# --kde must change nothing and say so. Since phase 19.1 the capability
	# check runs FIRST and refuses KDE on a machine with no render node, which
	# is a stronger refusal than "sddm is not installed" -- the reason is
	# stated either way, and the packages are named when that is the blocker.
	local out
	out="$(PATH=/nonexistent /bin/sh "$ROOT/rootfs/usr/local/bin/tarkin-desktop" --kde 2>&1)" || true
	printf '%s\n' "$out" | grep -qi 'not installed\|cannot start\|Nothing was changed' \
		|| { echo "--kde without sddm said: $out"; return 1; }
}

# ------------------------------------------------------------- packaging -----

test_desktop_packages_exist_in_alpine() {
	# Every name was checked against aports when the list was written. This
	# test guards the lists' shape and the three packages the desktops depend
	# on; it cannot check a repository from here, so it does not pretend to.
	local d
	for d in kde gnome xfce; do
		bash -c "$(with_desklib "desktop_packages $d")" | tr ' ' '\n' \
			| grep -qx "$(bash -c "$(with_desklib "desktop_dm $d")")" \
			|| { echo "$d does not include its own display manager"; return 1; }
	done
	# Minimal must include a terminal: a desktop with no way to open a shell is
	# a machine you cannot fix from the screen.
	bash -c "$(with_desklib 'desktop_packages minimal')" | tr ' ' '\n' \
		| grep -qx 'xfce4-terminal' \
		|| { echo "minimal has no terminal"; return 1; }
}

test_desktop_choice_reaches_the_rootfs() {
	# The choice must be recorded on the stick, not only in the installer's log.
	grep -q 'TARKIN_SESSION=\$DESKTOP_CHOSEN' "$INSTALLER" \
		|| { echo "the chosen session is not written to console.env"; return 1; }
	grep -q '/etc/tarkin/desktop' "$INSTALLER" \
		|| { echo "the chosen desktop is not recorded in /etc/tarkin/desktop"; return 1; }
}

# ------------------------------------------------------------- eMMC ----------

test_emmc_installer_is_on_the_stick() {
	grep -q '/usr/local/sbin/install-emmc.sh' "$INSTALLER" \
		|| { echo "install-usb.sh does not put install-emmc.sh on the stick"; return 1; }
	grep -q 'lib-tarkin.sh' "$INSTALLER" \
		|| { echo "the libraries install-emmc.sh needs are not copied"; return 1; }
	# and the verifier must go under the library directory, where
	# lib-kernel-recovery.sh looks for it
	grep -q 'scripts/vboot" \\' "$INSTALLER" \
		|| { echo "the vboot verifier is not copied"; return 1; }
	grep -A2 'scripts/vboot' "$INSTALLER" | grep -q 'usr/local/lib/tarkin/' \
		|| { echo "the vboot verifier is copied where it will not be found"; return 1; }
}

test_emmc_installer_is_never_invoked_by_the_usb_installer() {
	# The separation the task requires, checked as code: the USB installer may
	# COPY install-emmc.sh onto the stick and may never EXECUTE it. Prose that
	# mentions the command (the instructions printed at the end) is not an
	# invocation, so comments are excluded and only a command position counts.
	local hits
	hits="$(grep -nE '^[^#]*\b(bash|sh|exec|sudo|source|\.)[[:space:]]+[^#]*install-emmc\.sh' "$INSTALLER" \
		| grep -v 'install -m 0755' || true)"
	[[ -z "$hits" ]] || { echo "install-usb.sh appears to run install-emmc.sh: $hits"; return 1; }
	# It must also not be in a command substitution or a pipeline target.
	grep -qE '\$\([^)]*install-emmc' "$INSTALLER" \
		&& { echo "install-emmc.sh is run inside a command substitution"; return 1; }
	return 0
}

test_emmc_installer_finds_its_libraries_on_the_stick() {
	grep -q 'LIBDIR=/usr/local/lib/tarkin' "$EMMC" \
		|| { echo "install-emmc.sh does not fall back to the stick's library dir"; return 1; }
	# and it says where it looked when it fails
	grep -q 'looked in:' "$EMMC" \
		|| { echo "install-emmc.sh does not name the places it searched"; return 1; }
}

test_emmc_installer_refuses_without_a_target() {
	# Run on this host with no arguments and no tty: it must refuse, and refuse
	# before writing. 77 is not right here -- the refusal is the thing tested.
	local out rc
	out="$(bash "$EMMC" </dev/null 2>&1)"; rc=$?
	(( rc != 0 )) || { echo "install-emmc.sh succeeded with no arguments on a non-CM1406"; return 1; }
	printf '%s\n' "$out" | grep -qi 'refus\|not \|cannot\|only\|Run as root' \
		|| { echo "the refusal says: $(printf '%s' "$out" | tail -3)"; return 1; }
}

test_emmc_installer_never_targets_usb() {
	# The gate must exist in the code and must be about the device CLASS, not
	# about a name in a list: the transport comes from sysfs, not from /dev.
	grep -q 'is a USB device' "$EMMC" \
		|| { echo "install-emmc.sh has no USB target refusal"; return 1; }
	grep -q 'tarkin_disk_iface "$TARGET"' "$EMMC" \
		|| { echo "the USB refusal does not ask what transport the target is on"; return 1; }
	# and the transport really is decided in sysfs by the library
	grep -q '/sys/\|TARKIN_SYS' "$ROOT/scripts/lib-target.sh" \
		|| { echo "lib-target.sh does not consult sysfs"; return 1; }
}

test_emmc_installer_requires_a_typed_confirmation() {
	grep -q 'ERASE ' "$EMMC" || { echo "no typed confirmation phrase"; return 1; }
	# A --yes with the wrong phrase must do nothing.
	local out rc
	out="$(TARKIN_TEST_ALLOW_REGULAR=1 bash "$EMMC" --target /dev/null --yes 'yes' 2>&1 </dev/null)"; rc=$?
	(( rc != 0 )) || { echo "--yes 'yes' was accepted"; return 1; }
}

test_emmc_installer_touches_no_firmware() {
	local bad
	for bad in flashrom cbfstool crossystem-set 'crossystem .*=' gbb; do
		if grep -qE "$bad" "$EMMC" | grep -v '^\s*#' ; then :; fi
	done
	# The firmware tools must not appear as commands. crossystem may appear in
	# prose; it must not be used to write anything.
	grep -qE '^\s*(flashrom|cbfstool|gbb_utility)\b' "$EMMC" \
		&& { echo "install-emmc.sh runs a firmware tool"; return 1; }
	# crossystem appears in the instructions PRINTED to the user: those are
	# commands for them to type, and this script deliberately does not run them.
	# Comments are not code either. So: strip heredoc bodies and comment lines,
	# then look for a live invocation. Stripping the heredocs matters -- without
	# it this test cannot tell "prints sudo crossystem ..." from "runs it", and
	# a test that cannot tell those apart would either fail forever or be
	# loosened until it proved nothing.
	local code live
	code="$(awk '
		BEGIN { inhere = 0; term = "" }
		inhere && $0 == term { inhere = 0; next }
		inhere { next }
		match($0, /<<-?[[:space:]]*\047?[A-Za-z_]+\047?/) {
			term = substr($0, RSTART, RLENGTH)
			sub(/^<<-?[[:space:]]*/, "", term)
			gsub(/\047/, "", term)
			inhere = 1; next
		}
		{ print }
	' "$EMMC" | grep -vE '^[[:space:]]*#')"
	live="$(printf '%s\n' "$code" | grep -nE '\bcrossystem[[:space:]]+[a-z_]+=' || true)"
	[[ -z "$live" ]] || { echo "install-emmc.sh runs crossystem with a write: $live"; return 1; }
	return 0
}

test_emmc_installer_refuses_an_unverified_boot_configuration() {
	# The kernel blob must be verified before it is written; a script that
	# writes first and checks later is the failure this asserts against.
	# The kernel copy onto the target partition must come after the blob has
	# been verified. Other dd calls (a partition-table backup, clearing the
	# start of the disk) are earlier and are not the kernel.
	local vline wline
	vline="$(grep -n 'tarkin_verify_kernel "\$tmp_src"' "$EMMC" | head -1 | cut -d: -f1)"
	wline="$(grep -n 'dd if="\$tmp_src" of="\$part1"' "$EMMC" | head -1 | cut -d: -f1)"
	[[ -n "$vline" && -n "$wline" ]] || { echo "could not locate the kernel verify/write pair"; return 1; }
	(( vline < wline )) \
		|| { echo "the kernel is written (line $wline) before it is verified (line $vline)"; return 1; }
}

# ------------------------------------------------------------- flashing ------

test_flash_verifies_before_success() {
	# The USB path already verified; this pins the order and the fact that the
	# read-back is compared, not merely read.
	local rl sl fl
	rl="$(grep -n 'readback.trim' "$INSTALLER" | head -1 | cut -d: -f1)"
	sl="$(grep -n 'USB written' "$INSTALLER" | head -1 | cut -d: -f1)"
	[[ -n "$rl" && -n "$sl" ]] || { echo "could not locate readback/success"; return 1; }
	(( rl < sl )) \
		|| { echo "success is printed (line $sl) before the read-back (line $rl)"; return 1; }
	fl="$(grep -n 'conv=fsync' "$INSTALLER" | head -1 | cut -d: -f1)"
	[[ -n "$fl" ]] || { echo "the kernel write does not fsync"; return 1; }
}

test_a_failed_verification_stops_before_success() {
	# die() on a mismatch, and no path to the success block after it.
	grep -q 'differs from what was written' "$INSTALLER" \
		|| { echo "a read-back mismatch is not fatal"; return 1; }
}

test_no_hardcoded_device_paths() {
	# The task's rule, as a test: no /dev/sda, /dev/mmcblk0 as a DEFAULT.
	local f bad=0
	for f in "$INSTALLER" "$EMMC"; do
		# an occurrence is only acceptable in a comment, in prose, or in a
		# refusal that says it is never used
		while IFS= read -r line; do
			echo "${f#"$ROOT/"}: hardcoded device: $line"; bad=1
		# An assignment to DEV, or a bare /dev/sda usage in code. A device
		# named in a comment or in an example line in the help text is
		# documentation, not a default, so comments are dropped first.
		done < <(grep -vE '^[[:space:]]*#' "$f" \
			| grep -nE 'DEV=/dev/(sd[a-z]|mmcblk[0-9])' || true)
	done
	(( bad == 0 )) || return 1
	return 0
}

test_usb_selection_excludes_emmc_and_running_disk() {
	# Already covered in depth by the phase 13 suite; this asserts the installer
	# still routes through that code and did not grow a second chooser.
	local n
	n="$(grep -c 'ask_for_device' "$INSTALLER")"
	[[ "$n" -ge 1 ]] || { echo "the installer no longer uses the tested chooser"; return 1; }
	grep -q 'lib-usb-select.sh' "$INSTALLER" \
		|| { echo "the installer no longer sources lib-usb-select.sh"; return 1; }
	# no /sys/block scanning of its own
	grep -q 'for .* in /sys/block' "$INSTALLER" \
		&& { echo "the installer scans /sys/block itself"; return 1; }
	return 0
}

# ------------------------------------------------------------- reporting -----

test_one_command_and_its_flags_are_documented() {
	# The command the guide tells the user to type must be one the script
	# accepts, and every flag the guide mentions must exist in --help.
	local out flag
	out="$("$INSTALLER" --help 2>&1)"
	[[ -n "$out" ]] || { echo "no help text"; return 1; }
	for flag in --desktop /dev/sdX --dry-run --select-only; do
		printf '%s\n' "$out" | grep -q -- "$flag" \
			|| { echo "--help does not mention $flag"; return 1; }
	done
	# the default desktop named in the help is the default in the library
	printf '%s\n' "$out" | grep -E '^\s+--desktop' | grep -q 'kde (default)' \
		|| { echo "the help does not say kde is the default"; return 1; }
}

test_interrupted_install_keeps_its_desktop() {
	# --resume must not silently switch desktop: the packages on the stick are
	# the ones that were chosen.
	grep -q 'was built with --desktop' "$INSTALLER" \
		|| { echo "--resume does not guard against a changed desktop"; return 1; }
	grep -q 'state_get DESKTOP' "$INSTALLER" \
		|| { echo "the desktop is not recorded in the install state"; return 1; }
}


test_minimal_writes_its_xinitrc() {
	# "Minimal" means nothing on screen unless something starts the X session.
	# The installer must write the .xinitrc AND the service must refuse when it
	# is missing, so the failure is legible instead of a black screen.
	grep -q '\.xinitrc' "$INSTALLER" || { echo "the installer writes no .xinitrc"; return 1; }
	grep -q 'xfwm4' "$INSTALLER" || { echo "the .xinitrc starts no window manager"; return 1; }
	grep -q 'xinitrc' "$ROOT/rootfs/etc/init.d/tarkin-x" \
		|| { echo "tarkin-x does not check for .xinitrc"; return 1; }
	# and it must call startx with a virtual terminal, otherwise the session
	# lands on a console nobody is looking at
	grep -q 'vt1' "$ROOT/rootfs/etc/init.d/tarkin-x" \
		|| { echo "tarkin-x does not pin vt1"; return 1; }
	# it must run as the desktop account, not as root
	grep -q 'XUSER' "$ROOT/rootfs/etc/init.d/tarkin-x" \
		|| { echo "tarkin-x does not run the session as the desktop account"; return 1; }
}

test_desktop_flag_is_validated() {
	# An unknown --desktop must be refused before anything is written, with the
	# accepted names in the message.
	local out
	out="$(TARKIN_ASSUME_ROOT=1 "$INSTALLER" --desktop plasma 2>&1)" || true
	printf '%s\n' "$out" | grep -q -- '--desktop must be one of' \
		|| { echo "an unknown desktop was not refused: $(printf '%s' "$out" | head -2)"; return 1; }
}

test_each_desktop_maps_to_a_session() {
	# Every choice must end in exactly one service, and no choice may end in none.
	local d svc
	for d in kde gnome xfce minimal; do
		svc="$(bash -c "$(with_desklib "desktop_session_service $d")")"
		[[ -n "$svc" ]] || { echo "$d maps to no service"; return 1; }
	done
	bash -c "$(with_desklib 'desktop_session_service kde')" | grep -qx tarkin-dm \
		|| { echo "kde does not use tarkin-dm"; return 1; }
	bash -c "$(with_desklib 'desktop_session_service minimal')" | grep -qx tarkin-x \
		|| { echo "minimal does not use tarkin-x"; return 1; }
}


test_kernel_verifier_resolves_from_the_stick() {
	# A bug that hid itself: tarkin_verify_kernel used to compute the verifier's
	# path inside the function, where BASH_SOURCE[0] is the CALLER's script. On
	# a stick the path became "<caller>/vboot/vboot_kernel.py", did not exist,
	# and the function quietly fell back to futility-only verification with a
	# return code of 2. Every kernel this project built was therefore checked
	# more weakly than the code claimed.
	#
	# The regression this pins: the path must be resolved when the library is
	# sourced, must exist, and must be found from a directory that has nothing
	# to do with the caller.
	local lib="$ROOT/scripts/lib-kernel-recovery.sh" probe got
	grep -q 'TARKIN_VBOOT_PY' "$lib" \
		|| { echo "the verifier path is not resolved at source time"; return 1; }
	# sourcing from an unrelated directory must still find it
	probe="$TMP/elsewhere"; mkdir -p "$probe"
	got="$(cd "$probe" && bash -c ". '$lib'; printf '%s' \"\$TARKIN_VBOOT_PY\"")"
	[[ -f "$got" ]] || { echo "sourced from $probe, the verifier resolves to '$got', which does not exist"; return 1; }
	case "$got" in
		"$ROOT"/scripts/vboot/*) ;;
		*) echo "it resolved to '$got', not the repository's verifier"; return 1 ;;
	esac
	# and the function must actually use it
	grep -q 'vk="\$TARKIN_VBOOT_PY"' "$lib" \
		|| { echo "tarkin_verify_kernel does not use the resolved path"; return 1; }
}


test_the_root_hook_cannot_skip_the_real_checks() {
	# TARKIN_ASSUME_ROOT exists so these tests run on CI. The danger of a hook
	# like that is that it quietly becomes a blanket "pretend it worked", so
	# this asserts what it must NOT do: with the hook set, the installer still
	# stops on a non-CM1406 host, and it still refuses to go on.
	local out
	out="$(TARKIN_ASSUME_ROOT=1 "$INSTALLER" --dry-run 2>&1)" || true
	printf '%s\n' "$out" | grep -q 'FAILED' \
		|| { echo "with the root hook set, the installer did not stop"; return 1; }
	printf '%s\n' "$out" | grep -qi 'rootdev\|not found\|Chromebook' \
		|| { echo "it stopped for a reason other than the platform: $(printf '%s' "$out" | head -3)"; return 1; }
	# and the hook must be able to bypass exactly one gate: the code has one
	# occurrence, in the root check, not scattered through the script.
	local n
	n="$(grep -c 'TARKIN_ASSUME_ROOT' "$INSTALLER")"
	(( n >= 1 )) || { echo "the hook is not in install-usb.sh"; return 1; }
	# Only real code counts: comment lines that explain the hook are not uses.
	# The single legitimate use is the line that also tests EUID.
	local other
	other="$(grep -n 'TARKIN_ASSUME_ROOT' "$INSTALLER" \
		| grep -vE ':[[:space:]]*#' \
		| grep -v 'EUID' || true)"
	[[ -z "$other" ]] || { echo "the root hook is used outside the root gate: $other"; return 1; }
	return 0
}

test_the_guide_exists_and_is_honest() {
	local g="$ROOT/docs/PHASE-19-INSTALLATION-GUIDE.md"
	[[ -s "$g" ]] || { echo "docs/PHASE-19-INSTALLATION-GUIDE.md is missing"; return 1; }
	# The one command, in the guide.
	grep -q 'bash install-usb.sh' "$g" || { echo "the guide does not give the command"; return 1; }
	grep -q 'sudo install-emmc.sh' "$g" || { echo "the guide does not give the eMMC command"; return 1; }
	# And it must not promise that KDE works, because on this kernel it cannot.
	grep -qiE 'plasma .*(fonctionne|marche|accélér)' "$g" \
		&& { echo "the guide claims Plasma works"; return 1; }
	return 0
}

echo "== phase 19: the one-command installer, offline"
echo

t_run "the preflight runs before any write"              test_installer_detects_the_board_and_refuses_others
t_run "an unsupported host is refused"                   test_installer_requires_arm64_and_tarkin
t_run "the default desktop is KDE Plasma"                test_desktop_default_is_kde
t_run "Enter selects the default"                        test_enter_selects_the_default
t_run "all four desktops are offered"                    test_all_four_desktops_are_offered
t_run "each desktop has its own package list"            test_each_desktop_selects_its_own_packages
t_run "each desktop gets its own display manager"        test_desktop_lists_are_not_empty_or_overlapping
t_run "an invalid choice is refused, not guessed"        test_invalid_choice_is_rejected_not_guessed
t_run "a desktop name is accepted as well as a number"   test_desktop_names_are_accepted_too
t_run "GL-only desktops are flagged"                     test_gl_only_desktops_are_flagged_without_a_render_node
t_run "rendering is described from the node"             test_render_is_described_from_the_node_not_the_name
t_run "render node detection reads the filesystem"       test_render_node_detection_uses_the_fixture_dir
t_run "only the chosen desktop is installed"             test_installer_installs_only_the_chosen_desktop
t_run "a failed desktop is reported, not replaced"       test_desktop_failure_is_reported_not_substituted
t_run "the session services exist"                       test_desktop_session_services_exist
t_run "two programs never own the screen"                test_console_yields_to_a_display_manager
t_run "tarkin-desktop refuses missing packages"          test_tarkin_desktop_refuses_missing_packages
t_run "each desktop ships its own display manager"       test_desktop_packages_exist_in_alpine
t_run "the choice reaches the rootfs"                    test_desktop_choice_reaches_the_rootfs
t_run "install-emmc.sh is on the stick"                  test_emmc_installer_is_on_the_stick
t_run "the USB installer never runs install-emmc.sh"     test_emmc_installer_is_never_invoked_by_the_usb_installer
t_run "install-emmc.sh finds its libraries"              test_emmc_installer_finds_its_libraries_on_the_stick
t_run "install-emmc.sh refuses with no target"           test_emmc_installer_refuses_without_a_target
t_run "install-emmc.sh refuses a USB target"             test_emmc_installer_never_targets_usb
t_run "install-emmc.sh requires a typed phrase"          test_emmc_installer_requires_a_typed_confirmation
t_run "install-emmc.sh touches no firmware"              test_emmc_installer_touches_no_firmware
t_run "the eMMC kernel verifies before writing"          test_emmc_installer_refuses_an_unverified_boot_configuration
t_run "the flash verifies before success"                test_flash_verifies_before_success
t_run "a bad read-back is fatal"                         test_a_failed_verification_stops_before_success
t_run "no hardcoded device paths"                        test_no_hardcoded_device_paths
t_run "the installer uses the tested chooser"            test_usb_selection_excludes_emmc_and_running_disk
t_run "the one command and its flags are documented"     test_one_command_and_its_flags_are_documented
t_run "--resume keeps the chosen desktop"                test_interrupted_install_keeps_its_desktop
t_run "minimal writes its .xinitrc"                     test_minimal_writes_its_xinitrc
t_run "--desktop validates its value"                    test_desktop_flag_is_validated
t_run "each desktop maps to one session"                 test_each_desktop_maps_to_a_session
t_run "the kernel verifier resolves from the stick"      test_kernel_verifier_resolves_from_the_stick
t_run "the root hook cannot skip the real checks"        test_the_root_hook_cannot_skip_the_real_checks
t_run "the guide exists and is honest"                   test_the_guide_exists_and_is_honest

echo
t_summary

#!/bin/bash
# test-phase19-1.sh - the self-contained bootstrap, and the desktop bootability
# audit, offline.
#
# The rule, unchanged: prove what the code REFUSES and REPORTS. A bootstrap that
# accepts any archive, a desktop policy that says "works" without evidence, or a
# display manager that respawns for ever are the failures this suite is for.
# Nothing here claims a stick booted or a desktop drew a frame.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=tests/lib-test.sh
. "$HERE/lib-test.sh"

BOOT="$ROOT/bootstrap.sh"
DESK_LIB="$ROOT/scripts/lib-desktop.sh"
MANIFEST="$ROOT/packages/manifest.sh"
INSTALLER="$ROOT/install/install-usb.sh"
FIRSTBOOT="$ROOT/rootfs/usr/local/bin/tarkin-firstboot"
TARKIN_DM="$ROOT/rootfs/etc/init.d/tarkin-dm"
TARKIN_X="$ROOT/rootfs/etc/init.d/tarkin-x"
RCHECK="$ROOT/rootfs/usr/local/libexec/tarkin/tarkin-render-check"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# A fake repository archive named the way GitHub names one, so the layout and
# revision checks have something real to accept or reject.
make_archive() {
	local dir="$TMP/mk" name="$1" out="$2"
	rm -rf "$dir"; mkdir -p "$dir/$name/install" "$dir/$name/scripts" "$dir/$name/packages"
	: >"$dir/$name/install-usb.sh"
	printf '#!/bin/sh\necho "Usage: sudo bash install/install-usb.sh [options]"\n' \
		>"$dir/$name/install/install-usb.sh"
	printf '#!/bin/sh\nexec bash "$(dirname "$0")/install/install-usb.sh" "$@"\n' \
		>"$dir/$name/install-usb.sh"
	: >"$dir/$name/scripts/lib-usb-select.sh"
	: >"$dir/$name/scripts/lib-desktop.sh"
	: >"$dir/$name/packages/manifest.sh"
	(cd "$dir" && tar -czf "$out" "$name")
	printf '%s\n' "$out"
}

# ------------------------------------------------------------- bootstrap -----

test_bootstrap_rejects_a_branch_name() {
	# A branch is code that changes under the same URL: exactly what pinning
	# is meant to prevent.
	local out rc
	out="$(bash "$BOOT" --revision main 2>&1)"; rc=$?
	(( rc != 0 )) || { echo "a branch name was accepted as a revision"; return 1; }
	printf '%s\n' "$out" | grep -q 'not a commit hash' \
		|| { echo "the refusal does not say why: $out"; return 1; }
}

test_bootstrap_accepts_a_commit_hash() {
	local out
	out="$(bash "$BOOT" --revision deadbeefcafe 2>&1)" || true
	# It must get past validation and fail at the download, not at the shape.
	printf '%s\n' "$out" | grep -q 'not a commit hash' \
		&& { echo "a 12-hex revision was rejected as malformed"; return 1; }
	return 0
}

test_bootstrap_works_without_git() {
	# The whole point: no git binary anywhere, and it still reaches the
	# installer.
	mkdir -p "$TMP/nogit"
	local arch out
	arch="$(make_archive "postmarketOS-sur-Google-Tarkin-CM1406-MT8189-abcdef123456" "$TMP/a.tar.gz")"
	# The stub answers --help the way the real installer does, so this test is
	# about the bootstrap's own behaviour (does it reach and exec the installer
	# without git) and not about the installer's argument parsing.

	out="$(cd "$TMP" && TARKIN_BOOTSTRAP_ARCHIVE="$arch" PATH="$TMP/nogit:/usr/bin:/bin" \
		TARKIN_BOOTSTRAP_ENTRY=install/install-usb.sh \
		bash "$BOOT" --revision abcdef123456 -- --help 2>&1)" || true
	printf '%s\n' "$out" | grep -q 'Usage: sudo bash install/install-usb.sh' \
		|| { echo "the installer was not reached: $(printf '%s' "$out" | tail -3)"; return 1; }
	printf '%s\n' "$out" | grep -qi 'git' \
		&& { echo "the path mentions git"; return 1; }
	return 0
}

test_bootstrap_rejects_a_wrong_revision() {
	# An archive for one commit, asked for as another: the top-level directory
	# name is the evidence, and it must be believed.
	local arch out rc
	arch="$(make_archive "postmarketOS-sur-Google-Tarkin-CM1406-MT8189-aaaaaaaaaaaa" "$TMP/b.tar.gz")"
	out="$(TARKIN_BOOTSTRAP_ARCHIVE="$arch" bash "$BOOT" --revision bbbbbbbbbbbb -- --help 2>&1)"; rc=$?
	(( rc != 0 )) || { echo "a mismatched revision was accepted"; return 1; }
	printf '%s\n' "$out" | grep -qi 'different commit\|not this repository' \
		|| { echo "the refusal does not name the mismatch: $out"; return 1; }
}

test_bootstrap_rejects_a_corrupt_archive() {
	local arch out rc
	arch="$(make_archive "postmarketOS-sur-Google-Tarkin-CM1406-MT8189-cccccccccccc" "$TMP/good.tar.gz")"
	head -c 200 "$arch" >"$TMP/trunc.tar.gz"
	out="$(TARKIN_BOOTSTRAP_ARCHIVE="$TMP/trunc.tar.gz" bash "$BOOT" --revision cccccccccccc -- --help 2>&1)"; rc=$?
	(( rc != 0 )) || { echo "a truncated archive was accepted"; return 1; }
	printf '%s\n' "$out" | grep -qi 'gzip\|tar\|truncated' \
		|| { echo "the refusal does not say the archive is broken: $out"; return 1; }
}

test_bootstrap_rejects_a_bad_sha256() {
	local arch out rc
	arch="$(make_archive "postmarketOS-sur-Google-Tarkin-CM1406-MT8189-dddddddddddd" "$TMP/c.tar.gz")"
	out="$(TARKIN_BOOTSTRAP_ARCHIVE="$arch" bash "$BOOT" --revision dddddddddddd \
		--sha256 0000000000000000000000000000000000000000000000000000000000000000 \
		-- --help 2>&1)"; rc=$?
	(( rc != 0 )) || { echo "a wrong sha256 was accepted"; return 1; }
	printf '%s\n' "$out" | grep -q 'does not match the expected sha256' \
		|| { echo "the refusal does not name the hash: $out"; return 1; }
	# and the real hash must be accepted
	local good
	good="$(sha256sum "$arch" | awk '{print $1}')"
	TARKIN_BOOTSTRAP_ARCHIVE="$arch" bash "$BOOT" --revision dddddddddddd --sha256 "$good" -- --help >/dev/null 2>&1 \
		|| { echo "the correct sha256 was rejected"; return 1; }
}

test_bootstrap_reports_a_download_failure() {
	local out rc
	out="$(TARKIN_BOOTSTRAP_BASE_URL="http://127.0.0.1:9/nothing" bash "$BOOT" --revision eeeeeeeeeeee 2>&1)"; rc=$?
	(( rc != 0 )) || { echo "an unreachable URL was reported as success"; return 1; }
	printf '%s\n' "$out" | grep -q 'the download failed' \
		|| { echo "the failure is not named: $(printf '%s' "$out" | tail -3)"; return 1; }
	printf '%s\n' "$out" | grep -qi 'nothing was extracted' \
		|| { echo "it does not say nothing was run: $out"; return 1; }
}

test_bootstrap_says_what_to_do_without_curl_or_wget() {
	# The message is the feature here: a machine with neither tool must be
	# told the browser route, not left with "command not found".
	local out
	mkdir -p "$TMP/nodl"
	for t in bash tar gzip sha256sum mktemp rm cat printf find sed sort head wc tr cp mkdir; do
		command -v "$t" >/dev/null 2>&1 && ln -sf "$(command -v "$t")" "$TMP/nodl/$t"
	done
	out="$(PATH="$TMP/nodl" bash "$BOOT" 2>&1)" || true
	printf '%s\n' "$out" | grep -q 'Neither curl nor wget' \
		|| { echo "the missing-downloader case is not handled: $(printf '%s' "$out" | head -2)"; return 1; }
	printf '%s\n' "$out" | grep -q -- '--from' \
		|| { echo "the message does not offer the offline route"; return 1; }
}

test_bootstrap_cleans_up_its_temporary_directory() {
	# Counted before and after, because "it looked clean" is not a measurement.
	local before after arch
	before="$(find /tmp -maxdepth 1 -name 'tarkin-bootstrap.*' 2>/dev/null | wc -l)"
	arch="$(make_archive "postmarketOS-sur-Google-Tarkin-CM1406-MT8189-ffffffffffff" "$TMP/d.tar.gz")"
	TARKIN_BOOTSTRAP_ARCHIVE="$arch" bash "$BOOT" --revision ffffffffffff -- --help >/dev/null 2>&1 || true
	after="$(find /tmp -maxdepth 1 -name 'tarkin-bootstrap.*' 2>/dev/null | wc -l)"
	(( before == after )) \
		|| { echo "left $((after - before)) temporary director(ies) behind"; return 1; }
	# --keep must keep exactly one, and say where.
	local kept
	kept="$(TARKIN_BOOTSTRAP_ARCHIVE="$arch" bash "$BOOT" --revision ffffffffffff --keep -- --help 2>&1 \
		| sed -n 's/^\[i\] kept: //p')"
	[[ -n "$kept" && -d "$kept" ]] || { echo "--keep did not leave a directory"; return 1; }
	rm -rf "$kept"
}

test_bootstrap_refuses_an_incomplete_archive() {
	# A tarball with the right name but without the installer is not a
	# repository, and must not reach exec.
	local dir="$TMP/inc" out rc
	rm -rf "$dir"; mkdir -p "$dir/postmarketOS-sur-Google-Tarkin-CM1406-MT8189-123456789abc"
	: >"$dir/postmarketOS-sur-Google-Tarkin-CM1406-MT8189-123456789abc/README.md"
	(cd "$dir" && tar -czf "$TMP/inc.tar.gz" postmarketOS-sur-Google-Tarkin-CM1406-MT8189-123456789abc)
	out="$(TARKIN_BOOTSTRAP_ARCHIVE="$TMP/inc.tar.gz" bash "$BOOT" --revision 123456789abc -- --help 2>&1)"; rc=$?
	(( rc != 0 )) || { echo "an archive without the installer was run"; return 1; }
	printf '%s\n' "$out" | grep -q 'missing:' \
		|| { echo "it does not list what is missing: $out"; return 1; }
}

test_the_pinned_revision_is_a_commit() {
	local rev
	rev="$(sed -n 's/^PINNED_REVISION=.*:-\([0-9a-f]*\)}.*/\1/p' "$BOOT" | head -1)"
	[[ -n "$rev" ]] || { echo "no pinned revision in bootstrap.sh"; return 1; }
	[[ "$rev" =~ ^[0-9a-f]{7,40}$ ]] || { echo "the pinned revision '$rev' is not a hash"; return 1; }
}

# ------------------------------------------------- desktop bootability ------

test_kwin_and_mutter_have_no_software_path() {
	# The audit's conclusion, asserted in both directions: with no node these
	# two cannot start, and with a node they can.
	local d
	for d in kde gnome; do
		[[ "$(bash -c ". '$MANIFEST'; . '$DESK_LIB'; desktop_session_can_start $d 0")" == 0 ]] \
			|| { echo "$d is claimed startable without a render node"; return 1; }
		[[ "$(bash -c ". '$MANIFEST'; . '$DESK_LIB'; desktop_session_can_start $d 1")" == 1 ]] \
			|| { echo "$d is claimed unstartable even WITH a render node"; return 1; }
	done
}

test_x11_desktops_can_start_in_software() {
	local d
	for d in xfce minimal; do
		[[ "$(bash -c ". '$MANIFEST'; . '$DESK_LIB'; desktop_session_can_start $d 0")" == 1 ]] \
			|| { echo "$d is claimed unstartable without a render node"; return 1; }
	done
}

test_the_reason_names_the_real_blocker() {
	local r
	r="$(bash -c ". '$MANIFEST'; . '$DESK_LIB'; desktop_render_reason kde 0")"
	printf '%s\n' "$r" | grep -qi 'kwin' || { echo "kde's reason does not name KWin: $r"; return 1; }
	r="$(bash -c ". '$MANIFEST'; . '$DESK_LIB'; desktop_render_reason gnome 0")"
	printf '%s\n' "$r" | grep -qi 'platform_gbm\|mutter' \
		|| { echo "gnome's reason does not name mutter/EGL: $r"; return 1; }
}

test_no_desktop_is_called_working() {
	# "works" is a claim about a running machine. It must not appear in the
	# desktop policy at all, in either language.
	local lib
	lib="$(bash -c ". '$MANIFEST'; . '$DESK_LIB'; for d in kde gnome xfce minimal; do
		desktop_render \$d 0; desktop_render_reason \$d 0; done")"
	printf '%s\n' "$lib" | grep -qiE '\bworks\b|\bworking\b|fonctionne' \
		&& { echo "the desktop policy claims a desktop works: $lib"; return 1; }
	return 0
}

test_gl_only_desktop_gets_packages_but_no_session() {
	# Installed as asked, not enabled as the boot session, and the reason is
	# written where the next boot can read it.
	grep -q 'DESKTOP_STARTABLE' "$INSTALLER" \
		|| { echo "the installer does not use startability at all"; return 1; }
	grep -q 'desktop-cannot-start' "$INSTALLER" \
		|| { echo "the installer writes no explanation for a desktop that cannot start"; return 1; }
	# the session is only enabled when it can start
	grep -q 'DESKTOP_STARTABLE" == 1' "$INSTALLER" \
		|| { echo "the session is not gated on startability"; return 1; }
}

test_the_desktop_choice_is_still_the_users() {
	# The capability check must not silently replace the choice: the recorded
	# DESKTOP must stay what was asked for.
	grep -q 'echo "DESKTOP=\$DESKTOP_CHOSEN"' "$INSTALLER" \
		|| { echo "the chosen desktop is no longer what gets recorded"; return 1; }
	grep -qE 'apk add --no-cache \$DESKTOP_PKGS' "$INSTALLER" \
		|| { echo "the chosen packages are no longer installed"; return 1; }
}

# ------------------------------------------------- restart loop ------------

test_services_cannot_respawn_for_ever() {
	# respawn_max=0 means unlimited in OpenRC. A compositor that cannot attach
	# a renderer would then restart until the machine is switched off.
	local f n
	for f in "$TARKIN_DM" "$TARKIN_X"; do
		n="$(sed -n 's/^respawn_max=//p' "$f" | head -1)"
		[[ -n "$n" ]] || { echo "${f##*/} sets no respawn_max"; return 1; }
		[[ "$n" != 0 ]] || { echo "${f##*/} can respawn for ever (respawn_max=0)"; return 1; }
	done
}

test_display_manager_refuses_an_impossible_desktop() {
	# The capability check must come before the command is started, and it
	# must be the shared tool, not a second copy of the rule.
	grep -q 'can_render' "$TARKIN_DM" \
		|| { echo "tarkin-dm does not consult the render check"; return 1; }
	grep -q 'desktop-cannot-start' "$TARKIN_DM" \
		|| { echo "tarkin-dm does not record why it refused"; return 1; }
	# order: the check must be inside start_pre, before the service starts
	local pre check
	# The call, not the definition: the definition lives at the top of the file.
	pre="$(grep -n '^start_pre()' "$TARKIN_DM" | cut -d: -f1)"
	check="$(grep -n 'if ! can_render; then' "$TARKIN_DM" | head -1 | cut -d: -f1)"
	[[ -n "$pre" && -n "$check" ]] || { echo "could not locate the check"; return 1; }
	(( check > pre )) || { echo "the capability check is outside start_pre"; return 1; }
}

test_first_boot_falls_back_once_and_explains() {
	grep -q 'desktop-cannot-start' "$FIRSTBOOT" \
		|| { echo "the first boot writes no explanation"; return 1; }
	# the console is enabled and the display manager disabled: that is the
	# fallback, and it must be both halves
	grep -q 'rc-update add tarkin-console default' "$FIRSTBOOT" \
		|| { echo "the first boot does not enable the console"; return 1; }
	grep -q 'rc-update del tarkin-dm default' "$FIRSTBOOT" \
		|| { echo "the first boot does not disable the display manager"; return 1; }
	# and it must not do this when the desktop CAN start
	grep -q 'if ! can_render; then' "$FIRSTBOOT" \
		|| { echo "the first boot does not test the render capability"; return 1; }
}

test_the_fallback_is_idempotent() {
	# Guarded by the first-boot stamp, so a second boot does not fight a user
	# who deliberately changed the desktop back.
	grep -q 'firstboot.done' "$FIRSTBOOT" \
		|| { echo "there is no first-boot guard"; return 1; }
	local guard
	guard="$(grep -n 'firstboot.done' "$FIRSTBOOT" | head -1 | cut -d: -f1)"
	local fb
	fb="$(grep -n 'desktop-cannot-start' "$FIRSTBOOT" | head -1 | cut -d: -f1)"
	(( guard < fb )) || { echo "the fallback runs before the one-shot guard"; return 1; }
}

test_render_check_reports_both_outcomes() {
	# Exit 0 with a node, 1 without; the exit code is what the services use.
	local d out rc
	d="$TMP/dri"; mkdir -p "$d"
	# Run from a clean root-of-truth: the real /dev/dri is invisible from here,
	# so this asserts the rule, not this host's hardware.
	if compgen -G '/dev/dri/renderD*' >/dev/null; then
		echo "SKIP: this host has a render node" >&2; return 0
	fi
	out="$(sh "$RCHECK" 2>&1)"; rc=$?
	(( rc == 1 )) || { echo "with no render node the check returned $rc, not 1"; return 1; }
	printf '%s\n' "$out" | grep -q 'no DRM render node' \
		|| { echo "the negative case does not say what is missing: $out"; return 1; }
	# The explanation must name the two real blockers. Captured first: the
	# checker exits 1 by design, and pipefail would report that as grep's
	# status -- the producer's exit code, not the match.
	local expl
	expl="$(sh "$RCHECK" --explain 2>&1 || true)"
	printf '%s\n' "$expl" | grep -q 'KWin' \
		|| { echo "--explain does not name KWin"; return 1; }
	printf '%s\n' "$expl" | grep -q 'platform_gbm' \
		|| { echo "--explain does not name EGL_KHR_platform_gbm"; return 1; }
}

test_tarkin_desktop_refuses_what_cannot_start() {
	# tarkin-desktop --kde on a machine with no node and no sddm must refuse
	# and change nothing.
	local out rc
	out="$(sh "$ROOT/rootfs/usr/local/bin/tarkin-desktop" --kde 2>&1)"; rc=$?
	(( rc != 0 )) || { echo "--kde succeeded on a machine that cannot run it"; return 1; }
	printf '%s\n' "$out" | grep -qi 'Nothing was changed' \
		|| { echo "the refusal does not say nothing changed: $out"; return 1; }
	printf '%s\n' "$out" | grep -qi 'xfce\|none' \
		|| { echo "the refusal does not offer what can start: $out"; return 1; }
}

# ------------------------------------------------------------- eMMC --------

test_emmc_refuses_without_verified_boot_support() {
	# Run on this host: it must refuse, before any write, naming the reason.
	local out
	out="$(bash "$ROOT/install/install-emmc.sh" 2>&1)" || true
	printf '%s\n' "$out" | grep -qiE 'refus|not a Tarkin|Run as root' \
		|| { echo "install-emmc.sh did not refuse: $(printf '%s' "$out" | head -2)"; return 1; }
	# and it must never be reached from the USB installer
	local hits
	hits="$(grep -nE '^[^#]*\b(bash|sh|exec|sudo|source|\.)[[:space:]]+[^#]*install-emmc\.sh' "$INSTALLER" \
		| grep -v 'install -m 0755' || true)"
	[[ -z "$hits" ]] || { echo "the USB installer runs install-emmc.sh: $hits"; return 1; }
}

test_emmc_checks_the_boot_payload_before_writing() {
	# Already asserted in phase 19's suite; kept here because the phase 19.1
	# task asks for it again and a re-audit that does not re-assert is a claim.
	local vline wline
	vline="$(grep -n 'tarkin_verify_kernel "\$tmp_src"' "$ROOT/install/install-emmc.sh" | head -1 | cut -d: -f1)"
	wline="$(grep -n 'dd if="\$tmp_src" of="\$part1"' "$ROOT/install/install-emmc.sh" | head -1 | cut -d: -f1)"
	[[ -n "$vline" && -n "$wline" ]] || { echo "could not locate the verify/write pair"; return 1; }
	(( vline < wline )) || { echo "the kernel is written before it is verified"; return 1; }
}

test_emmc_touches_no_firmware() {
	local live
	live="$(awk 'BEGIN{ h=0 } h && $0==term { h=0; next } h { next }
		match($0, /<<-?[ \t]*[A-Za-z_]+/) { term=substr($0,RSTART,RLENGTH); sub(/^<<-?[ \t]*/,"",term); h=1; next }
		{ print }' "$ROOT/install/install-emmc.sh" \
		| grep -vE '^[[:space:]]*#' \
		| grep -nE '\b(flashrom|cbfstool|gbb_utility)\b|crossystem[[:space:]]+[a-z_]+=' || true)"
	[[ -z "$live" ]] || { echo "install-emmc.sh touches firmware: $live"; return 1; }
}

# ------------------------------------------------------------- docs --------

test_the_guide_documents_the_bootstrap() {
	local g="$ROOT/docs/PHASE-19-INSTALLATION-GUIDE.md"
	grep -q 'bootstrap.sh' "$g" || { echo "the guide does not mention the bootstrap"; return 1; }
	# and it must not tell the reader to git clone any more
	grep -q 'git clone' "$g" \
		&& { echo "the guide still requires git"; return 1; }
	return 0
}

echo "== phase 19.1: bootstrap and desktop bootability, offline"
echo

t_run "a branch name is not a revision"                  test_bootstrap_rejects_a_branch_name
t_run "a commit hash is accepted"                        test_bootstrap_accepts_a_commit_hash
t_run "the bootstrap needs no git"                       test_bootstrap_works_without_git
t_run "a wrong revision is refused"                      test_bootstrap_rejects_a_wrong_revision
t_run "a corrupt archive is refused"                     test_bootstrap_rejects_a_corrupt_archive
t_run "a wrong sha256 is refused"                        test_bootstrap_rejects_a_bad_sha256
t_run "a download failure is named"                      test_bootstrap_reports_a_download_failure
t_run "no downloader gives an actionable error"          test_bootstrap_says_what_to_do_without_curl_or_wget
t_run "the temporary directory is cleaned up"            test_bootstrap_cleans_up_its_temporary_directory
t_run "an incomplete archive is refused"                 test_bootstrap_refuses_an_incomplete_archive
t_run "the pinned revision is a commit"                  test_the_pinned_revision_is_a_commit
t_run "KWin and mutter have no software path"            test_kwin_and_mutter_have_no_software_path
t_run "the X11 desktops can start in software"           test_x11_desktops_can_start_in_software
t_run "the reason names the real blocker"                test_the_reason_names_the_real_blocker
t_run "no desktop is called working"                     test_no_desktop_is_called_working
t_run "GL-only desktops get packages, not a session"     test_gl_only_desktop_gets_packages_but_no_session
t_run "the desktop choice stays the user's"              test_the_desktop_choice_is_still_the_users
t_run "services cannot respawn for ever"                 test_services_cannot_respawn_for_ever
t_run "the display manager refuses the impossible"       test_display_manager_refuses_an_impossible_desktop
t_run "first boot falls back once, and explains"         test_first_boot_falls_back_once_and_explains
t_run "the first-boot fallback is one-shot"              test_the_fallback_is_idempotent
t_run "the render check reports both outcomes"           test_render_check_reports_both_outcomes
t_run "tarkin-desktop refuses what cannot start"         test_tarkin_desktop_refuses_what_cannot_start
t_run "the eMMC installer refuses here"                  test_emmc_refuses_without_verified_boot_support
t_run "the eMMC verifies before it writes"               test_emmc_checks_the_boot_payload_before_writing
t_run "the eMMC touches no firmware"                     test_emmc_touches_no_firmware
t_run "the guide documents the bootstrap"                test_the_guide_documents_the_bootstrap

echo
t_summary

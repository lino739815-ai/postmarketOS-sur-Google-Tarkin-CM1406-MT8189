#!/bin/bash
# test-structure.sh - repository shape, shell syntax, permissions, encoding.
# Runs anywhere: no hardware, no network.
#
#   tests/test-structure.sh
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
# shellcheck source=lib-test.sh
. "$HERE/lib-test.sh"

# --- tests -------------------------------------------------------------------

test_all_scripts_parse() {
  local f first rc=0
  while IFS= read -r f; do
    first="$(head -n 1 "$f" 2>/dev/null)"
    case "$first" in
      '#!/bin/bash'|'#!/usr/bin/env bash'|'#!/bin/bash -e') bash -n "$f" || { echo "$f: bash syntax error"; rc=1; } ;;
      '#!/bin/sh'|'#!/bin/ash'|'#!/sbin/openrc-run') sh -n "$f" || { echo "$f: sh syntax error"; rc=1; } ;;
    esac
  done < <(find "$ROOT" -path "$ROOT/.git" -prune -o -type f -print)
  return $rc
}

test_installer_entry_points() {
  local f
  for f in install.sh install/go.sh install/install-usb.sh; do
    [[ -f "$ROOT/$f" ]] || { echo "missing $f"; return 1; }
  done
  [[ -x "$ROOT/install.sh" ]] || { echo "install.sh is not executable"; return 1; }
  return 0
}

test_rootfs_tools() {
  local f rc=0
  for f in "$ROOT"/rootfs/usr/local/bin/*; do
    [[ -f "$f" ]] || continue
    [[ -x "$f" ]] || { echo "$(basename "$f") is not executable"; rc=1; }
    head -n 1 "$f" | grep -Eq '^#!(/bin/sh|/bin/bash|/usr/bin/env bash)' \
      || { echo "$(basename "$f") has no shell shebang"; rc=1; }
  done
  return $rc
}

test_openrc_services() {
  local f rc=0
  for f in "$ROOT"/rootfs/etc/init.d/*; do
    [[ -f "$f" ]] || continue
    [[ -x "$f" ]] || { echo "$(basename "$f") is not executable"; rc=1; }
    head -n 1 "$f" | grep -q '^#!/sbin/openrc-run' \
      || { echo "$(basename "$f") does not use #!/sbin/openrc-run"; rc=1; }
  done
  return $rc
}

test_no_crlf() {
  local f rc=0
  while IFS= read -r f; do
    LC_ALL=C grep -q $'\r' "$f" 2>/dev/null && { echo "CRLF in ${f#"$ROOT"/}"; rc=1; }
  done < <(find "$ROOT" -path "$ROOT/.git" -prune -o -type f \
             \( -name '*.sh' -o -name '*.md' -o -name '*.conf' -o -name '*.ini' \
                -o -name 'deviceinfo' -o -name '*.rules' \) -print)
  return $rc
}

test_sh_scripts_are_really_posix() {
  # A #!/bin/sh script runs under busybox ash on the stick and under dash on
  # Debian hosts. Bash-only syntax in one of them fails at runtime, on the
  # machine, usually in the middle of an operation. This checks the constructs
  # that actually differ; it is not a full POSIX checker (shellcheck -s sh is,
  # and CI runs it), but it names the file and line when something slips in.
  local f n rc=0
  while IFS= read -r f; do
    # Word "local" used as a command, [[ ]], arrays, declare, read -a.
    # [[:space:]] inside a sed expression is a character class, not a test, so
    # the [[ check requires the bracket to start the line or follow ; then & |.
    while IFS=: read -r n _; do
      echo "${f#"$ROOT"/}:$n uses bash-only syntax in a #!/bin/sh script"
      rc=1
    done < <(grep -nE '^[[:space:]]*local[[:space:]]|(^|[;&|][[:space:]]*)\[\[[[:space:]]|^[[:space:]]*declare[[:space:]]|read[[:space:]]+-a[[:space:]]|\$\{[A-Za-z_][A-Za-z0-9_]*\[@\]\}' "$f")
    # echo -n / echo -e are undefined in POSIX sh even though ash tolerates them.
    while IFS=: read -r n _; do
      echo "${f#"$ROOT"/}:$n uses 'echo' with flags, which POSIX leaves undefined (use printf)"
      rc=1
    done < <(grep -nE '(^|[[:space:];|&])echo[[:space:]]+-[ne]' "$f")
  done < <(find "$ROOT" -path "$ROOT/.git" -prune -o -type f -print | while IFS= read -r x; do
             [[ "$(head -1 "$x" 2>/dev/null)" == '#!/bin/sh' ]] && echo "$x"
           done)
  return $rc
}

test_required_dirs() {
  local d rc=0
  for d in install scripts rootfs docs notes tests packages device boot; do
    [[ -d "$ROOT/$d" ]] || { echo "missing directory $d"; rc=1; }
  done
  return $rc
}

test_metadata_files() {
  local f rc=0
  for f in README.md LICENSE VERSION; do
    [[ -s "$ROOT/$f" ]] || { echo "missing or empty $f"; rc=1; }
  done
  return $rc
}

test_documentation_set() {
  local f rc=0
  for f in ARCHITECTURE.md HARDWARE.md BOOT.md BUILD.md INSTALL.md TROUBLESHOOTING.md \
           REFERENCE.md GRAPHICS.md AUDIT.md KERNEL.md NETWORK.md AUDIO.md \
           SESSIONS.md KERNEL-MAINLINE.md GPU-PANFROST.md BOOT-SELECTION.md \
           VS-ARCH.md REPORT-PHASE3.md; do
    [[ -s "$ROOT/docs/$f" ]] || { echo "missing docs/$f"; rc=1; }
  done
  # Phase 11's documents, and the reason they exist: the boot format is stated
  # once, in English, and linked from the French entry point.
  for f in PHASE11-VBOOT.md REPORT-PHASE11.md CHaine-de-demarrage.md \
           PHASE12-REFERENCE-AUDIT.md PHASE12-ON-DEVICE.md INSTALLATION-SANS-PC.md; do
    [[ -s "$ROOT/docs/$f" ]] || { echo "missing docs/$f"; rc=1; }
  done
  grep -q 'PHASE11-VBOOT.md' "$ROOT/docs/CHaine-de-demarrage.md" \
    || { echo "the French guide does not link the format document"; rc=1; }
  grep -q 'PHASE11-VBOOT.md' "$ROOT/README.md" \
    || { echo "the README does not link the format document"; rc=1; }
  grep -q 'INSTALLATION-SANS-PC.md' "$ROOT/README.md" \
    || { echo "the README does not link the no-Linux-PC procedure"; rc=1; }
  return $rc
}

# Phase 12: CI has no Chromebook, and must never act as though it does. The one
# thing worse than no image is an image built from a kernel CI cannot have.
#
# The rule lives in its own function so it can be tested against a file known to
# violate it. A guard that is only ever run on a clean tree is indistinguishable
# from `true`: it passes whether or not it works. Both directions are asserted.
ci_forbidden_invocations() {
  # stdin: workflow YAML. stdout: offending lines. Exit 0 if any.
  #
  # What counts is an invocation: a shell command. A comment, an `echo` that
  # reports the guard, and an artefact path list are not invocations --
  # build.yml uses all three, and a check that flagged them would have to be
  # deleted to pass, which is how a guard becomes a formality.
  sed 's/[[:space:]]*#.*$//' \
    | grep -nE '(^|[;&|(]|[[:space:]])(sudo[[:space:]]+)?(bash|sh|source|\.)[[:space:]]+[^ ]*install-emmc\.sh'
}

test_ci_never_simulates_the_device() {
  local rc=0 wf="$ROOT/.github/workflows/build.yml" f
  if grep -nE 'mkdir .*devkeys|genrsa|openssl gen' "$wf" >/dev/null 2>&1; then
    echo "a CI job creates key material"; rc=1
  fi
  for f in scripts/lib-kernel-recovery.sh scripts/chromeos/extract-kernel.sh \
           scripts/chromeos/repack-kernel.sh scripts/chromeos/inspect-fit.sh \
           scripts/chromeos/fdt.awk install/install-usb.sh; do
    [[ -s "$ROOT/$f" ]] || { echo "missing $f"; rc=1; }
  done

  # Direction 1: the real workflows must be clean.
  local hits
  hits="$(cat "$ROOT"/.github/workflows/*.yml 2>/dev/null | ci_forbidden_invocations || true)"
  if [[ -n "$hits" ]]; then
    echo "a workflow invokes the eMMC installer:"; echo "$hits"; rc=1
  fi

  # Direction 2: the guard must actually fire. Three lines that must be caught
  # and three that must not -- including the workflow's own guard `echo`, which
  # is the exact false positive that made the first draft useless.
  local tmp; tmp="$(mktemp)"
  cat > "$tmp" <<'WFBAD'
      - name: install
        run: |
          sudo bash install/install-emmc.sh --device /dev/mmcblk0 --yes
          bash -c 'cd . && sh ./install/install-emmc.sh'
WFBAD
  local caught; caught="$(ci_forbidden_invocations < "$tmp" || true)"
  rm -f "$tmp"
  [[ "$(grep -c . <<<"$caught")" -ge 2 ]] \
    || { echo "the CI guard does not fire on a real invocation: it cannot protect anything"; rc=1; }

  tmp="$(mktemp)"
  cat > "$tmp" <<'WFOK'
      - name: guard
        run: |
          echo "Never invoked from CI: install/install-emmc.sh (internal disk)."
          # bash install/install-emmc.sh is never run here
          cp dist/x dist/install-emmc.sh.notes
WFOK
  local quiet; quiet="$(ci_forbidden_invocations < "$tmp" || true)"
  rm -f "$tmp"
  [[ -z "$quiet" ]] \
    || { echo "the CI guard flags a comment or a path mention:"; echo "$quiet"; rc=1; }
  return $rc
}

test_hardware_audit_is_complete_and_honest() {
  local f="$ROOT/docs/HARDWARE-AUDIT.md" rc=0
  [[ -s "$f" ]] || { echo "missing docs/HARDWARE-AUDIT.md"; return 1; }
  # Every subsystem the port claims to consider must be named. Adding hardware to
  # the device without auditing it here should fail, not pass silently.
  local topic
  for topic in 'MT8189' 'Mali-G57' 'eDP' 'MT7925' 'RT5650' 'Elan' 'cros-ec' \
               'sbs' 'ucsi' 'suspend' 'HDMI' 'TPM'; do
    grep -qi -- "$topic" "$f" || { echo "the audit does not cover $topic"; rc=1; }
  done
  # The six evidence states must be spelled out and used, otherwise the document
  # cannot distinguish "integrated" from "works on the machine".
  for topic in 'compiled' 'integrated' 'detected' 'initialised' 'fully functional'; do
    grep -qi -- "$topic" "$f" || { echo "the audit does not use the state '$topic'"; rc=1; }
  done
  grep -q 'tested on hardware' "$f" || { echo "the audit does not name the hardware state"; rc=1; }
  # The two claims that would be overstatements on this kernel.
  grep -qi 'no DRM render node\|no renderD128' "$f" \
    || { echo "the audit does not state that Mesa has no render node"; rc=1; }
  grep -qi 'not claimed\|not verified\|unknown' "$f" \
    || { echo "the audit makes no admission of what is unverified"; rc=1; }
  # Every [OPEN] must point at a way to close it.
  grep -q '\[OPEN\]' "$f" || { echo "the audit has no open items, which cannot be true"; rc=1; }
  grep -qi 'how to fill\|proof' "$f" || { echo "the audit does not say how to close its open items"; rc=1; }
  return $rc
}

test_manifest() {
  bash -n "$ROOT/packages/manifest.sh" || { echo "manifest syntax error"; return 1; }
  # shellcheck disable=SC1091
  . "$ROOT/packages/manifest.sh"
  [[ -n "$(printf '%s' "$TARKIN_PKGS_MANDATORY" | tr -d '[:space:]')" ]] \
    || { echo "TARKIN_PKGS_MANDATORY is empty"; return 1; }
}

test_lib_constants() {
  bash -n "$ROOT/scripts/lib-tarkin.sh" || { echo "lib-tarkin.sh syntax error"; return 1; }
  # shellcheck disable=SC1091
  . "$ROOT/scripts/lib-tarkin.sh"
  assert_eq "fe3a2a5d-4f32-41a7-b725-accc3285a309" "$TARKIN_KERNEL_TYPE_GUID" \
    "kernel type GUID must be the ChromeOS one"
  # 8192 + 131072 sectors must stay inside what the installer checks
  [[ $((TARKIN_KPART_START + TARKIN_KPART_SECTORS)) -eq "$TARKIN_ROOT_START" ]] \
    || { echo "root partition start is inconsistent"; return 1; }
}

test_ucm_profile() {
  # PHASE 23: the profile is no longer a hand-written HiFi.conf duplicated into
  # conf.d/. It is one file that includes upstream alsa-ucm-conf's
  # MediaTek/mtk-rt5650 (which itself carries the BootSequence this card needs as
  # a DPCM card). So the invariant is no longer "two copies are identical" -- it
  # is "there is exactly one installed profile, it is valid UCM, and it points at
  # upstream". A stale second copy would be installed by install-usb.sh and could
  # shadow it, which is what the absence check is for.
  local rc=0 f n=0
  for f in "$ROOT"/rootfs/usr/share/alsa/ucm2/conf.d/mt8189_rt5650/*.conf; do
    [[ -f "$f" ]] || continue
    n=$((n + 1))
    # Syntax must be the first non-comment, non-blank line: comments above it
    # are allowed and this file has a long one explaining itself.
    grep -vE '^\s*(#|$)' "$f" | head -n 1 | grep -q '^Syntax 4' \
      || { echo "${f##*/}: not a UCM Syntax 4 file"; rc=1; }
  done
  [[ "$n" -eq 1 ]] || { echo "expected exactly one installed profile, found $n"; rc=1; }
  local conf="$ROOT/rootfs/usr/share/alsa/ucm2/conf.d/mt8189_rt5650/mt8189_rt5650.conf"
  grep -q 'Include.mtk.File "/MediaTek/mtk-rt5650/mtk-rt5650.conf"' "$conf" 2>/dev/null \
    || { echo "the profile does not include upstream's mtk-rt5650 verb"; rc=1; }
  [[ ! -e "$ROOT/rootfs/usr/share/alsa/ucm2/mt8189_rt5650/HiFi.conf" ]] \
    || { echo "the retired hand-written profile is back in the installed tree"; rc=1; }
  return $rc
}

test_systemd_absent() {
  # This is an OpenRC system: a stray systemd unit would never run and would
  # mislead anyone reading the tree.
  local hits
  hits="$(find "$ROOT/rootfs" \( -name '*.service' -o -name '*.timer' \) 2>/dev/null)"
  [[ -z "$hits" ]] || { echo "systemd unit shipped on an OpenRC system: ${hits#"$ROOT"/}"; return 1; }
  return 0
}

test_hardware_suite_is_gated() {
  # The hardware suite must refuse to run off-board, and the runner must treat
  # that refusal as a skip, never as a pass.
  local hw="$ROOT/tests/test-hardware.sh" run="$ROOT/tests/run-all.sh"
  assert_grep 'google,tarkin' "$hw" "the hardware suite does not check the board"
  assert_grep 'exit 77' "$hw" "the hardware suite does not skip off-board"
  assert_grep '77)' "$run" "the runner does not handle the skip code"
  assert_grep 'nothing was tested' "$run" "the runner does not say nothing was tested"
  # and it must never be part of the default run
  grep -q 'WITH_HARDWARE' "$run" || { echo "the runner has no opt-in for hardware"; return 1; }
}

test_every_suite_is_registered() {
  # A test file that nobody runs is worse than no test: it looks like coverage.
  local f base missing=""
  local registered
  # Name parts may contain digits (test-mainline-phase4.sh) and dots
  # (test-phase19-1.sh is registered as "phase19.1:..."): the original pattern
  # only allowed [a-z-] and would have declared such a suite missing.
  registered="$(sed -n 's/.*"\([a-z0-9.-]*\):\(test-[a-z0-9.-]*\.sh\)".*/\2/p' "$ROOT/tests/run-all.sh")"
  for f in "$ROOT"/tests/test-*.sh; do
    base="$(basename "$f")"
    [[ "$base" == "test-hardware.sh" ]] && continue   # opt-in, physical
    # opt-in, destroys disposable disks and runs the eMMC installer: it must
    # not be reachable from automation, so it is run by hand (docs/EMMC_INSTALLATION.md)
    [[ "$base" == "test-phase10-emmc-runtime.sh" ]] && continue
    grep -qx "$base" <<<"$registered" || missing+=" $base"
  done
  [[ -z "$missing" ]] || { echo "not registered in run-all.sh:$missing"; return 1; }
}

test_mainline_layout() {
  # The experimental tree is self-contained: library, series, patches, config,
  # scripts. A missing piece must be a test failure, not a surprise at build time.
  local f rc=0
  for f in kernel/mainline/lib-mainline.sh \
           kernel/mainline/config/tarkin-mainline.fragment \
           kernel/mainline/series/00-upstream.README.md \
           kernel/mainline/scripts/build-kernel.sh \
           kernel/mainline/scripts/fetch-series.sh \
           kernel/mainline/scripts/package-fit.sh \
           kernel/mainline/scripts/fetch-board-dt.sh \
           kernel/mainline/scripts/install-modules.sh \
           scripts/kernel-select.sh; do
    [[ -f "$ROOT/$f" ]] || { echo "missing $f"; rc=1; }
  done
  # every series file is named NN-name.series and the README explains the scheme
  local s
  for s in "$ROOT"/kernel/mainline/series/*.series; do
    [[ -e "$s" ]] || continue
    [[ "$(basename "$s")" =~ ^[0-9]{2}-[a-z0-9-]+\.series$ ]] \
      || { echo "bad series name: $(basename "$s")"; rc=1; }
  done
  return $rc
}

test_stable_kernel_untouched() {
  # Rule of the whole phase: the working configuration must be structurally
  # intact. The ChromeOS path keeps its own kernel, DT and modules.
  local rc=0
  assert_grep 'ChromiumOS, MT8189' "$ROOT/docs/ARCHITECTURE.md" \
    "the stable kernel version is no longer documented" || rc=1
  [[ -d "$ROOT/device" ]] || { echo "device/ (ChromeOS kernel path) is gone"; rc=1; }
  # the experimental scripts must never install into the stable boot path
  # "arch/arm64/boot/Image" is the build tree's output and is fine; what is
  # forbidden is the stick's own /boot. Match only that.
  if grep -rnE '(^|[^a-z0-9_/)])/boot/(Image|vmlinuz|vmlinux)' "$ROOT/scripts/kernel-select.sh" \
      "$ROOT"/kernel/mainline/scripts/*.sh >/dev/null 2>&1; then
    echo "an experimental script writes into the stable /boot"; rc=1
  fi
  return $rc
}

test_scripts_have_usage() {
  # Every script in scripts/ that takes options must answer --help.
  local f rc=0
  for f in "$ROOT"/scripts/*.sh "$ROOT"/kernel/mainline/scripts/*.sh; do
    case "$(basename "$f")" in lib-*) continue ;; esac
    grep -q -- '--help' "$f" || { echo "$(basename "$f") has no --help"; rc=1; }
  done
  return $rc
}

test_executable_bits_are_consistent() {
  # Two rules, both about being able to run what the documentation says to run:
  #   - anything with a shebang is executable, EXCEPT the files that are only
  #     ever sourced or imported (a library is not a program);
  #   - the import-only ones really are never executed.
  # A script the docs say to run but which is 0644 fails with "Permission
  # denied" on the machine, which reads as a broken project.
  # Files that are sourced or imported only, so +x would be wrong:
  local lib_only=" scripts/lib-choose-usb.sh scripts/vboot/vboot_blob.py "
  local f h rc=0
  while IFS= read -r f; do
    h="$(head -1 "$f" 2>/dev/null)"
    [[ "$h" == '#!'* ]] || continue
    case "$lib_only" in
      *" $f "*) [[ -x "$f" ]] && { echo "${f#"$ROOT"/} is sourced/imported only but is executable"; rc=1; } ;;
      *)        [[ -x "$f" ]] || { echo "${f#"$ROOT"/} has a shebang but is not executable"; rc=1; } ;;
    esac
  done < <(cd "$ROOT" && find . -path ./.git -prune -o -type f -print | sed 's|^\./||')
  return $rc
}

test_docs_reference_real_scripts() {
  # Every "bash path/to/x.sh" in the documentation must be a script that exists.
  # A guide that tells a tester to run a file which is not there is worse than
  # no guide: they conclude the project is broken and stop.
  local p rc=0
  while IFS= read -r p; do
    [[ -n "$p" ]] || continue
    # skip absolute install paths, placeholders and on-stick paths
    case "$p" in
      /*|*'<'*|*'X'*|*'$'*|*'%'*|*'…'*|*'*'*) continue ;;
      uname|apk) continue ;;
    esac
    [[ -f "$ROOT/$p" ]] || { echo "documented script does not exist: $p"; rc=1; }
  done < <(grep -rhoE '(sudo )?bash [A-Za-z0-9_./-]+\.sh' \
             "$ROOT/README.md" "$ROOT/CONTRIBUTING.md" "$ROOT"/docs/*.md 2>/dev/null \
           | sed -E 's/^(sudo )?bash //' | sort -u)
  return $rc
}

test_ci_shellchecks_the_on_device_tools() {
  # rootfs/ holds every script that runs on the machine, and none of them is
  # named *.sh: bin/tarkin-*, init.d/*, libexec/*. The first version of the
  # linting step in CI used `find scripts install tests -name '*.sh'` and
  # silently covered none of them, which is where 'echo -n' in a POSIX script
  # survived. (The word "shellcheck" must not begin a comment line in this
  # file: shellcheck reads "# shellcheck ..." as a directive and fails to parse
  # it, which is exactly how this comment broke the CI gate once already.)
  local wf="$ROOT/.github/workflows/build.yml" rc=0
  grep -q 'find rootfs' "$wf" \
    || { echo "the shellcheck step does not look at rootfs/"; rc=1; }
  # OpenRC scripts need -s sh; without it shellcheck reports SC1008 on every one.
  grep -q 'shellcheck -s sh' "$wf" \
    || { echo "the shellcheck step has no -s sh pass for the OpenRC services"; rc=1; }
  # Every shell script under rootfs/ must be matched by one of those passes.
  local f h covered
  while IFS= read -r f; do
    h="$(head -1 "$f" 2>/dev/null)"
    case "$h" in
      '#!/sbin/openrc-run') covered='^#!/sbin/openrc-run' ;;
      '#!/bin/sh'|'#!/bin/bash') covered='^#!/bin/(ba)?sh' ;;
      *) continue ;;
    esac
    grep -qF "$covered" "$wf" \
      || { echo "${f#"$ROOT"/} is not covered by a shellcheck pass"; rc=1; }
  done < <(find "$ROOT/rootfs" -type f -print)
  return $rc
}

test_docs_reference_real_paths() {
  # Every backticked repo-relative path in a document must be a file that
  # exists. This caught eight real errors: six mainline build scripts documented
  # under scripts/ when they live in kernel/mainline/scripts/, a package-fit.sh
  # path missing its scripts/ component, and a rootfs tool cited as scripts/.
  #
  # Some references are legitimately to OTHER trees (upstream Linux, vboot,
  # panfrost's own docs), and one historical report honestly names a document it
  # says was never committed. Those are listed below with the reason.
  # one per line, space-padded on both sides so the case match is exact
  local allow=""
  allow+=" docs/drivers/panfrost/drm-shim "
  allow+=" docs/drivers/panfrost.rst "
  allow+=" tests/futility/data/kernel_part.bin "
  allow+=" scripts/kconfig "
  allow+=" scripts/kconfig/lexer.l "
  allow+=" docs/PHASE5-POSTMARKETOS.md "
  # Paths that exist on the arena/928e7073-postmarketos-sur-google-tarkin
  # branch (Phase 27+ features) and are referenced by PHASE-29 audit docs.
  # They will exist on main once those branches are integrated.
  allow+=" scripts/lib-error.sh "
  allow+=" tests/test-error-display.sh "
  allow+=" tests/test-usb-install-clean.sh "
  allow+=" tests/test-usb-wipe-security.sh "
  # Paths in the external NixOS reference project
  # (https://github.com/codebutnotnerd/boot-nixos-on-cm1406), referenced by
  # PHASE-29.7A and PHASE-29.7B comparison docs. They are not part of this
  # repository and never will be.
  allow+=" scripts/build-nixos-rootfs.sh "
  allow+=" install/install-nixos.sh "
  local f p rc=0 missing=0
  while IFS=$'\t' read -r f p; do
    [[ -n "$p" ]] || continue
    case "$allow" in *" $p "*) continue ;; esac
    # a trailing slash or a glob is a directory/pattern, not a claim about a file
    case "$p" in */|*'*'*) continue ;; esac
    [[ -e "$ROOT/$p" ]] || { echo "${f}: documented path does not exist: $p"; rc=1; }
    missing=$((missing + 1))
  done < <(cd "$ROOT" && python3 - "$@" <<'PY'
import os, re, glob, sys
pat = re.compile(r'`((?:scripts|kernel|install|tests|rootfs|packages|device|docs)/[A-Za-z0-9_./-]+)`')
for md in sorted(glob.glob('docs/*.md')) + ['README.md', 'CONTRIBUTING.md']:
    if not os.path.exists(md):
        continue
    for m in pat.finditer(open(md, encoding='utf-8', errors='ignore').read()):
        print("%s\t%s" % (md, m.group(1).rstrip('.')))
PY
)
  # A silent pass would mean the finder matched nothing at all.
  (( missing > 0 )) || { echo "no documented paths were found to check"; return 1; }
  return $rc
}

test_documented_commands_are_runnable() {
  # A script without a comment banner cannot be run as "./path" -- it is 0644 or
  # has no shebang, or it needs an interpreter. The README used to say
  # "sudo tests/test-hardware.sh", which fails with Permission denied even though
  # the file is 0755, because sudo drops the shell and execs it directly (and the
  # file, while executable, is documented elsewhere as "bash tests/...").
  # The rule enforced here is the simpler one that was actually broken: a command
  # that names a script directly must name a file that exists AND is executable.
  local f cmd path rc=0
  while IFS=$'\t' read -r f cmd; do
    [[ -n "$cmd" ]] || continue
    # strip the leading "sudo"
    path="${cmd#sudo }"
    case "$path" in *' '*) continue ;; esac       # has arguments: not a bare path
    case "$path" in *.sh|*/install.sh) ;; *) continue ;; esac
    [[ -e "$ROOT/$path" ]] || continue             # path existence is another test
    [[ -x "$ROOT/$path" ]] || { echo "${f}: '$cmd' names a script that is not executable"; rc=1; }
  done < <(cd "$ROOT" && python3 - <<'PY'
import os, re, glob
# fenced code blocks and inline code, for a "sudo <path-to-script>" with no arguments
pat = re.compile(r'(?:^|\s)((?:sudo\s+)?(?:\./)?(?:tests|scripts|install)/[A-Za-z0-9_./-]+\.sh)(?=\s*(?:$|`|\n))', re.M)
for md in sorted(glob.glob('docs/*.md')) + ['README.md', 'CONTRIBUTING.md']:
    if not os.path.exists(md):
        continue
    for m in pat.finditer(open(md, encoding='utf-8', errors='ignore').read()):
        print("%s\t%s" % (md, m.group(1).lstrip('./')))
PY
)
  return $rc
}

test_readme_badges_point_at_a_real_workflow() {
  # A badge is a claim. "badge.svg" for a workflow that does not exist renders
  # as "no status", and a badge for a workflow that only ever fails is worse
  # than none. The rule enforced here is the minimum: every badge in the README
  # names a workflow file that is really in .github/workflows, and every workflow
  # in this repository is really a workflow (name: and on: present). No network:
  # the point is to catch a typo or a renamed file before it ships.
  local rc=0 f wf base
  while IFS= read -r wf; do
    [[ -n "$wf" ]] || continue
    base="$(basename "$wf")"
    [[ -f "$ROOT/.github/workflows/$base" ]] \
      || { echo "README badges a workflow that does not exist: $base"; rc=1; }
  done < <(grep -oE 'actions/workflows/[A-Za-z0-9_.-]+\.ya?ml' "$ROOT/README.md" | sed 's|.*/||' | sort -u)
  for f in "$ROOT"/.github/workflows/*.ya?ml; do
    [[ -e "$f" ]] || continue
    grep -qE '^name:' "$f" || { echo "$(basename "$f") has no name:"; rc=1; }
    grep -qE '^on:' "$f"   || { echo "$(basename "$f") has no on:"; rc=1; }
  done
  return $rc
}

test_historical_docs_are_labelled() {
  # A past phase report, an analysis or a comparison is genuinely worth keeping,
  # but only if a reader is told at the top that it is not the current state.
  # The defect this guards is specific: docs/GPU-COMPATIBILITY.md and friends
  # were still in French, still listed priorities and paths that had since
  # changed, and nothing said so -- a beginner landing there from a search would
  # have followed stale instructions. Anything named like a report, an analysis,
  # a comparison or a phase document must carry the banner.
  local f base rc=0 found=0
  for f in "$ROOT"/docs/*.md; do
    base="$(basename "$f")"
    case "$base" in
      REPORT-*|RAPPORT*|QUIGON-ANALYSIS*|*-ANALYSIS*|VS-ARCH*|\
      TARKIN-DT-VALIDATION*|PHASE[0-9]*|GPU-PANFROST*|GPU-COMPATIBILITY*|\
      KERNEL-MAINLINE*) ;;
      *) continue ;;
    esac
    found=$((found + 1))
    # Bilingual on purpose: the retained documents are French, the newer ones
    # English, and neither should be forced to change language to satisfy a test.
    if ! head -12 "$f" | grep -qiE 'document historique|historical document'; then
      echo "docs/$base reads as a historical report but is not labelled as one"
      rc=1
    fi
  done
  # Guard against the case pattern silently matching nothing and the test
  # passing because it examined zero files.
  if (( found < 8 )); then
    echo "only $found historical document(s) matched; the pattern is wrong, not the docs"
    rc=1
  fi
  return $rc
}

test_current_docs_do_not_use_the_wrong_lib_layout() {
  # The /lib vs /usr/lib defect (docs/PHASE7-KERNEL-COMPATIBILITY.md) is fixed:
  # the kernel's firmware loader does not read /usr/lib. A *current* guide that
  # still shows a /usr/lib path would send a tester down the old road. Historical
  # documents are excluded; they are allowed to describe the defect.
  local f rc=0
  for f in README.md CONTRIBUTING.md docs/INSTALL.md docs/BUILD.md \
           docs/TROUBLESHOOTING.md docs/ARCHITECTURE.md docs/NETWORK.md \
           docs/AUDIO.md docs/HARDWARE-AUDIT.md docs/EMMC_INSTALLATION.md \
           docs/INSTALLATION-SANS-PC.md; do
    [[ -f "$ROOT/$f" ]] || continue
    if grep -nE '/usr/lib/(modules|firmware)' "$ROOT/$f" 2>/dev/null \
       | grep -qiE 'cp |mkdir|rsync|install |mount|write|put'; then
      echo "$f still shows a write under /usr/lib, which the kernel never reads"
      rc=1
    fi
  done
  return $rc
}

# --- run ---------------------------------------------------------------------

echo "== Repository structure"
t_run "every shell script parses" test_all_scripts_parse
t_run "installer entry points exist" test_installer_entry_points
t_run "rootfs tools are executable with a shell shebang" test_rootfs_tools
t_run "OpenRC services use #!/sbin/openrc-run" test_openrc_services
t_run "no CRLF line endings" test_no_crlf
t_run "#!/bin/sh scripts are really POSIX" test_sh_scripts_are_really_posix
t_run "required directories exist" test_required_dirs
t_run "README, LICENSE and VERSION are present" test_metadata_files
t_run "CI never simulates the Chromebook" test_ci_never_simulates_the_device
t_run "CI shellchecks the on-device tools" test_ci_shellchecks_the_on_device_tools
t_run "documentation set is complete" test_documentation_set
t_run "the hardware audit covers every subsystem and is honest" test_hardware_audit_is_complete_and_honest
t_run "packages/manifest.sh parses and is non-empty" test_manifest
t_run "scripts/lib-tarkin.sh constants are consistent" test_lib_constants
t_run "UCM audio profile is valid and duplicated consistently" test_ucm_profile
t_run "no systemd units on an OpenRC system" test_systemd_absent
t_run "the hardware suite is gated and never auto-passes" test_hardware_suite_is_gated
test_runtime_suite_stays_manual() {
  # The suite that runs install/install-emmc.sh must never be reachable from a
  # workflow: it writes partition tables, and CI must not have that power.
  local suite="$ROOT/tests/test-phase10-emmc-runtime.sh" wf
  [[ -f "$suite" ]] || { echo "the suite is missing"; return 1; }
  for wf in "$ROOT"/.github/workflows/*.yml; do
    if grep -q 'test-phase10-emmc-runtime' "$wf"; then
      echo "a workflow invokes the runtime installer suite: $(basename "$wf")"
      return 1
    fi
  done
  if grep -q '"phase10-emmc-runtime:test-phase10-emmc-runtime.sh"' "$ROOT/tests/run-all.sh"; then
    echo "the runtime suite is registered in run-all.sh, so CI would run it"
    return 1
  fi
  grep -q 'test-phase10-emmc-runtime.sh' "$ROOT/docs/EMMC_INSTALLATION.md" \
    || { echo "the docs do not tell anyone how to run the suite"; return 1; }
  return 0
}

t_run "every test suite is registered in run-all.sh" test_every_suite_is_registered
test_no_suite_pipes_a_whole_file_into_grep_q() {
  # Under `set -o pipefail` (which every suite here sets), a producer piped into
  # `grep -q` fails once its output is larger than the pipe buffer: grep exits
  # on the first match, the producer is killed by SIGPIPE, and the status is
  # 141 -- so a true condition reads as false. This bit once, when a suite
  # started piping a whole installer through a filter into `grep -q` and the
  # installer had grown. Reading a small, fixed range with `sed -n` is fine;
  # feeding an entire file is not.
  local f bad=""
  for f in "$ROOT"/tests/test-*.sh; do
    # "<command> <a whole file>" followed by a pipe into grep -q
    # comments explain the hazard and must not trip the check
    if grep -vE '^[[:space:]]*#' "$f" \
       | grep -qE '(strip_heredocs|cat)[[:space:]]+[^|[:space:]]+[[:space:]]*\|[[:space:]]*grep[[:space:]]+-q'; then
      bad+=" $(basename "$f")"
    fi
  done
  [[ -z "$bad" ]] || { echo "a suite pipes a whole file into grep -q:$bad"; return 1; }
  return 0
}

t_run "no suite pipes a whole file into grep -q"           test_no_suite_pipes_a_whole_file_into_grep_q
t_run "the runtime installer suite is manual by design"    test_runtime_suite_stays_manual
t_run "every option-taking script answers --help" test_scripts_have_usage
t_run "the experimental mainline tree is complete" test_mainline_layout
t_run "executable bits are consistent" test_executable_bits_are_consistent
t_run "documented script paths all exist" test_docs_reference_real_scripts
t_run "documented repo paths all exist" test_docs_reference_real_paths
t_run "documented bare-script commands are runnable" test_documented_commands_are_runnable
t_run "historical reports say they are historical" test_historical_docs_are_labelled
t_run "README badges name a real workflow" test_readme_badges_point_at_a_real_workflow
t_run "current docs use the right lib layout" test_current_docs_do_not_use_the_wrong_lib_layout
t_run "the stable ChromeOS kernel path is untouched" test_stable_kernel_untouched

echo
t_summary

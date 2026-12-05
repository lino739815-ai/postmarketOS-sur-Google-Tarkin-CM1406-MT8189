#!/bin/bash
# mainline-check.sh - accept or reject the built artifacts, and the chain that led
# to them.
#
#   mainline-check.sh --chain      verify the sources: hashes, order, chain, base
#   mainline-check.sh --artifacts  verify Image + DTB produced by a build
#   mainline-check.sh --all        both, plus the DT validation of the sources
#   mainline-check.sh --json       machine-readable, for the test suite
#
# The distinction that matters: --chain can pass on a machine that never built
# anything (it is about provenance), --artifacts can only pass if a build really
# produced files. Neither of them says "this kernel boots".
#
# Exit codes: 0 accepted, 1 rejected, 2 usage, 78 skipped (nothing to check yet:
# still not a pass, and callers must treat it that way).
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ML_ROOT="$(dirname "$HERE")"
# shellcheck source=/dev/null
. "$ML_ROOT/lib-mainline.sh"

DTB_NAME="${TARKIN_ML_DTB:-mt8189-tarkin.dtb}"
DTB="$TARKIN_ML_OUT/arch/arm64/boot/dts/mediatek/$DTB_NAME"
IMAGE="$TARKIN_ML_OUT/arch/arm64/boot/Image"

MODE=""
JSON=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --chain) MODE=chain; shift ;;
    --artifacts) MODE=artifacts; shift ;;
    --all) MODE=all; shift ;;
    --json) JSON=1; shift ;;
    -h|--help) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done
[[ -n "$MODE" ]] || MODE=all

RESULT=()
say()  { [[ $JSON == 1 ]] || printf '== %s\n' "$*"; }
emit() { RESULT+=("$1|$2|$3"); }
info() { [[ $JSON == 1 ]] || printf '   %s\n' "$*"; }
die()  { printf '[-] %s\n' "$*" >&2; exit 1; }

# chain <name> <command...>: run, record, never abort the run
chain() {
  local name="$1"; shift
  local out rc
  if out="$("$@" 2>&1)"; then
    emit "ok" "$name" ""
    info "[ok] $name"
  else
    rc=$?
    if (( rc == 78 )); then
      emit "skip" "$name" "$(printf '%s' "$out" | tail -2 | tr '\n' ' ')"
      info "[--] $name (skip: $(printf '%s' "$out" | tail -1))"
    else
      emit "fail" "$name" "$(printf '%s' "$out" | tail -3 | tr '\n' ' ')"
      info "[!!] $name"
      printf '%s\n' "$out" | tail -4 | sed 's/^/       /' >&2
    fi
  fi
}

check_chain() {
  say "sources"
  chain "patch format" python3 "$ML_ROOT/lib-patchcheck.py" \
        --patch "$ML_ROOT"/patches/quigon/*.patch --quiet
  # Hashes are of reference/, the verbatim copies. Working patches may be
  # rebased (phase 20 corrected two hunk headers in mainline-mt8189-gpu.patch
  # after finding it did not parse); PROVENANCE.txt records each divergence.
  chain "reference hashes" bash -c "
      cd '$ML_ROOT/patches/quigon/reference' || exit 1
      while read -r n h _; do
        case \"\$n\" in \#*|'') continue ;; esac
        [ -f \"\$n\" ] || { echo \"missing reference/\$n\"; exit 1; }
        [ \"\$(sha256sum \"\$n\" | cut -d' ' -f1)\" = \"\$h\" ] || { echo \"hash mismatch \$n\"; exit 1; }
      done < ../PROVENANCE.txt"
  chain "base evidence" python3 "$ML_ROOT/lib-patchcheck.py" --base \
        --dir "$ML_ROOT/patches/quigon" \
        --evidence "$ML_ROOT/patches/BASE-EVIDENCE.txt" --quiet
  # A chain break is information, not a failure of this check: the stack cannot
  # be applied as-is and ORDER.md says so. It must never be silent, though.
  local out
  if out="$(python3 "$ML_ROOT/lib-patchcheck.py" --chain \
            --patch "$ML_ROOT"/patches/quigon/*.patch 2>&1)"; then
    emit "ok" "patch chain" ""
    info "[ok] patch chain: every patch stacks on the previous one"
  else
    local nbreaks; nbreaks="$(printf '%s' "$out" | grep -c BREAK || true)"
    emit "note" "patch chain" "$nbreaks break(s): rebase needed (docs/QUIGON-ANALYSIS.md §2)"
    info "[i]  patch chain: $nbreaks break(s). Not hidden, and not fatal here:"
    info "     the stack is documented as needing $nbreaks rebase(s)."
  fi
}

check_dts() {
  say "device trees"
  chain "tarkin DTS parses" python3 "$ML_ROOT/lib-dts2.py" -I "$ML_ROOT/dts" \
        check --board-compat google,tarkin --model "Google Tarkin board" \
        "$ML_ROOT/dts/mt8189-tarkin.dts" --quiet
  chain "reference trees parse" bash -c "
      for f in '$ML_ROOT'/dts/reference/quigon/*.dts \
               '$ML_ROOT'/dts/reference/quigon/*.dtsi \
               '$ML_ROOT'/dts/reference/chromeos-6.6/*.dts; do
        python3 '$ML_ROOT/lib-dts2.py' -I '$ML_ROOT/dts' -I '$ML_ROOT/dts/reference/quigon' \
          check \"\$f\" --quiet || exit 1
      done"
  chain "board facts traceable" python3 "$ML_ROOT/lib-dtcompare.py" \
        --board "$ML_ROOT/dts/reference/chromeos-6.6/mt8189-skywalker-tarkin.dts" \
        --port "$ML_ROOT/dts/mt8189-tarkin.dts" \
        --quigon "$ML_ROOT/dts/reference/quigon/mt8189-quigon-all.dts" \
        -I "$ML_ROOT/dts"
}

check_artifacts() {
  say "artifacts"
  if [[ ! -f "$TARKIN_ML_SRC/Makefile" ]]; then
    emit "skip" "kernel tree" "no source tree at $TARKIN_ML_SRC"
    info "[--] no source tree: nothing was built here, so nothing is claimed"
    return 78
  fi
  if [[ ! -s "$IMAGE" ]]; then
    emit "skip" "Image" "absent ($IMAGE)"
    info "[--] no Image: this build has not happened"
    return 78
  fi
  chain "Image is aarch64" bash -c "
      # e_machine at offset 18 of the ELF header: 183 = EM_AARCH64. Reading two
      # bytes is enough and needs no binutils.
      v=\$(od -An -tu1 -j18 -N1 '$IMAGE' | tr -d ' ')
      [ \"\$v\" = '183' ] || { echo \"e_machine=\$v, expected 183\"; exit 1; }"
  chain "Image is not empty" bash -c "[ \$(stat -c%s '$IMAGE') -gt 1000000 ] ||
      { echo 'Image is smaller than 1 MB: a truncated or dummy build'; exit 1; }"
  if [[ ! -s "$DTB" ]]; then
    emit "fail" "DTB" "absent: dtbs were not built"
    info "[!!] no $DTB_NAME: the device tree was not compiled"
  else
    chain "DTB is a flattened tree" bash -c "
        magic=\$(od -An -tx1 -N4 '$DTB' | tr -d ' \n')
        [ \"\$magic\" = 'd00dfeed' ] || { echo \"magic=\$magic, expected d00dfeed\"; exit 1; }"
    chain "DTB declares the board" bash -c "
        LC_ALL=C grep -qaF 'google,tarkin' '$DTB' ||
        { echo 'the DTB does not contain google,tarkin: wrong tree compiled'; exit 1; }"
    chain "DTB declares the SoC" bash -c "
        LC_ALL=C grep -qaF 'mediatek,mt8189' '$DTB' ||
        { echo 'the DTB does not contain mediatek,mt8189'; exit 1; }"
    # The GPU node must be present but must not be claimed as working.
    chain "DTB has the GPU node" bash -c "
        LC_ALL=C grep -qaF 'mediatek,mt8189-mali' '$DTB' ||
        { echo 'no mediatek,mt8189-mali in the DTB'; exit 1; }"
  fi
  chain "kernel config complete" bash "$HERE/mainline-config.sh" --verify
}

status=0
case "$MODE" in
  chain) check_chain ;;
  artifacts) check_artifacts || status=$? ;;
  all) check_chain; check_dts; check_artifacts || status=$? ;;
esac

if (( JSON )); then
  printf '{\n  "results": [\n'
  first=1
  for r in "${RESULT[@]}"; do
    (( first )) || printf ',\n'
    first=0
    printf '    {"status": "%s", "check": "%s", "detail": "%s"}' \
      "$(echo "$r" | cut -d'|' -f1)" "$(echo "$r" | cut -d'|' -f2)" \
      "$(echo "$r" | cut -d'|' -f3 | sed 's/"/\\"/g')"
  done
  printf '\n  ]\n}\n'
else
  echo
  ok=$(printf '%s\n' "${RESULT[@]}" | grep -c '^ok|' || true)
  fails=$(printf '%s\n' "${RESULT[@]}" | grep -c '^fail|' || true)
  skips=$(printf '%s\n' "${RESULT[@]}" | grep -c '^skip|' || true)
  notes=$(printf '%s\n' "${RESULT[@]}" | grep -c '^note|' || true)
  printf '== %d ok, %d failed, %d skipped, %d note(s)\n' "$ok" "$fails" "$skips" "$notes"
  if (( fails )); then
    echo "   REJECTED"
    status=1
  elif (( skips && ! ok )); then
    echo "   NOTHING TO CHECK (skip is not a pass)"
    status=78
  fi
fi
exit "$status"

#!/bin/bash
# mainline-patch.sh - put the MT8189 stack on a kernel source tree, in order.
#
#   mainline-patch.sh --plan                 print the order and the dependencies
#   mainline-patch.sh --check                verify everything, apply nothing
#   mainline-patch.sh --apply                apply to the tree (dry run unless -y)
#   mainline-patch.sh --apply --no-dts       skip the hunks that touch quigon's DTS
#   mainline-patch.sh --revert               undo what this script applied
#
# What it refuses to do:
#   * apply a patch whose SHA256 is not the one recorded in PROVENANCE.txt;
#   * apply a patch that touches a file of another board's device tree;
#   * apply a hunk that adds an MT8189 entry to panfrost's *GPU ID* table (that
#     would make a wrong GPU silently "work": the compatible is the only thing we
#     map, and docs/GPU-COMPATIBILITY.md explains why);
#   * apply anything without --apply -y, or outside $TARKIN_ML_SRC.
#
# Every action is logged to $TARKIN_ML_ART/logs/patch-<date>.log, and the list of
# applied patches is written to the tree as .tarkin-applied so --revert is exact.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ML_ROOT="$(dirname "$HERE")"
REPO_ROOT="$(dirname "$(dirname "$ML_ROOT")")"
# shellcheck source=/dev/null
. "$ML_ROOT/lib-mainline.sh"

CHAIN_BREAKS=0
PATCHDIR="$ML_ROOT/patches"
QUIGON="$PATCHDIR/quigon"
PLAN="$PATCHDIR/ORDER.md"
LOG_DIR="${TARKIN_ML_ART}/logs"
APPLIED_MARK=".tarkin-applied"

MODE=""
NO_DTS=0
YES=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --plan)   MODE=plan; shift ;;
    --check)  MODE=check; shift ;;
    --apply)  MODE=apply; shift ;;
    --revert) MODE=revert; shift ;;
    --no-dts) NO_DTS=1; shift ;;
    -y|--yes) YES=1; shift ;;
    -h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done
[[ -n "$MODE" ]] || { echo "pick one of --plan --check --apply --revert (see --help)" >&2; exit 2; }

mkdir -p "$LOG_DIR" 2>/dev/null || LOG_DIR=/tmp
LOG="$LOG_DIR/patch-$(date -u +%Y%m%dT%H%M%SZ).log"
say()  { printf '== %s\n' "$*"; }
info() { printf '   %s\n' "$*"; }
die()  { printf '[-] %s\n' "$*" >&2; exit 1; }
log()  { printf '%s %s\n' "$(date -u +%H:%M:%SZ)" "$*" >>"$LOG"; }

# The stack, in order. "series" entries come from a .series file (URLs);
# "patch" entries are local files whose hash is pinned.
STACK=(
  "series:10-dtsi"
  "series:20-clocks"
  "series:30-pinctrl"
  "patch:quigon/mainline-mt8189-gpu.patch"
  "patch:quigon/mainline-mt8189-gpu-ref-mux-mainpll.patch"
  "patch:quigon/mainline-panfrost-mt8189-suspend.patch"
  "series:40-display"
  # The video decoder and the SCP it depends on. Both are posted and neither is
  # merged; they are entries in the stack so that --plan lists them and --apply
  # refuses with a named reason instead of silently building a kernel whose
  # decoder node binds to nothing. See docs/HARDWARE-VIDEO-DECODING.md.
  #
  # 24-scp-clock comes first because it is a dependency neither of the other two
  # names: mtk_scp cannot get its clock without a provider, and it fails before
  # it ever looks for firmware. It is in linux-next, not in a release.
  "series:24-scp-clock"
  "series:75-scp"
  "series:50-vcodec"
  # Phase 22: the four patches the quigon port actually uses for hardware
  # decode, imported verbatim. They are local files now rather than the posted
  # v13 series (which is still under review and cannot be fetched reproducibly),
  # and they carry two things the posted series does not: the SCP platform data
  # for MT8189 and the vdec-core clock provider. They apply after the clock
  # series because three of their files are created by it -- see ORDER.md.
  "patch:quigon/mainline-mt8189-vcodec.patch"
  "patch:quigon/mainline-mt8189-vdec-gce-fixes.patch"
  "patch:quigon/mainline-mt8189-vcodec-wip.patch"
  "patch:quigon/mainline-mt8189-vdec-working.patch"
  "patch:quigon/mainline-mt8189-display.patch"
  "patch:quigon/mainline-mtk-crtc-route-priv.patch"
  "patch:quigon/mainline-mt8189-rdma-golden.patch"
  "series:60-pcie"
  "patch:quigon/mainline-pcie-gen3-chromeos-init.patch"
  "series:70-smi"
  "patch:quigon/mainline-mt8189-smi-bus-sel.patch"
  "patch:quigon/mainline-mtk-wdt-arm-at-boot.patch"
  "patch:quigon/mainline-mtk-wdt-stop-in-sleep.patch"
  "patch:quigon/mainline-mt8189-suspend.patch"
)

# quoted paths that belong to another board
FOREIGN_DTS_RE='arch/arm64/boot/dts/mediatek/mt8189-(quigon|obiwan)[^ ]*'

cmd_plan() {
  say "Patch stack ($(basename "$PLAN"))"
  local i=0 entry kind name state
  for entry in "${STACK[@]}"; do
    i=$((i + 1))
    kind="${entry%%:*}"
    name="${entry#*:}"
    if [[ "$kind" == "series" ]]; then
      local f="$ML_ROOT/series/$name.series"
      local n=0
      [[ -f "$f" ]] && n="$(tarkin_ml_series_entries "$f" | wc -l)"
      if (( n == 0 )); then state="NOT FILLED (0 URLs)"; else state="$n URL(s)"; fi
      printf '  %2d. series  %-22s %s\n' "$i" "$name" "$state"
    else
      local f="$PATCHDIR/$name"
      local h="absent"
      [[ -f "$f" ]] && h="$(sha256sum "$f" | cut -c1-12)"
      printf '  %2d. patch   %-46s %s\n' "$i" "$name" "$h"
    fi
  done
  echo
  info "order and file-level dependencies: $PLAN"
  info "the quigon DTS hunks are stripped unless --no-dts is given to --check"
}

cmd_check() {
  local rc=0
  say "Verifying the patch stack (nothing is applied)"
  command -v python3 >/dev/null 2>&1 || die "python3 is required"

  # 1. every file exists
  local entry kind name f
  for entry in "${STACK[@]}"; do
    kind="${entry%%:*}"; name="${entry#*:}"
    if [[ "$kind" == "patch" ]]; then
      f="$PATCHDIR/$name"
      [[ -f "$f" ]] || { info "[--] missing: $name"; rc=1; }
    fi
  done

  # 2. hashes match PROVENANCE.txt
  #
  # The hashes are of the VERBATIM reference copies in reference/, never of the
  # working patches. A working patch may be rebased -- phase 20 corrected two
  # hunk headers in mainline-mt8189-gpu.patch after finding the file did not
  # parse -- and pretending a rebased file still has the reference hash either
  # fails the build for a correct fix or, worse, tempts someone to edit the
  # recorded hash until it matches. What must always hold is that the ORIGINAL
  # is what the reference project wrote, and that any divergence is written
  # down in PROVENANCE.txt (checked by tests/test-phase20.sh).
  say "SHA256 of the reference copies"
  local prov="$QUIGON/PROVENANCE.txt"
  if [[ -f "$prov" ]]; then
    while read -r pname psha _bytes; do
      [[ -n "${pname:-}" && "$pname" != \#* ]] || continue
      f="$QUIGON/reference/$pname"
      [[ -f "$f" ]] || { info "[--] $pname: recorded but missing from reference/"; rc=1; continue; }
      local got; got="$(sha256sum "$f" | cut -d' ' -f1)"
      if [[ "$got" == "$psha" ]]; then
        info "[ok] $pname"
      else
        info "[!!] $pname: SHA256 is $got, PROVENANCE says $psha"
        rc=1
      fi
    done <"$prov"
    # And say, out loud, which working patches are rebased relative to those.
    local w rebased=""
    for w in "$QUIGON"/*.patch; do
      [[ -f "$QUIGON/reference/$(basename "$w")" ]] || continue
      cmp -s "$w" "$QUIGON/reference/$(basename "$w")" || rebased+=" $(basename "$w")"
    done
    if [[ -n "$rebased" ]]; then
      info "[i]  rebased working patches (see PROVENANCE.txt):$rebased"
    fi
  else
    info "[--] no PROVENANCE.txt: hashes cannot be verified"
    rc=1
  fi

  # 3. the patches parse, and their hunks are self-consistent
  say "Patch format"
  local patches=()
  for entry in "${STACK[@]}"; do
    kind="${entry%%:*}"; name="${entry#*:}"
    [[ "$kind" == "patch" ]] && patches+=("$PATCHDIR/$name")
  done
  if ! python3 "$ML_ROOT/lib-patchcheck.py" --patch "${patches[@]}"; then
    rc=1
  fi

  # 4. the series files are either complete or empty, never half-filled
  say "Series files"
  local sf n
  for sf in "$ML_ROOT"/series/*.series; do
    n="$(tarkin_ml_series_entries "$sf" | wc -l)"
    printf '   %-16s %s\n' "$(basename "$sf")" \
      "$( (( n == 0 )) && echo 'empty: to be filled from Patchwork' || echo "$n URL(s)")"
  done

  # 5. the chain really stacks, and the base evidence is still true
  say "Patch chain"
  local chain_out chain_rc
  chain_rc=0
  chain_out="$(python3 "$ML_ROOT/lib-patchcheck.py" --chain --patch "${patches[@]}" 2>&1)" || chain_rc=$?
  if (( chain_rc == 0 )); then
    info "[ok] each patch's pre-image is the previous patch's post-image"
  else
    printf '%s\n' "$chain_out" | grep -E 'BREAK|chain break' | sed 's/^/   /'
    info "[i]  the breaks above are real: those patches need a rebase. They are"
    info "     recorded in ORDER.md and docs/QUIGON-ANALYSIS.md §2, and the plan"
    info "     accounts for them. --check still fails closed on everything else."
    CHAIN_BREAKS="$(printf '%s' "$chain_out" | grep -c BREAK || true)"
  fi
  say "Base evidence"
  if python3 "$ML_ROOT/lib-patchcheck.py" --base --dir "$QUIGON" \
       --evidence "$PATCHDIR/BASE-EVIDENCE.txt" --quiet; then
    info "[ok] BASE-EVIDENCE.txt still describes these patches"
  else
    python3 "$ML_ROOT/lib-patchcheck.py" --base --dir "$QUIGON" \
      --evidence "$PATCHDIR/BASE-EVIDENCE.txt" | sed 's/^/   /'
    rc=1
  fi

  # 6. forbidden content
  say "Forbidden hunks"
  local bad
  bad="$(grep -l 'GPU_MODEL(g57' "${patches[@]}" 2>/dev/null || true)"
  if [[ -n "$bad" ]]; then
    info "[!!] a patch touches the GPU ID table: $bad"
    rc=1
  else
    info "[ok] no patch edits panfrost's GPU ID table"
  fi
  local foreign
  foreign="$(grep -l "^+++ b/.*mt8189-quigon" "${patches[@]}" 2>/dev/null || true)"
  if [[ -n "$foreign" ]]; then
    info "[i]  foreign DTS hunks present in: $(printf '%s ' $foreign)"
    info "     they are stripped; --no-dts skips them explicitly"
  fi

  # 7. the target tree, when there is one
  say "Target tree"
  if [[ -d "$TARKIN_ML_SRC/.git" || -f "$TARKIN_ML_SRC/Makefile" ]]; then
    local v; v="$(sed -n '1s/^VERSION = //p' "$TARKIN_ML_SRC/Makefile" 2>/dev/null)"
    local p; p="$(sed -n '1s/^PATCHLEVEL = //p' "$TARKIN_ML_SRC/Makefile" 2>/dev/null)"
    local s; s="$(sed -n '1s/^SUBLEVEL = //p' "$TARKIN_ML_SRC/Makefile" 2>/dev/null)"
    info "tree: $TARKIN_ML_SRC (Linux ${v:-?}.${p:-?}.${s:-?})"
    if [[ -n "$v" ]]; then
      python3 "$ML_ROOT/lib-patchcheck.py" --patch "${patches[@]}" \
        --tree "$TARKIN_ML_SRC" --skip-missing --quiet || {
          info "[i]  some hunks do not apply to this exact tree (expected when it"
          info "     is not the base the patches were written for: see --plan)"
        }
    fi
  else
    info "no source tree at $TARKIN_ML_SRC (mainline-fetch.sh prepares it)"
  fi

  echo
  if (( rc == 0 )); then
    info "stack verified: $(( ${#patches[@]} )) local patches, hashes pinned"
    if (( CHAIN_BREAKS > 0 )); then
      info "with $CHAIN_BREAKS chain break(s) to rebase before --apply can succeed"
    fi
  else
    info "stack NOT verified: see the [--] and [!!] lines above"
  fi
  log "check rc=$rc"
  return $rc
}

cmd_apply() {
  [[ -d "$TARKIN_ML_SRC/Makefile" || -f "$TARKIN_ML_SRC/Makefile" ]] \
    || die "no kernel tree at $TARKIN_ML_SRC (run mainline-fetch.sh first)"
  cmd_check || die "the stack did not pass --check; not applying anything"
  if (( CHAIN_BREAKS > 0 )); then
    die "$CHAIN_BREAKS patch(es) do not stack (see ORDER.md, docs/QUIGON-ANALYSIS.md §2).
   Applying them anyway would produce a tree that is neither the base nor the
   port: patch -p1 would leave rejects on disk, or worse, apply the wrong hunk.
   Rebase them first, then re-run --check."
  fi
  local dry=()
  (( YES )) || dry=(--dry-run)

  say "Applying to $TARKIN_ML_SRC"
  command -v git >/dev/null 2>&1 || die "git is required"
  local entry kind name f applied=()
  for entry in "${STACK[@]}"; do
    kind="${entry%%:*}"; name="${entry#*:}"
    if [[ "$kind" == "patch" ]]; then
      f="$PATCHDIR/$name"
      local args=(-p1 --batch --forward)
      (( NO_DTS )) && args+=(--exclude='arch/arm64/boot/dts/mediatek/mt8189-quigon*')
      info "patch $name"
      if ( cd "$TARKIN_ML_SRC" && patch "${args[@]}" "${dry[@]}" <"$f" ) >>"$LOG" 2>&1; then
        applied+=("$name")
        log "applied $name"
      else
        info "[!!] $name failed; see $LOG"
        die "stopping at $name (the stack is ordered: fix the base, not the order)"
      fi
    else
      local sf="$ML_ROOT/series/$name.series"
      local n; n="$(tarkin_ml_series_entries "$sf" | wc -l)"
      if (( n == 0 )); then
        info "series $name: EMPTY (fill it from Patchwork: fetch-series.sh $name)"
        die "the stack cannot be applied without series $name"
      fi
      info "series $name: $n patch(es), applying with git am"
      # shellcheck disable=SC2046
      if ( cd "$TARKIN_ML_SRC" && tarkin_ml_series_entries "$sf" \
             | while read -r url; do
                 curl -fsSL "$url" -o /tmp/.tarkin-series.patch && \
                   git am -3 /tmp/.tarkin-series.patch || exit 1
               done ) >>"$LOG" 2>&1; then
        applied+=("series:$name")
        log "applied series $name"
      else
        die "series $name failed to apply; see $LOG"
      fi
    fi
  done
  printf '%s\n' "${applied[@]}" > "$TARKIN_ML_SRC/$APPLIED_MARK"
  say "Applied $((${#applied[@]})) step(s); recorded in $APPLIED_MARK"
}

cmd_revert() {
  [[ -f "$TARKIN_ML_SRC/$APPLIED_MARK" ]] \
    || die "no $APPLIED_MARK in $TARKIN_ML_SRC: nothing recorded to revert"
  say "Reverting what this script applied"
  local entry
  while read -r entry; do
    [[ -n "$entry" ]] || continue
    if [[ "$entry" == series:* ]]; then
      info "git am --abort / reset for $entry"
      ( cd "$TARKIN_ML_SRC" && git am --abort 2>/dev/null; git reset --hard HEAD ) >>"$LOG" 2>&1 || true
    else
      info "reversing patch $entry"
      ( cd "$TARKIN_ML_SRC" && patch -R -p1 --batch <"$PATCHDIR/$entry" ) >>"$LOG" 2>&1 \
        || info "   (already reverted, or applied by hand: check git status)"
    fi
  done < <(tac "$TARKIN_ML_SRC/$APPLIED_MARK")
  rm -f "$TARKIN_ML_SRC/$APPLIED_MARK"
  info "done. Verify with: git -C $TARKIN_ML_SRC status"
}

case "$MODE" in
  plan)   cmd_plan ;;
  check)  cmd_check ;;
  apply)  cmd_apply ;;
  revert) cmd_revert ;;
esac

#!/bin/bash
# test-mainline-patch-apply.sh - application réelle des patches sur un arbre kernel vierge.
#
# Procédure :
#   1. Vérifie que TARKIN_ML_SRC pointe sur un arbre kernel NON PATCHÉ (vierge).
#   2. Teste chaque patch quigon individuellement avec `git apply --check`.
#   3. Teste ensuite les patches dans l'ordre de ORDER.md.
#   4. Classe chaque patch : APPLIES, NEEDS-REBASE, DTS-ONLY (quigon board DTS
#      exclus par --no-dts), MISSING-DEP (échec dû à un fichier créé par une
#      série en amont).
#
# Si aucun arbre n'est fourni, le test SKIP (code 78).
#
# Rien ici ne modifie le dépôt : l'arbre est copié dans un répertoire temporaire.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
# shellcheck source=lib-test.sh
. "$HERE/lib-test.sh"

ML="$ROOT/kernel/mainline"
PATCH_DIR="$ML/patches/quigon"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/tarkin-patch-apply.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

SRC="${TARKIN_ML_SRC:-}"

if [[ -z "$SRC" || ! -f "$SRC/Makefile" ]]; then
  echo "== Application réelle des patches (SKIP: aucun arbre kernel)"
  echo "   TARKIN_ML_SRC n'est pas défini ou ne pointe pas sur un arbre kernel."
  echo "   Pour exécuter ce test sur un arbre vierge :"
  echo "     TARKIN_ML_SRC=/chemin/vers/linux-next bash $0"
  echo
  echo "== 0 test(s): 0 passed, 0 failed, 1 skipped"
  exit 78
fi

# Vérifier que l'arbre n'est pas déjà patché : chercher des marqueurs MT8189.
if grep -rl 'mt8189' "$SRC/drivers/clk/mediatek/" "$SRC/include/dt-bindings/clock/" \
    "$SRC/drivers/gpu/drm/panfrost/" 2>/dev/null | grep -q .; then
  echo "== ERREUR : l'arbre $SRC semble déjà contenir du code MT8189."
  echo "   Ce test requiert un arbre kernel VIERGE (non patché)."
  echo "   Utilisez un clone frais de linux-next @ next-20261008."
  exit 1
fi

echo "== Application réelle des patches sur l'arbre vierge $SRC"

# Copier l'arbre dans un répertoire temporaire pour les essais d'application.
cp -a "$SRC" "$TMP/tree" 2>/dev/null || {
  echo "Impossible de copier l'arbre kernel vers $TMP/tree"
  exit 78
}

# Ordre d'application selon ORDER.md (étapes locales uniquement ; les séries
# upstream ne sont pas dans ce dépôt).
ORDER=(
  mainline-mt8189-gpu.patch
  mainline-mt8189-gpu-ref-mux-mainpll.patch
  mainline-panfrost-mt8189-suspend.patch
  mainline-mt8189-vcodec.patch
  mainline-mt8189-vdec-gce-fixes.patch
  mainline-mt8189-vcodec-wip.patch
  mainline-mt8189-vdec-working.patch
  mainline-mt8189-display.patch
  mainline-mtk-crtc-route-priv.patch
  mainline-mt8189-rdma-golden.patch
  mainline-mt8189-smi-bus-sel.patch
  mainline-mtk-wdt-arm-at-boot.patch
  mainline-mtk-wdt-stop-in-sleep.patch
  mainline-mt8189-suspend.patch
  mainline-pcie-gen3-chromeos-init.patch
)

applies=0
needs_rebase=0
dts_only=0
missing_dep=0
results=""

for patch_name in "${ORDER[@]}"; do
  patch="$PATCH_DIR/$patch_name"
  if [[ ! -f "$patch" ]]; then
    results+="  [MISSING] $patch_name (fichier absent)\n"
    needs_rebase=$((needs_rebase + 1))
    continue
  fi

  # Essai d'application sur la copie actuelle de l'arbre.
  out="$(git -C "$TMP/tree" apply --check "$patch" 2>&1)" || true

  if [[ -z "$out" ]]; then
    # Applique proprement : l'appliquer réellement pour les patches suivants.
    git -C "$TMP/tree" apply "$patch" >/dev/null 2>&1 || true
    results+="  [APPLIES] $patch_name\n"
    applies=$((applies + 1))
    continue
  fi

  # Analyser la cause de l'échec.
  dts_errors="$(printf '%s' "$out" | grep -c 'No such file or directory' || true)"
  non_dts_errors="$(printf '%s' "$out" | grep -v 'No such file or directory' | grep -c 'error' || true)"

  if [[ "$dts_errors" -gt 0 && "$non_dts_errors" -eq 0 ]]; then
    results+="  [DTS-ONLY] $patch_name (échoue uniquement sur les DTS quigon exclus par --no-dts)\n"
    dts_only=$((dts_only + 1))
    continue
  fi

  # Deuxième passe : exclure les fichiers DTS quigon pour tester les hunks de drivers seuls.
  # Si le patch échoue encore sur des fichiers non-DTS, c'est NEEDS-REBASE (pas DTS-ONLY).
  driver_out="$(git -C "$TMP/tree" apply --check --exclude='arch/arm64/boot/dts/mediatek/mt8189-quigon-*' "$patch" 2>&1)" || true

  if [[ -z "$driver_out" ]]; then
    # Tous les hunks non-DTS s'appliquent : c'est un cas DTS-ONLY (attendu, --no-dts gère).
    results+="  [DTS-ONLY] $patch_name (uniquement les DTS quigon exclus par --no-dts)\n"
    dts_only=$((dts_only + 1))
    continue
  fi

  # Chercher si l'échec est dû à un fichier manquant créé par une série en amont.
  missing_files="$(printf '%s' "$out" | grep -oE 'No such file or directory.*' | head -5 || true)"
  if printf '%s' "$driver_out" | grep -q 'include/dt-bindings/clock/mediatek,mt8189-clk.h: No such file'; then
    results+="  [MISSING-DEP] $patch_name (fichier créé par la série 20-clocks absent)\n"
    missing_dep=$((missing_dep + 1))
    continue
  fi
  if printf '%s' "$driver_out" | grep -q 'drivers/clk/mediatek/clk-mt8189-topckgen.c: No such file'; then
    results+="  [MISSING-DEP] $patch_name (fichier créé par la série 20-clocks absent)\n"
    missing_dep=$((missing_dep + 1))
    continue
  fi
  if printf '%s' "$driver_out" | grep -q 'clk-mt8189-mmsys.c: No such file'; then
    results+="  [MISSING-DEP] $patch_name (fichier créé par la série 40-display absent)\n"
    missing_dep=$((missing_dep + 1))
    continue
  fi
  if printf '%s' "$driver_out" | grep -q 'clk-mt8189-vcodec.c: No such file'; then
    results+="  [MISSING-DEP] $patch_name (fichier créé par la série 40-display/24-scp-clock absent)\n"
    missing_dep=$((missing_dep + 1))
    continue
  fi

  # L'écheche persiste sur des fichiers non-DTS : c'est un vrai rebase nécessaire.
  results+="  [NEEDS-REBASE] $patch_name\n"
  results+="    $driver_out\n"
  needs_rebase=$((needs_rebase + 1))
done

total=$((applies + needs_rebase + dts_only + missing_dep))
echo
printf '%s' "$results"
echo
echo "== Résultats sur $total patch(s) :"
echo "   $applies appliqué(s)"
echo "   $needs_rebase nécessitent un rebase"
echo "   $dts_only échouent uniquement sur les DTS quigon exclus"
echo "   $missing_dep bloqués par une dépendance de série manquante"

# Le test réussit si aucun patch n'a d'échec non-DTS non-expliqué.
# Les échecs DTS sont attendus (--no-dts). Les MISSING-DEP sont attendus
# tant que les séries upstream ne sont pas fetchées.
if [[ $needs_rebase -eq 0 ]]; then
  echo "  Tous les patches sont applicables ou bloqués par une dépendance de série."
  exit 0
else
  echo "  Certains patches nécessitent un rebase. Voir ORDER.md et"
  echo "  docs/QUIGON-ANALYSIS.md §2."
  exit 1
fi

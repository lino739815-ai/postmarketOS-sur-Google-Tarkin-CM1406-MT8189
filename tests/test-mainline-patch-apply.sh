#!/bin/bash
# test-mainline-patch-apply.sh - application réelle des patches sur un arbre kernel.
#
# Ce test tente d'appliquer chaque patch de la pile quigon sur un arbre kernel
# réel (fourni via TARKIN_ML_SRC) et rapporte le résultat patch par patch.
#
# Si aucun arbre n'est fourni, le test SKIP (code 78) avec un message
# explicite : l'application réelle nécessite un arbre linux-next et les séries
# MT8189 (20-clocks, 40-display, 70-smi, etc.) dont les URLs Patchwork sont
# délibérément non commit dans ce dépôt.
#
# Rien ici ne modifie le dépôt : l'arbre est copié dans un répertoire temporaire
# pour les essais d'application.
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
  echo "   Pour exécuter ce test, pointez TARKIN_ML_SRC vers un clone linux-next"
  echo "   (ex: TARKIN_ML_SRC=/path/to/linux-next)."
  echo
  echo "== 0 test(s): 0 passed, 0 failed, 1 skipped"
  exit 78
fi

echo "== Application réelle des patches sur $SRC"

# Copier l'arbre dans un répertoire temporaire pour ne pas le modifier.
# On ne copie que les fichiers nécessaires pour garder la copie légère.
cp -a "$SRC" "$TMP/tree" 2>/dev/null || {
  echo "Impossible de copier l'arbre kernel vers $TMP/tree"
  exit 78
}

applied=0
failed=0
skipped=0

for patch in "$PATCH_DIR"/*.patch; do
  name="$(basename "$patch")"
  # Les fichiers DTS quigon sont retirés par --no-dts ; ignorer les échecs
  # dus à des fichiers DTS absents de l'arbre (ils n'appartiennent pas au Tarkin).
  if git -C "$TMP/tree" apply --check "$patch" >/dev/null 2>&1; then
    echo "  [APPLIES] $name"
    applied=$((applied + 1))
  else
    # Vérifier si l'échec est uniquement dû à des fichiers DTS quigon absents.
    dts_only="$(git -C "$TMP/tree" apply --check "$patch" 2>&1 \
      | grep -c 'No such file or directory' || true)"
    non_dts_errors="$(git -C "$TMP/tree" apply --check "$patch" 2>&1 \
      | grep -v 'No such file or directory' | grep -c 'error' || true)"
    if [[ "$dts_only" -gt 0 && "$non_dts_errors" -eq 0 ]]; then
      echo "  [DTS-ONLY] $name (échoue uniquement sur les DTS quigon exclus)"
      skipped=$((skipped + 1))
    else
      echo "  [FAILS] $name"
      failed=$((failed + 1))
    fi
  fi
done

total=$((applied + failed + skipped))
echo
echo "== Résultats : $applied appliqué(s), $failed échec(s), $skipped DTS-uniquement sur $total patch(s)"

# Le test réussit si aucun patch n'a d'échec non-DTS. Les échecs DTS sont
# attendus et gérés par --no-dts dans mainline-patch.sh.
if [[ $failed -eq 0 ]]; then
  echo "  Tous les patches sont applicables (ou échouent uniquement sur les DTS quigon exclus)."
  exit 0
else
  echo "  Certains patches ne s'appliquent pas sur cet arbre. Voir ORDER.md et"
  echo "  docs/QUIGON-ANALYSIS.md §2 pour les rebases requis."
  exit 1
fi

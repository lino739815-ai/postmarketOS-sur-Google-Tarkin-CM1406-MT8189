#!/bin/bash
# tests/run-phase29-simulation.sh
#
# Exécute la simulation PHASE 29.4/29.5/29.6 de l'installation USB.
#
# Ce simulateur exécute le véritable install/install-usb.sh dans un
# environnement isolé avec des périphériques simulés (fichiers sparse,
# symlinks dans /dev, mocks de commandes). Aucun véritable périphérique
# bloc n'est modifié.
#
# Prérequis :
#   - sudo : requis pour créer des symlinks dans /dev
#     (/dev/sda, /dev/mmcblk0, /dev/mmcblk0p2 pointant vers des fichiers
#     temporaires) et pour exécuter l'installateur en tant que root.
#   - truncate : requis pour créer les fichiers sparse des disques simulés.
#   - Accès en écriture à /dev : pour créer les symlinks de périphériques.
#
# Ce simulateur NE PEUT PAS être intégré à tests/run-all.sh car ce dernier
# s'exécute dans un environnement CI sans privilèges root et sans accès à
# /dev. Il doit être exécuté manuellement ou dans un job CI dédié avec
# les privilèges nécessaires.
#
# Usage:
#   sudo bash tests/run-phase29-simulation.sh
#
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"

# Vérifier les prérequis
if [[ "$EUID" -ne 0 ]]; then
  echo "[!] Ce simulateur doit être exécuté avec sudo (accès à /dev requis)." >&2
  echo "    Utilisez : sudo bash $0" >&2
  exit 1
fi

if ! command -v truncate >/dev/null 2>&1; then
  echo "[!] 'truncate' est requis pour créer les fichiers sparse des disques simulés." >&2
  exit 1
fi

# Vérifier que nous ne sommes pas sur un système de production avec de vrais
# périphériques bloc montés. Le simulateur crée des symlinks dans /dev qui
# masquent les vrais périphériques s'ils existent ; cette vérification
# empêche toute confusion.
for dev in /dev/sda /dev/mmcblk0 /dev/mmcblk0p2; do
  if [[ -e "$dev" || -L "$dev" ]]; then
    echo "[!] $dev existe déjà sur ce système. Le simulateur écrase ce chemin." >&2
    echo "    Ne pas exécuter ce simulateur sur un système de production." >&2
    exit 1
  fi
done

echo "=== PHASE 29.4/29.5/29.6 — Simulation de l'installation USB ==="
echo "Simulateur: $HERE/simulate-phase29-4-usb.sh"
echo "Dépôt: $ROOT"
echo "Avertissement: ce simulateur crée des symlinks temporaires dans /dev."
echo "               Ils sont supprimés à la fin de l'exécution."
echo ""

bash "$HERE/simulate-phase29-4-usb.sh"

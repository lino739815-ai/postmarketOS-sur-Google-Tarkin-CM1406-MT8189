# Séries upstream à appliquer, dans l'ordre

Ce dossier ne contient **pas** les patches : ils sont pris à la source, par URL,
pour que l'origine soit vérifiable et la version explicite. `fetch-series.sh`
télécharge, vérifie que chaque URL répond, et applique avec `git am -3`.

L'état indiqué est celui du 2026-11-29. Un patch fusionné en amont doit être
retiré de la liste — c'est exactement ce que `fetch-series.sh --check` signale.

| Ordre | Fichier | Contenu | État |
|---|---|---|---|
| 1 | `10-dtsi.series` | `mt8189.dtsi` + `mt6359` (série Genio 520/720 EVK v3) | en revue, non fusionnée |
| 2 | `20-clocks.series` | clocks système et base MT8189 (v6, 27 patches) | en revue |
| 3 | `30-pinctrl.series` | header `mt8189-pinfunc.h` (le driver est fusionné) | header non fusionné |
| 4 | `40-display.series` | DRM MT8189 + DSI/DSC/WDMA | en revue (v1 / v6) |
| 5 | `60-pcie.series` | bindings PCIe gen3 + T-PHY MT8189 | en revue |
| 6 | `70-smi.series` | SMI/LARB MT8189 (v4) | en revue |
| 7 | `80-suspend.series` | SPM / s2idle MT8189 | en revue |
| 8 | `75-scp.series` | remoteproc SCP MT8189 (le coprocesseur du décodeur) | postée, non fusionnée |
| 9 | `50-vcodec.series` | décodeur vidéo MT8189 (`mediatek,mt8189-vcodec-dec`) | postée (v9), non fusionnée |

Les séries 8 et 9 sont **nouvelles** et dépendent l'une de l'autre : le nœud du
décodeur porte `mediatek,scp = <&scp>`, donc sans la série SCP le décodeur ne se
lie jamais, sans message d'erreur. Elles arrivent *après* `40-display` dans la
pile parce que l'ordre du fichier `mainline-patch.sh` fait foi, pas la
numérotation. Voir `docs/HARDWARE-VIDEO-DECODING.md`.

Le GPU n'a **aucune** série postée : le compatible et la clock MFG sont fournis
ici même par `patches/gpu-mt8189-compatible.patch` (voir `docs/GPU-PANFROST.md`),
et le device tree du GPU vient du DTS de la carte.

## Pourquoi les URL ne sont pas figées dans ce dépôt

Une URL de patch Patchwork pointe une révision précise d'une série. La figer ici
donnerait une fausse impression de reproductibilité : les séries sont repostées
toutes les deux semaines. `fetch-series.sh --check` interroge Patchwork et affiche
la dernière révision de chaque série ; c'est cette sortie, horodatée, qui fait
foi. Le fichier `.series` reste la liste **des séries**, pas des révisions.

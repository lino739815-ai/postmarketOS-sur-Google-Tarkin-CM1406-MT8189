# PHASE 29.9 — Dossier de récupération des sources upstream MT8189

> Ce document recense toutes les références nécessaires pour récupérer les
> séries upstream MT8189 manquantes, dans un environnement avec accès réseau
> complet (kernel.org, patchwork.kernel.org, lore.kernel.org, ratatoskr.run).
> Rien ici n'est inventé : chaque URL, auteur et SHA provient des fichiers
> existants dans ce dépôt (kernel/mainline/series/, ORDER.md, PROVENANCE.txt,
> QUIGON-ANALYSIS.md, comments des patches).

## 1. Séries MT8189 — tableau complet

| # | Série | Contenu | Auteur | Date | Source URL originale | Dépendances | Fichiers créés | Statut |
|---|-------|---------|--------|------|---------------------|-------------|----------------|--------|
| 1 | 10-dtsi | mt8189.dtsi + mt6359.dtsi (Genio 520/720 EVK v3) | Non spécifié | Non datée | https://ratatoskr.run/u-boot/2026/03/10316204/t | — | arch/arm64/boot/dts/mediatek/mt8189.dtsi, mt6359.dtsi | INTROUVABLE |
| 2 | 20-clocks | topckgen/apmixedsys clocks (27 patches, base next-20260730) | Non spécifié | 2026-09 | https://ratatoskr.run/linux-devicetree/2026/09/17515358/t | — | drivers/clk/mediatek/clk-mt8189*.c, include/dt-bindings/clock/mediatek,mt8189-clk.h | INTROUVABLE |
| 3 | 24-scp-clock | clk-mt8189-scp.c (MT8189 SCP clock provider) | Louis-Alexis Eyraud (Collabora) | 2026-09-04 | linux-next commit e87051328cf2 | 20-clocks | drivers/clk/mediatek/clk-mt8189-scp.c | INTROUVABLE |
| 4 | 30-pinctrl | mt8189-pinfunc.h (pinmux macro header) | Non spécifié | 2025-09 | https://ratatoskr.run/linux-devicetree/2025/09/3223123/t | — | include/dt-bindings/pinctrl/mt8189-pinfunc.h | INTROUVABLE |
| 5 | 40-display | DRM MT8189 + DSI + clk-mt8189-mmsys.c (v6+) | Non spécifié | 2026-07 | https://ratatoskr.run/linux-arm-kernel/2026/07/17263395/t + Patchwork 1013411 | 20-clocks | drivers/gpu/drm/mediatek/*, drivers/clk/mediatek/clk-mt8189-mmsys.c | INTROUVABLE |
| 6 | 50-vcodec | mediatek,mt8189-vcodec-dec (v13) | Kyrie Wu (MediaTek) | 2026-11-28 | patchwork.kernel.org/project/linux-mediatek/list/?q=mt8189+vcodec | 10-dtsi, 75-scp, 20-clocks | drivers/media/platform/mediatek/vcodec/* | INTROUVABLE |
| 7 | 60-pcie | PCIe gen3 MT8189 + T-PHY bindings | Non spécifié | 2026-07 | https://ratatoskr.run/linux-devicetree/2026/07/17199763/t | — | PCIe/T-PHY bindings | INTROUVABLE |
| 8 | 70-smi | mtk-smi MT8189 SMI support (v4) | Non spécifié | 2026-08 | https://ratatoskr.run/linux-devicetree/2026/08/17481485/t | 20-clocks | drivers/memory/mtk-smi.c | INTROUVABLE |
| 9 | 75-scp | mtk_scp.c platform data (v3) | Huayu Zong (MediaTek) | 2025-11-10 | patchwork.kernel.org/project/linux-mediatek/list/?q=mt8189+scp | 24-scp-clock | drivers/remoteproc/mtk_scp.c (MT8189 of_data) | INTROUVABLE |
| 10 | 80-suspend | SPM / s2idle MT8189 | Non spécifié | Non datée | Non spécifiée | — | — | NON PRIORITAIRE |

**Total : 10 séries .series, 9 avec contenu, 1 non prioritaire.**

## 2. Dépendances critiques pour la chaîne GPU

Le GPU Panfrost dépend directement de ces séries (sans elles, les patches quigon GPU ne s'appliquent pas) :

| Série | Fichier créé | Requis par | Raison |
|-------|-------------|------------|--------|
| 20-clocks | include/dt-bindings/clock/mediatek,mt8189-clk.h | mainline-mt8189-gpu.patch | Le patch ajoute `#define CLK_MFG_BG3D` dans ce header |
| 20-clocks | drivers/clk/mediatek/clk-mt8189-topckgen.c | mainline-mt8189-gpu-ref-mux-mainpll.patch | Le patch modifie ce fichier (pré-image requise) |
| 20-clocks | drivers/clk/mediatek/clk-mt8189-mfg.c | mainline-mt8189-gpu.patch | Le patch crée ce fichier |
| 40-display | drivers/clk/mediatek/clk-mt8189-mmsys.c | mainline-mt8189-display.patch | Le patch crée ce fichier |

**Séries prioritaires pour le GPU : 20-clocks, 40-display, 70-smi.**

## 3. Résultats d'application sur arbre kernel réel

**Arbre testé** : torvalds/linux @ a881f0a88 (7.4.0-rc6), clone GitHub — **pas** linux-next next-20261008.

| Patch | Résultat | Cause |
|-------|----------|-------|
| mainline-mt8189-smi-bus-sel.patch | APPLIES | — |
| mainline-mt8189-vcodec-wip.patch | APPLIES | — |
| mainline-mtk-wdt-arm-at-boot.patch | APPLIES | — |
| mainline-pcie-gen3-chromeos-init.patch | APPLIES | — |
| mainline-mt8189-gpu.patch | BLOQUÉ | include/dt-bindings/clock/mediatek,mt8189-clk.h absent (série 20-clocks) |
| mainline-mt8189-vcodec.patch | BLOQUÉ | Idem |
| mainline-mt8189-display.patch | BLOQUÉ | Idem + clk-mt8189-mmsys.c absent (série 40-display) |
| mainline-panfrost-mt8189-suspend.patch | NEEDS-REBASE | Pré-image panfrost_device.c ne correspond pas |
| mainline-mt8189-vdec-working.patch | NEEDS-REBASE | lvts_thermal.c contexte + DTS quigon |
| mainline-mtk-crtc-route-priv.patch | NEEDS-REBASE | Pré-image mtk_crtc.c 4ae389bfd ≠ 216901410 |
| mainline-mt8189-rdma-golden.patch | NEEDS-REBASE | Pré-image mtk_disp_rdma.c ne correspond pas |
| mainline-mtk-wdt-stop-in-sleep.patch | NEEDS-REBASE | Pré-image mtk_wdt.c 3b5b0d281 ≠ b040220c1 |
| mainline-mt8189-gpu-ref-mux-mainpll.patch | BLOQUÉ | clk-mt8189-topckgen.c absent (série 20-clocks) |
| mainline-mt8189-vdec-gce-fixes.patch | BLOQUÉ | DTS quigon + clk-mt8189-vcodec.c absent |
| mainline-mt8189-suspend.patch | NEEDS-REBASE | mtk_dp.c contexte (pas seulement DTS) |

**4/15 s'appliquent, 6 nécessitent un rebase, 5 sont bloqués par des dépendances de série manquantes.**

## 4. Les 3 rebases documentés (QUIGON-ANALYSIS.md §2)

| # | Patch | Pré-image attendue | Produite par | Fichier en conflit | Base cible |
|---|-------|-------------------|--------------|-------------------|------------|
| 1 | mtk-crtc-route-priv | 4ae389bfd | mt8189-display → 216901410 | drivers/gpu/drm/mediatek/mtk_crtc.c | next-20261008 |
| 2 | wdt-stop-in-sleep | 3b5b0d281 | wdt-arm-at-boot → b040220c1 | drivers/watchdog/mtk_wdt.c | next-20261008 |
| 3 | mt8189-suspend / pcie-gen3-chromeos-init | e2fb6e372 | pcie-gen3-chromeos-init → cfa8fb72e | drivers/pci/controller/pcie-mediatek-gen3.c | next-20261008 |

Ces SHA sont spécifiques à `7.3.0-rc6-next-20261008` et ne correspondent pas à `torvalds/master` 7.4.0-rc6.

## 5. Commandes de récupération (environnement avec accès réseau complet)

```bash
# 1. Cloner linux-next @ la base cible
git clone https://git.kernel.org/pub/scm/linux/kernel/git/next/linux-next.git
cd linux-next
git checkout next-20261008

# 2. Récupérer les séries depuis Patchwork/lore
# Série 20-clocks (priorité 1 - requise par GPU)
curl -L "https://patchwork.kernel.org/project/linux-mediatek/list/?q=mt8189+clocks" \
  -o series-20-clocks.mbox
# ou depuis lore:
# https://lore.kernel.org/linux-mediatek/?q=mt8189+clocks

# Série 40-display (priorité 2 - requise par GPU)
curl -L "https://patchwork.kernel.org/project/linux-mediatek/list/?q=mt8189+display" \
  -o series-40-display.mbox

# Série 70-smi (priorité 3)
curl -L "https://patchwork.kernel.org/project/linux-mediatek/list/?q=mt8189+smi" \
  -o series-70-smi.mbox

# Série 10-dtsi
curl -L "https://patchwork.kernel.org/project/linux-mediatek/list/?q=mt8189+dts" \
  -o series-10-dtsi.mbox

# Série 75-scp
curl -L "https://patchwork.kernel.org/project/linux-mediatek/list/?q=mt8189+scp" \
  -o series-75-scp.mbox

# Série 50-vcodec
curl -L "https://patchwork.kernel.org/project/linux-mediatek/list/?q=mt8189+vcodec" \
  -o series-50-vcodec.mbox

# Série 24-scp-clock
curl -L "https://lore.kernel.org/all/?q=%22mt8189-scp-clk%22" \
  -o series-24-scp-clock.mbox

# Série 30-pinctrl
curl -L "https://patchwork.kernel.org/project/linux-mediatek/list/?q=mt8189+pinctrl" \
  -o series-30-pinctrl.mbox

# Série 60-pcie
curl -L "https://patchwork.kernel.org/project/linux-mediatek/list/?q=mt8189+pcie" \
  -o series-60-pcie.mbox

# 3. Appliquer les séries dans l'ordre d'ORDER.md
# (via fetch-series.sh du dépôt)
scripts/fetch-series.sh 10
scripts/fetch-series.sh 20
scripts/fetch-series.sh 30
scripts/fetch-series.sh 24-scp-clock
scripts/fetch-series.sh 40
scripts/fetch-series.sh 50
scripts/fetch-series.sh 60
scripts/fetch-series.sh 70
scripts/fetch-series.sh 75

# 4. Effectuer les 3 rebases documentés (QUIGON-ANALYSIS.md §2)
# Rebase mtk-crtc-route-priv sur la sortie de mt8189-display
# Rebase wdt-stop-in-sleep sur la sortie de wdt-arm-at-boot
# Rebase mt8189-suspend hunk pcie-mediatek-gen3.c par rapport à pcie-gen3-chromeos-init

# 5. Appliquer les 15 patches quigon
scripts/mainline-patch.sh --apply -y

# 6. Vérifier les dépendances GPU
scripts/mainline-patch.sh --check
```

## 6. Ordre exact d'application (selon ORDER.md)

1. series/10-dtsi.series — mt8189.dtsi + mt6359.dtsi
2. series/20-clocks.series — clocks topckgen/apmixedsys
3. series/30-pinctrl.series — pinmux header
4. patches/quigon/mainline-mt8189-gpu.patch — GPU + MFG clock (dépend 2, 3)
5. patches/quigon/mainline-mt8189-gpu-ref-mux-mainpll.patch — MFG PLL mux (dépend 2)
6. patches/quigon/mainline-panfrost-mt8189-suspend.patch — panfrost suspend (dépend 4)
7. series/40-display.series — DRM + DSI (dépend 2)
8. series/24-scp-clock.series — SCP clock provider
9. series/75-scp.series — SCP platform data (dépend 8)
10. series/50-vcodec.series — video decoder (dépend 1, 9)
11. patches/quigon/mainline-mt8189-vcodec.patch — vcodec pdata (dépend 2, 10)
12. patches/quigon/mainline-mt8189-vdec-gce-fixes.patch (dépend 11)
13. patches/quigon/mainline-mt8189-vcodec-wip.patch (dépend 12)
14. patches/quigon/mainline-mt8189-vdec-working.patch (dépend 13)
15. patches/quigon/mainline-mt8189-display.patch — DVO/eDP (dépend 7)
16. patches/quigon/mainline-mtk-crtc-route-priv.patch (dépend 15)
17. patches/quigon/mainline-mt8189-rdma-golden.patch (dépend 16)
18. series/60-pcie.series — PCIe/T-PHY
19. patches/quigon/mainline-pcie-gen3-chromeos-init.patch (dépend 18)
20. series/70-smi.series — SMI (dépend 2)
21. patches/quigon/mainline-mt8189-smi-bus-sel.patch (dépend 20)
22. patches/quigon/mainline-mtk-wdt-arm-at-boot.patch
23. patches/quigon/mainline-mtk-wdt-stop-in-sleep.patch (dépend 22)
24. patches/quigon/mainline-mt8189-suspend.patch (dépend 15, 18)
25. dts/mt8189-tarkin.dts — board DTS (dépend 1, 2, 3, 4, 7, 18, 20, 24)

## 7. Dépôts GitHub examinés (hosts autorisés uniquement)

| Dépôt | Résultat | Raison |
|-------|----------|--------|
| mbgg/linux-mediatek | Linux 5.6-rc1, aucun fichier MT8189 | Trop ancien, pas de clk/dts mt8189 |
| qichenX9980/MT8189_chromebook_scp | Dépôt vide | Aucun contenu |
| kyriewu-hw/MT8189_scp | Dépôt vide | Aucun contenu |
| kyriewu-hw/MT8189_chromebook_scp | Dépôt vide | Aucun contenu |
| kyriewu-hw/MT8189_scp_image | Timeout (trop gros) | Non examiné |
| Telo-AI/android_device_mediatek_mt8189-common | Android device tree | Pas de kernel mainline |
| Kylechen0815/mt8189-linux-bsp-debug-records | BSP Android | Pas de séries mainline |
| nxfrz/kali-linux-arm64-asus-chromebook-cm1406 | Installer | Pas de patches kernel |
| zoan37/lenovo-slim3-chromebook-omarchy (quigon) | 15 patches locaux | Pas les séries upstream |
| lore-kernel-org-archives/linux-mediatek.0 | 1 seul commit | Pas utile |

**Aucune des 9 séries MT8189 n'est accessible sur GitHub.**

## 8. Verdict

**SOURCES INTROUVABLES**

Toutes les sources déclarées pointent vers ratatoskr.run, patchwork.kernel.org, lore.kernel.org ou linux-next (git.kernel.org), qui sont hors de portée de ce sandbox (hosts autorisés limités à github.com et api.github.com).

Pour débloquer PHASE 29.9, un environnement avec accès réseau complet est nécessaire pour :
1. Cloner linux-next @ next-20261008
2. Récupérer les 8 séries depuis Patchwork/lore/ratatoskr
3. Effectuer les 3 rebases documentés
4. Appliquer le stack complet et compiler pour ARM64

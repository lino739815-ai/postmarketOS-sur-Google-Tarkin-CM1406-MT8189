# Notes matérielles — google-tarkin / ASUS CM1406

Faits tirés de la machine (projet de référence Arch) et utilisés par ce dépôt.

## Boot
- Board compatible : `google,tarkin`. SoC MT8189, noyau ChromeOS 6.6.147.
- Le firmware n'accepte qu'un noyau **signé** ; avec `dev_boot_signed_only=0`,
  les clés de développement (`/usr/share/vboot/devkeys/`) suffisent.
- Signature : `futility vbutil_kernel --repack --oldblob … --flags 0`.
  **`--flags 0x1` fige la machine après « jumping to kernel ».**
- Partition noyau : type GUID `fe3a2a5d-4f32-41a7-b725-accc3285a309`,
  attributs `S=1 T=1 P=15` (`cgpt add -i 1 -S 1 -T 1 -P 15`).
- Pas de initramfs : `noinitrd`, `root=PARTUUID=%U/PARTNROFF=1`.

## Écran
- Dalle interne pilotée par le noyau ChromeOS (DRM MediaTek).
- GPU Mali-G57 via KBase (propriétaire) ; **pas de panfrost** sur ce noyau.
  → rendu logiciel (`WLR_RENDERER=pixman`) pour `cage`.
- Pas de VT utilisable par Wayland : `SEATD_VTBOUND=0`, `LIBSEAT_BACKEND=seatd`.

## Entrées
- Clavier interne : `cros-keyboard-map` utile pour les touches multimédia.
- Pavé tactile : I2C HID, `hid_multitouch`, réglages libinput (tap + 2 doigts).

## Réseau
- MT7925 (Wi-Fi 6 + BT). Firmware dans ChromeOS, à copier dans
  `/lib/firmware/mediatek/mt7925`. Interface `wlan0` (`net.ifnames=0`).

## Audio
- `alsa-ucm-conf-cros` dans les dépôts postmarketOS ; sortie via PipeWire.

## Stockage
- Interne : eMMC (jamais touché).
- Clé : GPT ChromeOS, p1 noyau 64 Mo, p2 rootfs ext4 label `PMOS`.

## Décisions de ce port postmarketOS
- Rootfs construit depuis la minirootfs Alpine + dépôts postmarketOS
  (`postmarketos-base`), faute d'image postmarketOS pour Tarkin et faute de
  rootfs aarch64 générique publié.
- Utilisateur `user` (et non `alarm`/`lino`) : convention postmarketOS.
- Services OpenRC et non systemd : `postmarketos-base-openrc`.
- Aucun initramfs : la clé ne contient que kernel + rootfs.

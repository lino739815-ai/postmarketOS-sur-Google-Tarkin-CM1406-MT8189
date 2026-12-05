# Desktop package sets

This directory holds one package list per selectable desktop environment:

- `xfce/packages`   — XFCE (X11, can start on the ChromeOS kernel)
- `plasma/packages` — KDE Plasma (GL-only; needs a DRM render node)
- `gnome/packages`  — GNOME (GL-only; needs a DRM render node)

Each file is a plain list of package names, one per line, sourced by
`packages/manifest.sh` (via `TARKIN_PKGS_DESKTOP_XFCE_FULL`,
`TARKIN_PKGS_DESKTOP_KDE`, `TARKIN_PKGS_DESKTOP_GNOME`) and by
`scripts/install-session.sh`.

Every name in each list is checked against the Alpine aports tree by
`tests/check-packages.sh` and by `tests/test-phase27.sh`.

# Graphics on the CM1406: what is actually possible

Short version: **there is no supported hardware acceleration on this
configuration, and no desktop is presented as accelerated.**

## What the hardware offers

| Component | Reality |
|---|---|
| GPU | Mali-G57 MC2, driven by the **proprietary KBase** kernel driver in the ChromeOS kernel |
| Mesa | no `panfrost` driver exists for MT8189 in that kernel; there is no DRM render node Mesa could use |
| ChromeOS userspace | ships `libmali.so.0.54.1` (binary blob, **glibc**, r54p1) |
| postmarketOS/Alpine | musl libc, non-glibc loader |

The reference project reached the same conclusion and worked around it with a
glibc-oriented stack (Arch Linux ARM + patched `libmali` + EGL shim). That path
does not transplant to musl without a large amount of work, and nothing in it was
ever verified inside a live compositor session even on Arch.

## What this project does

1. **Console (default, verified path on this board):**
   `cage` + `foot` on `/dev/dri/card0` with `WLR_RENDERER=pixman`.
   Software rendering, one window, no GPU. This is what the reference project
   confirmed working on the CM1406 and what this repository ships.
2. **Optional Sway session** (`scripts/install-session.sh --session sway`):
   wlroots-based, starts with `WLR_RENDERER=pixman` too, so it works without any
   GPU driver. Useful for tiling, screenshots, a bar. **Software rendering at
   1920x1200** — expect it to be usable for a terminal and slow for anything
   animated.
3. **Optional XFCE** (`--session xfce`): X11 through `xorg-server` with the
   modesetting driver, `elogind` + `lightdm`. Marked **experimental and
   unverified**: the reference project reports that a GDM greeter goes black on
   this board, and SDDM was never tried.
4. **KDE Plasma / GNOME: not offered.** Both need a working DRM/EGL stack
   (KWin and Mutter will not run on pixman at this resolution), and neither was
   ever brought up on this hardware. Offering them would produce a black screen
   and a false promise.
5. **Acceleration via the vendor blob: documented as experimental only**
   (`docs/GRAPHICS.md`, this file, section below). Not enabled by any script.

## The vendor blob path (experimental, do not expect it to work yet)

What would be needed, in order:

1. a **musl** build of `libmali` for r54p1 (ChromeOS ships a glibc one; the
   reference project had to patch the glibc build's `GLIBC_ABI_DT_RELR`
   requirement, which musl does not provide at all);
2. a Wayland-EGL shim exporting `eglGetProcAddress` with the vendor symbols,
   linked `-Bsymbolic` into a private prefix;
3. a compositor that accepts an externally provided EGL device — Sway/Hyprland
   can, `cage` can, GNOME cannot;
4. DMA-BUF allocation through the vendor driver, which KBase exposes only
   through its own ioctls.

Steps 1 and 4 are hard blockers on musl. `tarkin-gpu-check` (shipped in
`rootfs/usr/local/bin`) reports what the current system actually exposes:

```sh
sudo tarkin-gpu-check
```

It prints the DRM nodes, the driver name, whether a render node exists, and which
EGL vendors Mesa loads. **If it says `render node: none`, no accelerated desktop
can work**, whatever the compositor.

## Choosing a session

```sh
sudo scripts/install-session.sh --list
sudo scripts/install-session.sh --session console     # default: cage + foot
sudo scripts/install-session.sh --session sway        # software rendered sway
sudo scripts/install-session.sh --session xfce        # experimental, X11
```

Only one program may own the screen: `install-session.sh` disables
`tarkin-console` when a session is installed, and re-enables it when you go back
to `console`. Running two compositors on one DRM node fails with
`CBackend::create() failed` (the reference project hit exactly that).

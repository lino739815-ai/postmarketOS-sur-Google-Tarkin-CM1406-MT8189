# Graphical sessions — console, XFCE, KDE Plasma, GNOME

> postmarketOS-sur-Google-Tarkin-CM1406 — ASUS Chromebook CM1406 (Google
> Tarkin, MediaTek MT8189). Phase 27.

This document describes every graphical session that can run on the CM1406, in
the order they should be tried, and with which render engine. Each rung is
declared available only after being measured on the machine — never before.

Point of departure, measured: on the ChromeOS kernel 6.6 shipped with the
board, there is **no DRM render node** (`/dev/dri/renderD*` absent), so **no
session can be GPU-accelerated today**. `docs/GPU-PANFROST.md` gives the proof
and the only known way out (mainline kernel + Panfrost). Until that path is
validated on the machine, everything below runs on the CPU.

---

## 1. The session ladder

| # | Session | Render | What it proves | Status |
|---|---------|--------|----------------|--------|
| 0 | `console` — cage + foot | direct KMS | screen, keyboard, touchpad work without a graphics server | available today |
| 1 | `minimal` — X11 + xfwm4 + panel | X11 / pixman (CPU) | X server starts, eDP panel and inputs are usable | can start (unverified) |
| 2 | `xfce` + lightdm | X11 / pixman (CPU) | a full desktop without acceleration | can start (greeter unverified) |
| 3 | `kde` — Plasma + sddm | GLES (Mali-G57 via Panfrost) | GL-only desktop; needs a render node | installed, does not start (no node) |
| 4 | `gnome` — GNOME Shell + gdm | GLES (Mali-G57 via Panfrost) | GL-only desktop; needs a render node | installed, does not start (no node) |

Rungs 3 and 4 are **conditioned**, not planned. `install-session.sh` refuses
to enable a GL-only session when `/dev/dri/renderD*` is absent, rather than
installing a desktop that would show a black panel. That is a deliberate
refusal, not an omission.

---

## 2. Why this order

- **Console first**: it depends on no graphics library. If it breaks, the
  problem is in the kernel or the disk, not the desktop. It is the point of
  return.
- **Minimal X11 next**: X11 works without GL. It separates "the display works"
  from "the 3D works". It is the most useful rung for diagnosing the eDP
  panel.
- **XFCE after**: a complete desktop on X11 + pixman. Its lightdm greeter was
  never verified on this board.
- **KDE / GNOME last**: GL-only. KWin 6 has no CPU compositor; mutter needs
  `EGL_KHR_platform_gbm` which llvmpipe does not provide. Without a render
  node they cannot present a frame.

---

## 3. How a session is declared "available"

A session is declared available only when **all three** are true, in this
order:

1. its service starts and **stays** started (`rc-service ... status`);
2. a window appears and responds (keyboard, touchpad click);
3. `tarkin-session-info` reports the expected engine, and for a GLES session:
   `verdict: hardware` and `egl_renderer` containing `Panfrost`.

A clean `dmesg` does not count. A device-tree node does not count.

---

## 4. Memory on the CM1406

The CM1406 has 4 GiB shared with the GPU. Approximate resident sizes (CPU
rendering included):

| Session | Approx. resident | Note |
|---------|-----------------|------|
| console | ~120 MiB | cage + foot |
| minimal | ~350 MiB | xfwm4 + panel + terminal |
| xfce | ~700 MiB | + lightdm, elogind, polkit |
| kde / gnome | > 1,5 GiB | unusable without GL |

These are orders of magnitude, not measurements; they serve to choose, not to
prove.

---

## 5. Known pitfalls

- **One program owns the screen.** `install-session.sh` disables
  `tarkin-console` before enabling anything else, and vice versa. Two owners
  = black panel, logs in two files.
- **seatd without a VT.** Use `seatd_opts="-s /run/seatd.sock"`; otherwise
  seatd tries to take the VT and the compositor has no seat.
- **lightdm is the weak point.** The reference project reports a black GDM
  greeter on this board. `--session xfce` states this at install time;
  `desk-min` / minimal exists to avoid it.
- **The eDP panel is the only screen.** No HDMI at installation (the pins exist
  but are not validated on this machine). A session assuming two displays
  fails.
- **No Wayland without pixman on the ChromeOS kernel.**
  `WLR_RENDERER` is written in `/etc/tarkin/console.env` at install time;
  forcing `gles2` on the current kernel gives a compositor that refuses to
  start.

---

## 6. Commands

```
tarkin-session-info              # what can render right now
tarkin-desktop --status          # what starts at boot
tarkin-desktop --xfce            # switch boot session
tarkin-desktop --none            # console only

sudo scripts/install-session.sh --list
sudo scripts/install-session.sh --session xfce
sudo scripts/install-session.sh --session console   # return to console
```

`--dry-run` shows what would be installed without changing anything.

---

## 7. What this document does not say

It does not say that KDE or GNOME will ever work on this machine. It says that
**if** a kernel ever exposes a Panfrost render node, the same commands install
them, and that until then they are refused. The difference between those two
sentences is this project's rule: we do not declare, we measure.

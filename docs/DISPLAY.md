# Internal display, brightness and external displays — ASUS CM1406 (MT8189 / Tarkin)

This document is the reference the two diagnostic tools point at
(`tarkin-display-doctor`). Every claim below is either read from the board's own
device tree / the driver that implements it, or is marked **unverified** and not
presented as a fact.

## Headline

The internal panel is an **eDP panel over the MediaTek DP/eDP transmitter**,
described with a generic `edp-panel` compatible that reads its own EDID over
the DP aux bus. HDMI / external display output is **not advertised**: the board's
DSI-to-HDMI bridge (ITE IT61620) has no upstream driver, and the USB-C DP Alt
Mode path matches no upstream compatible.

Nothing in this phase has been validated on a CM1406 panel: there is no board,
no `dtc` build and no boot in this sandbox. All of section 1–4 is **configured**,
not **validated**.

## 1. Internal panel (eDP)

### Topology

```
dispsys_config (mmsys)
  └── disp_dvo0   mt8189-edp-dvo   (pixel source, status okay)
           └── endpoint disp_dvo0_out -> edp_in
  └── edp_tx      mt8189-edp-tx    (transmitter, status okay, 4 lanes / 5400 MHz)
           ├── port@0  edp_in    <- disp_dvo0_out
           └── port@1  edp_out   -> edp_panel_in (data-lanes 0 1 2 3)
                └── aux-bus
                     └── panel    compatible = "edp-panel"
                                  power-supply = &pp3300_edp_x
                                  backlight = &backlight
```

### Evidence

All values come from the board's gpio-line-names (183 lines) in the verbatim
ChromeOS 6.6 tree kept at
`kernel/mainline/dts/reference/chromeos-6.6/mt8189-skywalker-tarkin.dts`, and
from `mt8189.dtsi` (the Genio 520/720 EVK SoC description this file #includes).

| Fact | Value | Source |
|------|-------|--------|
| panel compatible | `edp-panel` | mainline `drivers/gpu/drm/panel/panel-edp.c` |
| panel power | GPIO 25 `EN_PP3300_EDP_X` (`pp3300_edp_x`) | board gpio-line-names |
| backlight enable | GPIO 13 `EDP_BL_EN_1V8` | board gpio-line-names |
| backlight PWM | GPIO 29 `BL_PWM_1V8` via `disp_pwm0` | board gpio-line-names + mt8189.dtsi |
| lanes | 4 (0 1 2 3) | mt8189.dtsi `edp_tx` |
| link rate | 5400 MHz | mt8189.dtsi `edp_tx` |
| HPD | none (`no-hpd`); EC GPIO 27 | board gpio-line-names |

### What is deliberately absent

- **No panel model, timings, resolution or refresh rate.** The `edp-panel`
  driver reads the EDID from the panel itself over the aux bus. Writing a
  guessed timing here would replace a measurement with a guess that looks right
  until the first panel variant ships.
- **`use-aux-bus` is retained as documentation of intent only.** `mtk_dp`
  populates the DP aux-bus for an eDP bridge unconditionally
  (`devm_of_dp_aux_populate_bus`) and does not read this property; the driver
  decides eDP vs external-monitor from the bridge's compatible, not from a DT
  property.

## 2. Brightness / backlight

### Topology

The backlight is **PWM through the display PWM block, gated by a GPIO enable**:

```dts
backlight: backlight {
    compatible = "pwm-backlight";
    pwms = <&disp_pwm0 0 500000>;
    enable-gpios = <&pio 13 GPIO_ACTIVE_HIGH>;   /* GPIO 13, EDP_BL_EN_1V8 */
    brightness-levels = <0 1023>;
    num-interpolated-steps = <1023>;
    default-brightness-level = <576>;
};
```

`disp_pwm0` is enabled with its pin (GPIO 29, `BL_PWM_1V8`). Its clocks are the
SoC's business and are deliberately not restated.

### Kernel configuration

- `CONFIG_PWM=y`, `CONFIG_PWM_MTK_DISP=y`
- `CONFIG_BACKLIGHT_CLASS_DEVICE=y`, `CONFIG_BACKLIGHT_PWM=y`

`BACKLIGHT_CLASS_DEVICE` is the load-bearing parent: if it ever became `=m`,
the panel would silently not bind.

### Userspace

- `brightnessctl` is installed (`TARKIN_PKGS_CONSOLE`). It detects backlight
  devices itself and never assumes a fixed device name. It reads current and
  max brightness and sets safely, rejecting invalid values.
- The console user needs write access to `/sys/class/backlight/*/brightness`
  (seatd/video group). The doctor reports whether the node is writable rather
  than assuming it.

Nothing has been measured on a panel: no backlight device exists until a kernel
binds `disp_pwm0`.

## 3. HDMI / external displays (not advertised)

### The hardware route

The CM1406's single external route is:

```
DSI0 -> ITE IT61620 (DSI-to-HDMI bridge, I2C6 at 0x58)
             GPIO 63/64  AP_I2C_HDMI_SCL/SDA
             GPIO 135    EN_HDMI_PWR
             GPIO 127    reset
             GPIO 128    interrupt
             GPIO 139    HPD
```

### Why it is not enabled

`ite,it61620` appears **zero times in `torvalds/linux`**. The three ITE bridge
drivers upstream (`it6263`, `it6505`, `it66121` — DSI->HDMI, eDP->HDMI,
DPI->HDMI) claim none of this part's registers or its compatible string. There
is no driver to bind, so no `hdmi-connector` or `ite,it61620` node is enabled
in the device tree.

### USB-C DisplayPort Alt Mode

`dp_tx` at `0x11b60000` -> `DVO1` uses the `mt8189-dp-tx` compatible, which no
upstream driver accepts (`mediatek,dp.yaml` lists `mt8188-edp-tx` and
`mt8195-edp-tx`, not this). It is not enabled for the same reason.

### What the project does instead

- `tarkin-display-doctor` reports `external-hdmi` as `unsupported` — a distinct
  state from `driver_missing` or `not_validated`, with the exact missing
  dependency named.
- No HDMI capability is advertised to userspace, no desktop integration is
  added for it, and no test pretends a connector exists.

The precise missing dependency: an upstream `ite,it61620` DSI-to-HDMI bridge
driver (or a mainline `mt8189-dp-tx` compatible in `mediatek,dp.yaml`). Until
one exists, HDMI/external display is **unsupported**, not "coming soon".

## 4. Kernel configuration

Display-related symbols in
`kernel/mainline/config/tarkin-mainline.fragment` (display section):

| Symbol | Value | Role |
|--------|-------|------|
| `CONFIG_DRM` | y | DRM core |
| `CONFIG_DRM_MEDIATEK` | y | MediaTek DRM driver |
| `CONFIG_DRM_MEDIATEK_DP` | y | DP/eDP transmitter driver (mtk_dp) |
| `CONFIG_PHY_MTK_EDP` | y | eDP PHY |
| `CONFIG_DRM_PANEL_EDP` | y | EDID-reading eDP panel |
| `CONFIG_DRM_DISPLAY_DP_AUX_BUS` | y | DP aux bus (panel talks on it) |
| `CONFIG_PWM` | y | PWM core |
| `CONFIG_PWM_MTK_DISP` | y | MediaTek display PWM |
| `CONFIG_BACKLIGHT_CLASS_DEVICE` | y | backlight class (load-bearing parent) |
| `CONFIG_BACKLIGHT_PWM` | y | PWM backlight driver |

Deliberately **absent**: `CONFIG_DRM_MEDIATEK_HDMI` — the board has no MediaTek
HDMI block, so enabling it would select a driver for hardware that does not
exist here.

## 5. Packages and services

Packages (in `packages/manifest.sh`):

- `TARKIN_PKGS_GRAPHICS`: `libdrm`, `mesa`, `mesa-egl`, `mesa-gbm`,
  `mesa-dri-gallium`, `mesa-gles` — userspace DRM/KMS and rendering.
- `TARKIN_PKGS_CONSOLE`: `brightnessctl` (CLI brightness utility), `libinput`
  (touchpad gestures/settings), `seatd` (DRM/KMS seat access).

OpenRC services enabled by `install/install-usb.sh` (default runlevel):

- `dbus`, `elogind`, `upower` — power + seat management.
- `seatd` — so a desktop session can own the DRM node.
- Exactly one screen owner: the chosen desktop's service, or
  `tarkin-x`/`tarkin-console` as fallback. No duplicate services.

`seatd` is enabled exactly once; `upower` and `dbus` exactly once.

## 6. Diagnostic tool: tarkin-display-doctor

Read-only. Reports (human-readable and `--json`):

| Level | Meaning |
|-------|---------|
| `drm_device` | /dev/dri/card0 present |
| `drm_driver` | driver bound to card0 |
| `connector` | DRM connectors, their status and modes |
| `panel` | connected panel (eDP via aux bus) |
| `backlight` | /sys/class/backlight device |
| `backlight-writable` | brightness writable by the console user |
| `external-hdmi` | `unsupported` (IT61620 has no driver) |
| `brightness-utility` | brightnessctl present |
| `validated` | `not_validated` (no panel driven yet) |

States: `detected`, `configured`, `driver_missing`, `unsupported`,
`not_validated`. Exit 0 ok / 1 level failed / 3 not a CM1406.

`/dev/dri/card0` existing is **not** proof the display works: the node can
exist with no connector bound, or a connector with no modes.

## 7. Implemented / configured / detected / validated

| Item | Status | Basis |
|------|--------|-------|
| eDP panel node + endpoints | configured | DTS (not compiled here) |
| DRM/panel/backlight config | configured | Kconfig fragment (not built here) |
| brightnessctl utility | implemented | package + script |
| backlight GPIO enable | configured | DTS (GPIO 13) |
| HDMI / external display | unsupported | no upstream driver |
| Panel driven, mode set | not validated | no board |
| `/dev/dri/card0` | detected (only on a booted system) | runtime read |

## 8. Remaining blockers

1. No upstream `ite,it61620` driver → HDMI is unsupported.
2. No `mt8189-dp-tx` compatible accepted upstream → USB-C DP Alt Mode not enabled.
3. No `dtc` build or kernel compile in this sandbox → DT not compile-checked.
4. No board → panel EDID, backlight range and DRM modes are all unmeasured.
5. `use-aux-bus` is intent-only (not read by mtk_dp) — correct, but worth
   re-checking if `mtk_dp` ever gates on it.

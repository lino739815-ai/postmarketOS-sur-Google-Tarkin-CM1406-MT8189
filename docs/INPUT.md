# Internal keyboard and touchpad — ASUS CM1406 (MT8189 / Tarkin)

This document is the reference the two diagnostic tools point at
(`tarkin-input-doctor`). Every claim below is either read from the board's own
device tree / the driver that implements it, or is marked **unverified** and not
presented as a fact.

Nothing in this phase has been validated on a CM1406: no board, no kernel
compile and no boot in this sandbox. All of section 1–4 is **configured**, not
**validated**.

## 1. Internal keyboard

### Controller and transport

The keyboard is scanned by the ChromeOS Embedded Controller and presented to
the AP as an evdev input device by `cros_ec_keyb`. The EC sits on the SPI bus:

```
spi0 @ 0x11010800  (CS GPIO69-72, interrupt GPIO132, mt8189-spi)
└── ec@0           compatible = "google,cros-ec-spi"
    └── i2c_tunnel ...
    └── keyboard_controller: keyboard-controller   (inside cros_ec)
             compatible = "google,cros-ec-keyb"
             keypad,num-rows = <8>
             keypad,num-columns = <18>
             google,needs-ghost-filter
             function-row-physmap (T1-T13 + 0x02,0x09)
             linux,keymap (110 entries)
```

### Evidence

All GPIO numbers and addresses come from the board's gpio-line-names (183
lines) in the verbatim ChromeOS 6.6 tree kept at
`kernel/mainline/dts/reference/chromeos-6.6/mt8189-skywalker-tarkin.dts`.
The keymap (110 entries) was generated mechanically by parsing the ChromeOS
`include/dt-bindings/input/cros-ec-keyboard.h` header and the board's
`mt8189-skywalker-tarkin-kb-cm1406.dtso` overlay, not hand-typed:

- 15 `CROS_TOP_ROW_KEYMAP_V30` entries (T1-T13 + 0x02,0x09)
- 77 `CROS_MAIN_KEYMAP_V30` entries
- 18 CM1406 overlay keys (BACK, REFRESH, ZOOM, SCALE, SYSRQ, BRIGHTNESSDOWN/UP,
  DICTATE, ACCESSIBILITY, PLAYPAUSE, MICMUTE, MUTE, VOLUMEDOWN/UP, BACKSLASH,
  FN, 102ND, YEN)
- 96 unique positions; 14 duplicates are top-row remaps (correct)

`linux,keymap` is load-bearing: `cros_ec_keyb` refuses to probe without it.
The keyboard node is a **child of `cros_ec`** (sibling of `i2c_tunnel`), not at
top level — a top-level keyboard node would never be reached by the driver.

### Standard function vs special keys

Standard alphanumeric and modifier keys work through the normal evdev path.
Chromebook special keys (top row: back/refresh/fullscreen/...; fn; search) are
present in the keymap, but their behaviour depends on what the desktop binds
them to. This project documents no special-key behaviour beyond "a keycode is
produced"; no multimedia or brightness keys are wired to a daemon.

### Kernel configuration

- `CONFIG_KEYBOARD_CROS_EC=m` — the EC keyboard consumer
- `CONFIG_I2C_MT65XX=y`, `CONFIG_I2C_CROS_EC_TUNNEL=m` — the EC's I2C tunnel
- `CONFIG_MFD_CROS_EC_DEV=y` — the EC MFD core (enables the backlight LED)

### Keyboard backlight

If the fitted keyboard has one, `CROS_KBD_LED_BACKLIGHT=m` (with
`CONFIG_LEDS_CLASS=m`) exposes it as `/sys/class/leds/*kbd_backlight*`. The
existing `tarkin-kbd-backlight` script toggles it through `brightnessctl`. No
backlight is assumed to exist: the script does nothing if no LED is found.

## 2. Touchpad

### Controller and bus

The trackpad sits on **AP_I2C_TCHPAD = i2c7** (GPIO 65 = SCL_1V8, GPIO 66 =
SDA_1V8, 400 kHz), interrupt GPIO 125 (`TCHPAD_INT_ODL`), supply `pp3300_s3`.
The EC decides at power-on which part is fitted, so **both candidates are
described**, each at its own address, each at `fail-needs-probe` semantics via
`status = "okay"` with the understanding that an absent device simply never
answers:

```
&i2c7 (clock-frequency 400000, pinctrl i2c_tchpad_pins GPIO 65/66)
├── trackpad: trackpad@15     compatible = "hid-over-i2c"
│     reg = <0x15>
│     interrupts-extended = <&pio 125 IRQ_TYPE_LEVEL_LOW>
│     hid-descr-addr = <0x0001>
│     post-power-on-delay-ms = <10>
│     vcc-supply = <&pp3300_s3>
│     wakeup-source
│     status = "okay"
└── trackpad_elan: trackpad@2c   compatible = "elan,ekth3000"
      reg = <0x2c>
      interrupts-extended = <&pio 125 IRQ_TYPE_LEVEL_LOW>
      vcc-supply = <&pp3300_s3>
      wakeup-source
      status = "okay"
```

### Evidence

- Address 0x15 as the part the mainline `mt8189-skywalker.dtsi` expects,
  `hid-over-i2c`, `hid-descr-addr = <0x0001>`, `post-power-on-delay-ms = <10>`
  — from the board's own mainline reference tree.
- Address 0x2c `elan,ekth3000` — the ChromeOS alternative on the same bus.
- GPIO 65/66 = AP_I2C_TCHPAD_SCL/SDA_1V8 — board gpio-line-names. (GPIO 64 is
  `AP_I2C_HDMI_SDA`, not the touchpad; the earlier "64/65" claim was wrong.)
- INT GPIO 125 = TCHPAD_INT_ODL — board gpio-line-names.

### Why hid-over-i2c, not elan_i2c alone

`hid-over-i2c` is the generic I2C-HID binding: the device reports its own HID
descriptor, so multitouch, clickpad pressure and standard gestures arrive
through `hid-multitouch` with no per-vendor knowledge. `elan_i2c` only binds
`elan,ekth3000` and only when the Elan part is fitted. The generic path covers
both parts on this bus — exactly what a board with a runtime-decided trackpad
needs. A HID device that is absent fails its first report read and unbinds
cleanly ("not fitted") rather than blocking the bus.

### Kernel configuration

- `CONFIG_I2C_HID=m`, `CONFIG_I2C_HID_OF=m`, `CONFIG_I2C_HID_OF_ELAN=m`
- `CONFIG_HID_MULTITOUCH=m` — multitouch, two-finger scroll, click-drag
- `CONFIG_MOUSE_ELAN_I2C=m` — for the Elan variant

### Userspace

- `libinput` is installed (`TARKIN_PKGS_CONSOLE`) — XFCE, KDE Plasma and GNOME
  all read the touchpad through libinput.
- `tarkin-touchpad` binds the device to `hid-multitouch` and ships
  `/etc/libinput/local-overrides.quirks` (AttrPressureRange for click-drag).
- `xf86-input-libinput` is in every desktop set (XFCE, KDE, GNOME, minimal).

## 3. Kernel configuration (input section)

| Symbol | Value | Role |
|--------|-------|------|
| `CONFIG_KEYBOARD_CROS_EC` | m | EC keyboard consumer |
| `CONFIG_I2C_MT65XX` | y | EC SPI/I2C tunnel |
| `CONFIG_I2C_CROS_EC_TUNNEL` | m | EC I2C tunnel |
| `CONFIG_MFD_CROS_EC_DEV` | y | EC MFD core |
| `CONFIG_I2C_HID` | m | I2C-HID transport |
| `CONFIG_I2C_HID_OF` | m | I2C-HID device-tree binding |
| `CONFIG_I2C_HID_OF_ELAN` | m | Elan quirk handling |
| `CONFIG_HID_MULTITOUCH` | m | multitouch clickpad |
| `CONFIG_MOUSE_ELAN_I2C` | m | elan_i2c driver |
| `CONFIG_LEDS_CLASS` | m | LED class (keyboard backlight parent) |
| `CONFIG_CROS_KBD_LED_BACKLIGHT` | m | EC keyboard backlight LED |

## 4. Packages and services

Packages (in `packages/manifest.sh`):

- `TARKIN_PKGS_CONSOLE`: `libinput`, `brightnessctl`, `seatd`.
- Desktop sets (XFCE, KDE Plasma, GNOME, minimal): `xf86-input-libinput`,
  `elogind`, `polkit`.

OpenRC services enabled by `install/install-usb.sh` (default runlevel):

- `seatd` — DRM/KMS seat access for input devices.
- `tarkin-touchpad` — binds the trackpad to hid-multitouch at boot.
- `dbus`, `elogind`, `upower` — power + seat management.

No duplicate services: each is enabled exactly once.

## 5. Diagnostic tool: tarkin-input-doctor

Read-only. Reports (human-readable and `--json`):

| Level | Meaning |
|-------|---------|
| `keyboard-device` | evdev keyboard input device present |
| `keyboard-transport` | EC on SPI (cros_ec_spi) |
| `keyboard-keymap` | keymap presence implied by a bound device |
| `keyboard-backlight` | `/sys/class/leds/*kbd_backlight*` |
| `touchpad-device` | HID touchpad device present |
| `touchpad-bus` | i2c bus 7 present |
| `touchpad-driver` | hid-multitouch or elan_i2c bound |
| `touchpad-multitouch` | hid-multitouch bound (gestures available) |
| `libinput` | libinput installed |
| `validated` | `not_validated` (nothing exercised yet) |

States: `detected`, `configured`, `driver_missing`, `unsupported`,
`not_validated`. Exit 0 ok / 1 level failed / 3 not a CM1406.

An input device is **not** proof a keypress or gesture reaches userspace: the
keymap may translate it to nothing, and nothing here has been clicked on a
CM1406.

## 6. Implemented / configured / detected / validated

| Item | Status | Basis |
|------|--------|-------|
| keyboard_controller in cros_ec | configured | DTS (not compiled here) |
| linux,keymap (110 entries) | configured | DTS (generated from headers) |
| trackpad@15 hid-over-i2c + trackpad@2c elan | configured | DTS (not compiled here) |
| I2C-HID / hid-multitouch config | configured | Kconfig fragment (not built here) |
| libinput package | implemented | package installed |
| tarkin-touchpad script | implemented | rootfs script |
| Keyboard backlight | configured (conditional) | CROS_KBD_LED_BACKLIGHT |
| Keypress/gesture proven | not validated | no board |
| Special-key desktop bindings | not validated | no desktop tested |

## 7. Remaining blockers

1. No `dtc` build or kernel compile in this sandbox → DT not compile-checked.
2. No board → neither keyboard nor touchpad has been probed; no keycode or
   gesture has been observed on a CM1406.
3. The EC decides at power-on which trackpad part (0x15 or 0x2c) is fitted;
   the AP cannot tell which one without reading a HID descriptor at runtime.
4. No special-key behaviour is implemented or verified beyond "a keycode is
   produced" — desktop integration (Phase 27) must bind top-row/fn keys.

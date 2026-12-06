# Troubleshooting — postmarketOS on the ASUS CM1406

Work through these in this order; the first two change nothing:

1. `sudo bash scripts/preflight-tarkin.sh` — before installing
2. `sudo bash scripts/check-usb.sh --full` — after installing, or when it stops booting
3. `sudo tarkin-diag` — once the system is up, on the stick

If a message is quoted below, it is the exact text the script prints, so you can
search for it.

---

## Installation

### "No USB stick detected"

The stick is not being seen as a USB device.

```sh
dmesg | tail -20
ls /sys/block
```

- Unplug it, wait 5 seconds, and plug it back in **without** opening the Files
  app.
- Try another port (not a hub) and another stick.
- A USB 3 stick in a USB 2 port works, just more slowly.

### "/dev/sda is in use"

ChromeOS has mounted the stick. The message lists the processes and mounts
holding it.

- Close the file manager windows.
- Use "Eject" in the Files app, then unplug and replug.
- Run the installer again: it resumes where it stopped.

### "The kernel still sees the OLD partition table"

After repartitioning, the kernel sometimes keeps the old table cached.

```sh
sudo partx -u /dev/sda ; sudo blockdev --rereadpt /dev/sda
```

Simpler, and usually enough: unplug, replug, and run `sudo bash install.sh`
again.

### Download interrupted

Run the same command again. The download resumes (`curl -C -`) and finished
steps are skipped. State is in `/var/tmp/tarkin-install/state`, the log in
`/var/tmp/tarkin-install.log`.

### "The postmarketOS package set could not be installed"

The stick still boots, but with a plain Alpine userland. Check the mirror is
reachable:

```sh
curl -sSI https://mirror.postmarketos.org/postmarketos/
```

Then run the installation again: only the package step is repeated.

### "apk update failed"

- ChromeOS has no internet, or the network filters the mirrors;
- try tethering from a phone;
- run it again: the step resumes.

---

## Boot

### `Ctrl+U` does nothing

The external-boot flag is not set, or the stick is not being seen.

```sh
crossystem dev_boot_external dev_boot_usb dev_boot_signed_only devsw_boot
```

`devsw_boot` must be `1` (developer mode), `dev_boot_signed_only` must be `0`,
and one of the USB flags must be `1`. If not:

```sh
sudo bash scripts/repair-boot.sh
```

Some firmware versions do not show the menu entry: press `Ctrl+U` directly on the
"OS verification is OFF" screen.

### Firmware logo freezes, black screen, or "jumping to kernel" and then nothing

1. Wait **three minutes**.
2. Power off (hold the button), unplug the stick, `Ctrl+D` to return to ChromeOS.
3. `sudo bash scripts/check-usb.sh --full`: look at the **signature** and the
   **modules**.

Known causes, by what the report says:

| Report line | Cause | Fix |
|---|---|---|
| `signature: INVALID` | the kernel was not (re)signed | `scripts/repair-boot.sh` |
| `modules dirs :` empty | the modules step failed | run the installation again |
| `kernel : 6.6.x` ≠ modules `6.6.y` | ChromeOS was updated | `scripts/repair-boot.sh` |
| `terminal : MISSING` | the packages were not installed | run the installation again |

If you edited the kernel command line, go back to the reference one:

```sh
sudo bash scripts/set-cmdline.sh --reset
```

### It boots but the screen stays black after the terminal

```sh
cat /var/log/tarkin-console.log
```

The console log is also written to the stick at `/var/log/tarkin-console.log`,
readable from ChromeOS with `sudo bash scripts/check-usb.sh --full`.

---

## Once it is running

### The keyboard types the wrong characters

The default layout is `fr` (AZERTY). For QWERTY:

```sh
sudo sed -i 's/^XKB_DEFAULT_LAYOUT=.*/XKB_DEFAULT_LAYOUT=us/' /etc/tarkin/console.env
sudo rc-service tarkin-console restart
```

At installation time, `--keymap us` does the same thing.

The password chosen during installation is typed on a QWERTY screen and then
used on a system whose layout is `fr`, which is why the installer recommends
letters whose key is the same on both layouts
(`b c d e f g h i j k l n o p r s t u v x`).

### No Wi-Fi

```sh
sudo tarkin-wifi --list                 # visible networks
sudo tarkin-wifi "MyNetwork"            # connect (passphrase prompted)
ip -brief addr                          # an IPv4 address must appear on wlan0
sudo wpa_cli -i wlan0 status            # wpa_state=COMPLETED
dmesg | grep -i mt7925                  # firmware missing?
```

If `dmesg` reports missing firmware, run this from ChromeOS:

```sh
sudo bash scripts/kernel-sync.sh --diff      # what the stick is missing
sudo bash scripts/kernel-sync.sh --update    # recopy modules + firmware, re-sign
```

`--update` is better than `repair-boot.sh` alone: it also writes the manifest of
checksums, which makes the stick verifiable afterwards (`--verify`) and tells you
whether it is up to date. Details: [KERNEL.md](KERNEL.md).

### No sound, or sound on the wrong output

```sh
sudo tarkin-audio                      # state: card, UCM verb, route, volumes
sudo tarkin-audio --test               # speakers
sudo tarkin-audio --test --headphones  # headphones
sudo tarkin-audio --mic-test           # internal or headset microphone
python3 /usr/local/libexec/tarkin/audio-jack --status   # jack detection
dmesg | grep -i "rt5650\|mt8189"        # codec did not probe?
```

If the UCM verb does not load, routing is wrong even when the card appears:
`alsaucm -c mt8189_rt5650 list _verbs` must print `HiFi`. See
[AUDIO.md](AUDIO.md) for the PCM map and the known limitations — including the
DPCM front-end gap; `tarkin-audio` reports each front end as `opens` or
`REFUSED`.

### Bluetooth finds nothing

```sh
rfkill list bluetooth
sudo rc-service bluetooth status
sudo bluetoothctl show                 # a controller must answer
lsusb | grep 13d3                      # 13d3:3602 expected (unconfirmed)
```

Bluetooth has **never** been validated on this board. `BT_KILL_1V8_L` (GPIO 145)
and `WIFI_KILL_1V8_L` (GPIO 146) are the two hardware kill lines; this project
does not drive them. See [NETWORK.md](NETWORK.md).

### The kernel needs updating after a ChromeOS update

```sh
sudo bash scripts/kernel-sync.sh --diff
sudo bash scripts/kernel-sync.sh --update
```

Then, on the stick: `sudo bash scripts/kernel-sync.sh --verify`. Until the three
steps in [KERNEL.md](KERNEL.md) §5 have run on the board, the update is
incomplete.

### The terminal does not restart after being closed

```sh
sudo rc-service tarkin-console status
sudo tail -n 50 /var/log/tarkin-console.log
sudo rc-service tarkin-console restart
```

### The stick is full

```sh
df -h /
sudo apk cache clean
```

An 8 GB stick is enough for the system; 16 GB is more comfortable.

---

## Going back

- **Back to ChromeOS**: power off, unplug the stick, power on, `Ctrl+D`.
- **Reclaim the stick**: `sudo mkfs.ext4 -L BLANK /dev/sda` (or any formatting
  tool). Nothing important is stored anywhere else.
- **Turn off developer mode**: this is a full ChromeOS reset (`Ctrl+D` from the
  recovery menu). Do not do it if you want to reuse the stick later.

## Still stuck

Collect the evidence and open an issue; see
[../CONTRIBUTING.md](../CONTRIBUTING.md).

```sh
sudo bash scripts/check-usb.sh --full > /tmp/check.txt
sudo tarkin-diag > /tmp/diag.txt
cat /etc/tarkin/version
```

The first file explains what the stick *is*; the second explains what the machine
*sees*. Both are read-only, and neither contains your Wi-Fi passphrase.

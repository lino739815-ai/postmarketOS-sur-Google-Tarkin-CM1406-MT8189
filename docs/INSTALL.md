# Installing postmarketOS on the CM1406

Two ways to get the files onto the Chromebook. Neither needs SSH, a second Linux
machine, or opening the device.

## A. From the Chromebook (recommended)

```sh
# 1. get the project (browser download of the ZIP works too, git is often absent)
cd ~/Downloads
git clone https://github.com/lino739815-ai/postmarketOS-sur-Google-Tarkin-CM1406-MT8189
cd postmarketOS-sur-Google-Tarkin-CM1406-MT8189

# 2. check everything, change nothing
sudo bash scripts/preflight-tarkin.sh

# 3. install (the stick will be erased; you will be asked twice)
sudo bash install.sh
```

Two shells are available on the Chromebook and they are not equivalent:

| Shell | How | Can run `sudo` | Keyboard |
|---|---|---|---|
| crosh terminal (`Ctrl+Alt+T`, then `shell`) | browser window | **no** | correct layout |
| VT2 (`Ctrl+Alt+Refresh`, login `chronos`) | real console | **yes** | US QWERTY only |

`install.sh` needs `sudo`, so it must run in **VT2**. Downloads and unzipping can
be done in the crosh terminal; `/var/tmp` and `~/Downloads` are shared.

## B. From a Linux PC

The PC cannot sign a kernel for the Chromebook unless it has the ChromeOS
developer keys, which live in the Chromebook's root filesystem. So the PC only
prepares the payload:

```sh
./build.sh --release
# copy dist/postmarketOS-CM1406-<version>.tar.gz to the Chromebook
```

## What the installer asks

1. **Which USB disk** — only disks whose `sysfs` path contains `/usb` are listed;
   the internal eMMC is never offered.
2. **Password for `user`** (twice, hidden). Rules: at least 8 characters, no `:`,
   ASCII only, not a common password. Because the VT2 console is QWERTY while the
   stick uses your layout, it suggests letters that occupy the same key on both
   (`b c d e f g h i j k l n o p r s t u v x`).
3. **Wi-Fi network** — reused from ChromeOS when possible; the passphrase is
   asked if it is not stored in the clear.
4. **Final confirmation** — type the device name.

## Options

```sh
sudo bash install.sh --dry-run              # plan only, nothing written
sudo bash install.sh --keymap us            # QWERTY instead of AZERTY
sudo bash install.sh --wifi-ssid "MyWifi"   # skip the ChromeOS lookup
sudo bash install.sh --fresh                # ignore an interrupted install
sudo bash install.sh --pmos /var/tmp/alpine-minirootfs-*.tar.gz
```

Three options added in phase 2 choose the software stack. All three are
validated before anything is written, and `--dry-run` prints the resulting plan.

| Option | Effect | Default |
|---|---|---|
| `--network wpa` | `wpa_supplicant` + `dhcpcd`, config `wpa_supplicant-wlan0.conf` | **yes** (this is what the Arch reference project uses) |
| `--network nm` | `NetworkManager` replaces both; the other two services are removed from the runlevel, never enabled alongside | no — **unverified on this board** |
| `--with-pipewire` | `pipewire` + `wireplumber` + `pipewire-alsa`, started as a **per-user daemon** by `tarkin-audio-tools` (OpenRC has no user services) | no — plain ALSA is the default |
| `--experimental-gpu` | `mesa-vulkan-panfrost` + `vulkan-loader` userspace | no — it cannot work until the kernel exposes a DRM render node (`docs/GRAPHICS.md`) |
| `--kernel-slot` | reserve a **third** partition, 64 MiB, label `KERN-EXP`, for the experimental mainline kernel. Parked at priority 4: it is never booted by itself | no |

### `--kernel-slot`: what it does and does not do

The option only reserves the space. It does **not** put a kernel in it, does not
change the priority of partition 1, and does not touch the firmware. On a
32 GiB stick it costs 64 MiB; on a smaller one, the installer refuses if the
remaining root filesystem would fall under 3 GiB.

```
p1  KERN-A   8192   + 64 MiB   kernel   priority 15, tries 1   (ChromeOS kernel, unchanged)
p2  PMOS    139264 + ...       data     the root filesystem (shorter by 64 MiB)
p3  KERN-EXP end-64MiB 64 MiB  kernel   priority 4, tries 1    (empty until you fill it)
```

Filling it, arming it and going back are the subject of `docs/BOOT-SELECTION.md`
(`scripts/kernel-select.sh --install / --arm / --restore`). Nothing happens
until you run `--arm`, and `--restore` puts the priorities back exactly as the
installer wrote them.

The choice is **recorded in the resume state**: a `--resume` run must carry
`--kernel-slot` again if the first run had it, otherwise the installer stops
rather than producing a stick whose partition table and state disagree.

Never enable both network stacks: the installer removes the unused one from
`/etc/runlevels/*` explicitly. `tests/test-network.sh` and
`tests/test-install-phases.sh` fail if that guarantee is broken.

Environment variables for unattended runs: `CONFIRM_ERASE=/dev/sdX`,
`TARKIN_PASSWORD_FILE=/path` (first line = password), `ALLOW_NO_WIFI=1`,
`ALLOW_NO_PKGS=1`, `WIFI_COUNTRY=FR`, `FORCE_BOARD=1`.
The full list: `sudo bash install/install-usb.sh --help`.

The desktop user is `user` by default; `TARKIN_USER=name` changes it, and every
shipped service that needs to know it (`tarkin-audio-tools`) is rewritten from
its `@TARKIN_USER@` placeholder during the copy. The account is put in
`video input render audio seat wheel plugdev`: without `render` and `audio` a
desktop session cannot use the GPU nodes or the sound card it is allowed to use.

## Resuming

Everything is recorded in `/var/tmp/tarkin-install/state`; the log is
`/var/tmp/tarkin-install.log`. Re-run the same command and answer `y` to resume.
The stick is repartitioned only if the partition step did not complete.

## After the first boot

```sh
sudo tarkin-wifi "MyWifi"        # if not configured at install time
sudo tarkin-wifi --status        # driver, firmware, rfkill, association
sudo tarkin-audio --test         # check the speakers
sudo tarkin-gpu-check            # what graphics are available (expect software)
sudo tarkin-diag                 # full report, to attach to a bug report
sudo tarkin-update --check       # pending updates, kernel untouched
```

## Removing the stick

Nothing is written outside the stick. To go back to a plain USB drive:
`sudo mkfs.ext4 -L DATA /dev/sda` (or any formatting tool). ChromeOS is untouched
and boots normally with the stick unplugged, at the "OS verification is OFF"
screen → `Ctrl+D`.

## Unattended example

```sh
printf 'strongPASSword\n' > /var/tmp/pw && chmod 600 /var/tmp/pw
sudo env CONFIRM_ERASE=/dev/sda \
     TARKIN_PASSWORD_FILE=/var/tmp/pw \
     WIFI_SSID="MyWifi" WIFI_PASS="secret123" \
     bash install.sh
rm -f /var/tmp/pw
```

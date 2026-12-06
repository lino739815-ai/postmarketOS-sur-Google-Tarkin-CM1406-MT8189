# packages/linux-tarkin

**Not a buildable package — documentation on purpose.**

On the ASUS CM1406 (google-tarkin, MT8189) the booting kernel is the signed
ChromeOS kernel. It cannot be replaced by a package built here:

| Requirement | Reality |
|---|---|
| mainline device tree | none exists for MT8189 / "skywalker-tarkin" |
| DTBOs (keyboard, backlight, touchscreen) | shipped inside the ChromeOS FIT |
| GPU | proprietary KBase driver; no panfrost for this SoC in mainline |
| panel / codec / EC bindings | ChromeOS-only |
| firmware signature | Depthcharge verifies the FIT built from the stock image |

What the project does instead:

1. reads the running kernel partition (`futility vbutil_kernel --repack`),
2. re-signs it with the ChromeOS developer keys and `--flags 0`,
3. writes it back and verifies it (`scripts/repair-boot.sh` does the same after a
   ChromeOS update),
4. copies `/lib/modules/$(uname -r)` and `/lib/firmware` from ChromeOS so the
   modules always match.

## What a real port would need

If someone later wants a mainline kernel, the work is (in this order):

1. a `mt8189-skywalker-tarkin.dts` upstream, including the panel, the RT5650
   codec wiring, the Elan touchpad, the MT7925 PCIe bridge, the EC over SPI, the
   `sbs` battery and `ucsi`;
2. a DRM driver for the MediaTek display controller of this SoC (mtk-drm does
   not know mt8189);
3. either a panfrost bring-up for Mali-G57 on this bus, or a vendor blob that
   loads on musl;
4. a depthcharge-compatible FIT build (`mkimage` + `deviceinfo_depthcharge_board`)
   so the firmware accepts it;
5. suspend/resume on the EC, which is the hardest part on Chromebooks.

Until then, this package stays a README: shipping an APKBUILD that cannot
produce a booting kernel would be worse than no package.

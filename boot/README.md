# boot/

Reference material for the boot chain (the code lives in `install/` and
`scripts/`):

| File | What it is |
|---|---|
| `cmdline.txt` | the exact kernel command line written into the FIT image |
| `layout.txt` | the GPT layout of the stick, with sector numbers |
| `README.md` | this file |

Changing `cmdline.txt` here changes nothing by itself: the strings are used from
`scripts/lib-tarkin.sh` and `install/install-usb.sh`, and `tests/test-boot.sh`
asserts that all three copies agree. To change the command line of an existing
stick, use `scripts/set-cmdline.sh`.

See `docs/BOOT.md` for the full chain: firmware → Depthcharge → signed FIT
kernel → ext4 root → OpenRC → `tarkin-console`.

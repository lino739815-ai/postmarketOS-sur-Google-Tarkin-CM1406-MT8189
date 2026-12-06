# The pre-phase-23 Tarkin UCM profile, kept for reference only

**Nothing here is installed.** `install/install-usb.sh` copies the whole
`rootfs/` tree, so anything under `rootfs/usr/share/alsa/ucm2/` ships. These two
files were moved out of that tree in phase 23 so they cannot be installed by
accident.

## What this is

`mt8189_rt5650/HiFi.conf` and its verb file are the profile this project shipped
from phase 15 to phase 22: a hand-written sequence of `cset` calls naming mixer
controls one by one, with `SectionDevice` entries for "Speaker", "Headphone",
"Internal Mic", "Mic" and "HDMI".

## Why it was retired

Three defects, in order of weight:

1. **No `BootSequence` routing the DPCM front ends.** This card is DPCM: its
   front-end PCMs refuse `hw_params` until they are routed to a back end.
   PipeWire opens every PCM while probing a profile, so it hit the refusal and
   fell back to a generic `pro-audio` profile. Only a `BootSequence` can express
   the routing, and this profile had none — `docs/AUDIO.md` listed this as the
   "known gap" for several phases.
2. **Hand-asserted mixer control names.** Several (e.g. `I2SOUT0_CH1 DL0_CH1`,
   the `Stereo DAC MIXL/R DAC L1/R1 Switch` pair) do not exist on rt5645. UCM
   treats an unknown control as a warning and carries on, so a wrong name fails
   silently at runtime rather than at parse time.
3. **Duplicated by hand.** The same profile had to be kept byte-identical in two
   places (`ucm2/mt8189_rt5650/` and `ucm2/conf.d/mt8189_rt5650/`), and a test
   existed only to check the copies had not drifted.

## What replaced it

`rootfs/usr/share/alsa/ucm2/conf.d/mt8189_rt5650/mt8189_rt5650.conf` now
includes upstream alsa-ucm-conf's maintained `MediaTek/mtk-rt5650` profile,
which ships the missing `BootSequence` and shares one `codecs/rt5645/` sequence
set with every other MediaTek + RT5650 board.

## Why keep these files at all

They are the only record of the control names this project believed were right,
and if the upstream profile turns out not to match Tarkin's codec strapping, the
difference is easier to see side by side than to reconstruct.

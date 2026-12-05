# Phase 25 — Power management, battery, thermal and suspend

Baseline `016333b` (phase 24). Branch
`arena/928e7073-postmarketOS-sur-Google-Tarkin`.

> **Historical document.** This records what was built, read and checked during
> phase 25, against baseline `016333b`. No CM1406 was available: **nothing below
> was charged, discharged, throttled or suspended**, and no kernel was compiled —
> this environment has neither a kernel source tree, an aarch64 toolchain, nor
> `dtc`. Every statement is about code, about upstream sources read at a named
> file, and about checks that run without silicon. It is kept for the audit; the
> current state is `docs/POWER.md`.

> **What "done" means in this phase.** Not "the battery reports 80%". The
> criterion was that every layer is either **present and traceable to a driver,
> a binding or a package**, or **named as missing with the reason**. Two of the
> four areas could not be completed honestly, and saying so is part of the
> deliverable: a thermal zone with an invented sensor id, or a CPU OPP table
> nobody reads, would have made this phase look finished and been worse than
> useless.

## 1. What reorganised the phase

Three findings, in order of how much they changed the work.

**The battery is behind the EC.** ChromeOS does not put the SBS gauge on an AP
I2C bus. It deletes the `0x0b` node and keeps `0x0f` on the EC's I2C tunnel
(`google,cros-ec-i2c-tunnel`, remote bus 4). Upstream `sbs-battery.c` has an
explicit workaround for exactly this parent, which is what makes it a supported
configuration rather than a guess.

**There is no charger node, and there must not be.** `cros_ec_dev.c` creates the
`cros-usbpd-charger` platform device at runtime from the EC's feature bits. The
integration risk is therefore not a device-tree node but a **`depends on` chain**
(`CHARGER_CROS_USBPD` → `CROS_USBPD_NOTIFY` → `MFD_CROS_EC_DEV`) whose failure
mode is a machine with a working battery and no AC reading.

**The thermal stack cannot be completed.** `lvts_thermal.c` has no MT8189
`of_match` entry, `mediatek,lvts-thermal.h` has zero `MT8189_*` sensor ids, and
the binding does not enumerate an MT8189 compatible. The reference port's thermal
DTSI says it "needs the MT8189 LVTS driver patch" — and that patch is not in this
repository. Every number in it (85/115/119 °C, 18 sensors, the efuse layout) is
therefore **documented but not wired**.

## 2. Battery and charger hardware identified

| Question | Answer | Evidence |
|---|---|---|
| Battery type | SBS smart battery | `sbs,sbs-battery` in the ChromeOS board tree |
| Address | **0x0f on EC remote bus 4** | `/delete-node/ sbs-battery@b; sbs-battery@f` |
| Bus | **behind the EC's I2C tunnel**, over SPI0 to the EC | `google,cros-ec-spi` → `google,cros-ec-i2c-tunnel` |
| EC interrupt | GPIO 132 | board `gpio_map` (`EC_AP_INT_ODL`) |
| Charger | **the EC's USB-PD charger**; no DT node | `cros_ec_dev.c` `mfd_add_hotplug_devices` |
| Charger supplies | `CROS_USBPD_CHARGER<n>`, `CROS_DEDICATED_CHARGER` | `cros_usbpd-charger.c` |
| AC detection | `online` on that supply | same driver |
| Calibration / NVRAM | internal to the gauge; no external file | `sbs_data[]` |
| Battery health | `HEALTH` via manufacturer access; `Unknown` is a real answer | `sbs-battery.c` |

No battery model identifier and no charger compatible string was invented:
neither exists in a form this project can read, and the charger has no node at
all.

## 3. Drivers integrated

| Area | Driver / symbol | Change |
|---|---|---|
| Battery | `BATTERY_SBS=m` | already present; now with the topology explained |
| Charger | `CHARGER_CROS_USBPD=m` | **dependency chain completed**: `MFD_CROS_EC_DEV=y`, `CROS_USBPD_NOTIFY=y` |
| CPU freq | `ARM_MEDIATEK_CPUFREQ_HW=y` | unchanged; table comes from LUT registers |
| Thermal | `MTK_LVTS_THERMAL=y`, `MTK_THERMAL=y` | unchanged; **no zones added**, see §5 |
| Thermal core | `THERMAL_OF=y` **new**, `THERMAL=y`, `THERMAL_HWMON=y` | parent of every zone |
| CPU cooling | `CPU_THERMAL=y` **new**, `CPU_FREQ_THERMAL=y` | without it trips fire and throttle nothing |
| GPU cooling | `DEVFREQ_THERMAL=y` | already set in the GPU block |
| cpuidle | `CPU_IDLE=y` **new**, `CPU_IDLE_GOV_MENU=y` | the DT idle states need it |
| Governance | `THERMAL_DEFAULT_GOV_STEP_WISE=y`, `THERMAL_GOV_STEP_WISE=y` | the governor the policy is written for |
| rfkill/regulator | unchanged | — |

Also removed: a duplicate `CONFIG_MTK_SCPSYS_PM_DOMAINS` (stated in two blocks).
A new test rejects any duplicated symbol, because two entries can disagree and
the result depends on which the merge helper saw last.

## 4. CPU and GPU power management

**CPU.** The frequency table is read out of the SoC's LUT registers by
`mtk_cpu_create_freq_table()` and the energy model out of `REG_EM_POWER_TBL`;
CPU DVFS is firmware-controlled and cpufreq holds no regulator. So:

- **no CPU OPP table was added**, and a test fails if one appears — nothing would
  read it, and it would state frequencies nobody measured;
- the driver sets `CPUFREQ_IS_COOLING_DEV` and registers a perf domain, so
  `#cooling-cells` on the CPUs (provided by `mt8189.dtsi`) is legitimate;
- no userspace governor daemon is installed (see §7).

**GPU.** Phase 21's integration is preserved unchanged: 16 OPPs (390 MHz–1.1 GHz,
675–900 mV), `MFG2`/`MFG3` power domains as `core0`/`core1`, MFG clock with
runtime PM, `mali-supply`. Added in this phase:
**`dynamic-power-coefficient = <1427>`**, because Panfrost's devfreq cooling
device builds its energy model from it; without it the GPU can be listed as a
cooling device and throttle nothing measurable. The value is ChromeOS's for
MT8189 via the reference port, and the test asserts it matches.

## 5. Thermal: sensors and cooling

**Implemented:** the configuration, the GPU cooling capability, and the full
policy documented — MT8189 has two LVTS controllers (MCU at `0x10316000` for CPU
sensors, AP at `0x10315000` for SoC/APU/GPU), 18 sensors, calibration in efuse
words 0–22 at `0x1a4`, ChromeOS policy target 85 °C / critical 115 °C /
hardware reset 119 °C.

**Not implemented, deliberately:** `thermal-zones` in the device tree. The MT8189
sensor ids (`MT8189_MCU_*`, `MT8189_AP_*`) and the
`mediatek,mt8189-lvts-mcu`/`-ap` compatibles **do not exist upstream** — checked
in the driver's `of_match`, the binding and the DT-binding header. A zone would
either fail to compile or need invented sensor numbers. The reference DTSI is
kept as the map for whoever writes that patch, and `tests/test-phase25.sh`
**fails** if a thermal zone or an `MT8189_*` id appears in our tree, so the
omission cannot be quietly papered over.

**Kernel thermal protection is never disabled:** `CONFIG_CMDLINE=""`, no
`thermal.disable_thermal`, no `thermal.force_power_on`; a test asserts all three.

## 6. Suspend and resume

**s2idle, not S2R.** The firmware has no PSCI SYSTEM_SUSPEND, so `mem` will not
appear in `/sys/power/state` — that is normal, and a tool that treated it as a
fault would call a working board broken. The deepest state is a PSCI CPU_SUSPEND
at system power level `0x020180ff`, from ChromeOS's `mt8189.dtsi` via the
reference port, verbatim.

**Implemented in the device tree:** `cpu_s2idle` with
`min-residency-us = <0xffffffff>` (keeps the runtime idle governor out of it
forever), appended to **all eight** CPUs as `<&cpu_off_l &cpu_s2idle>` /
`<&cpu_off_b &cpu_s2idle>`.

**Already in place and relied on:** the `emicfg_ao_mem` syscon at `0x10270000`
with `mediatek,smi` on MFG1 — one of the reference port's four suspend blockers,
closed here before this phase.

**Not applied, and named as such:** the reference port's four driver patches —
`DISP` kept always-on, PCIe kept up in s2idle, `xhci-mtk` USB3 port power-down
plus `mediatek,syscon-wakeup = <&peri_ao 0x214 110>`, and the `mtk_dp` eDP-v2
resume path. They live in `patches/quigon/mainline-mt8189-suspend.patch`; this
phase did not claim them, and the model still `#include`s no `-suspend.dtsi`.

**Not advertised beyond the evidence.** `tarkin-suspend-doctor` separates three
claims — theoretical (a state is offered), armed (every device bound, no
recorded blocker), validated (`suspend_stats.success > 0` **and** `fail == 0`) —
and never produces the third. It never writes `/sys/power/state`.

## 7. Userspace changes

| Change | Why |
|---|---|
| **`rootfs/etc/init.d/upower`** (new) | Alpine's upower builds a **systemd unit only** — no `-openrc` subpackage, no `/etc/init.d/upower`. Without this the daemon installs and never runs, and no desktop shows a battery |
| `dbus-openrc` added | the system bus upowerd needs (`subpackages=` includes `$pkgname-openrc`) |
| `elogind`, `elogind-openrc` added | logind API; what a desktop calls to suspend |
| `lm-sensors` added | `sensors` for reading thermal zones by hand |
| `TARKIN_PKGS_POWER` (new set) | so `tarkin-power-doctor` can tell "daemon missing" from "battery missing" |
| installer enables `dbus elogind upower` | in dependency order |
| `dbus-openrc`, `elogind-openrc` declared as subpackages | so `check-packages.sh` verifies them instead of trusting the name |

**Deliberately not installed:** `power-profiles-daemon`, `tlp`, `tuned`,
`thermald`. All four exist in Alpine and all four are wrong here: the first three
impose a userspace cpufreq policy on a hardware DVFS engine, `thermald` is
Intel-only. The thermal policy that matters is in the kernel, and a second
userspace policy beside it would disagree with it.

## 8. Diagnostic tools

| Tool | Levels | Exit 0 when |
|---|---|---|
| `tarkin-power-doctor` | battery, charger, ac-online, capacity, cpufreq, cpu-frequencies, thermal-zones, cooling-devices, gpu-pm, suspend, wakeup-sources, upower | battery + capacity + cpufreq + frequencies are all `ok` |
| `tarkin-suspend-doctor` | sleep-states, idle-states, ec, power-domains, usb, pcie, gpu, audio, wifi-bluetooth, wakeup-sources, known-blockers, validation | s2idle offered, idle state present, EC bound, no recorded blocker |

Both: `--json`, exit **3** off-board, the fixed state vocabulary
(`ok`/`available`/`missing`/`unknown`/`n/a`/`not performed`/`incomplete`/
`validated`), and **read-only** — verified by a test that matches mutating verbs
in command position, so the printed remedies are not mistaken for actions.

Two refusals worth naming:

- **a battery node is not a battery** — the power doctor calls a node with no
  readable capacity `available`, not `ok`;
- **a listed state is not a suspend** — the suspend doctor never reports `ok` for
  a sleep state, and `validated` requires a recorded successful cycle with zero
  failures.

## 9. Tests

`tests/test-phase25.sh`, 26 tests, wired into `tests/run-all.sh` as
`phase25:test-phase25.sh`. Five groups:

1. **battery/charger** — the address is 0x0f and 0x0b is deleted (checked against
   the reference, not memory); the node sits between the EC and the battery in
   the tree; **no charger node was invented**; no dangling
   `power-supplies`/`monitored-battery`;
2. **thermal/cpufreq** — the 85/115 °C and 1427 values match the reference; **no
   thermal zone or `MT8189_*` sensor id in the tree**; the GPU has both
   `#cooling-cells` and a `dynamic-power-coefficient`; **no CPU OPP table**;
3. **suspend** — the `0x020180ff` param is the reference's, the min-residency is
   infinite, all 8 CPUs carry the state, and no document asserts a validated cycle;
4. **config/packages** — the charger `depends on` chain, the thermal closure, no
   duplicate symbol, thermal protection not disabled, the four excluded daemons
   recorded, and `upower` ships an OpenRC service here because Alpine ships none;
5. **the doctors** — valid JSON, every required level, no unmeasured result,
   read-only, state vocabulary, exit 3, and phase 23/24 + packages + install-phases
   still pass.

## 10. Remaining blockers

**This phase's own honest gaps** (each is a missing upstream driver or an
unapplied reference patch, not a bug):

| # | Item | What it needs |
|---|---|---|
| P25-1 | **No thermal zone exists.** MT8189 LVTS has no `of_match` entry or sensor ids upstream | an MT8189 LVTS series (`lvts_thermal.c` platform data + `mediatek,lvts-thermal.h` ids). The reference DTSI is the map |
| P25-2 | No battery/charger validation | the board: `tarkin-power-doctor --json` |
| P25-3 | No suspend validation; the reference's four driver patches are unapplied (`DISP`, PCIe, `xhci-mtk`, `mtk_dp`) | apply them, then a real cycle and `tarkin-suspend-doctor --json` |
| P25-4 | `cpufreq-hw` needs the SoC dtsi's `performance-controller` node (series 10) | verify the node is present once the tree is assembled |
| P25-5 | No kernel build / `dtbs_check` | no `dtc`, no aarch64 toolchain here |

**Carried forward from phase 22 — still open, deliberately not marked resolved:**

| # | Item | State |
|---|---|---|
| P22-1 | `video_decoder@16000000` node absent (`smi_larb4`, `series/70-smi`) | **open** |
| P22-2 | `mediatek/mt8189/scp.img` presence unconfirmed | **open** |
| P22-3 | `libva-v4l2_request` MM21 patch not built | **open** |

Phase 25 touched none of the video path. P22-2 is *adjacent* to this phase only
in that both rely on `linux-firmware-mediatek`, which `tarkin-firmware` reports.

## 11. Files

| File | Change |
|---|---|
| `kernel/mainline/dts/mt8189-tarkin.dts` | battery topology comment, `dynamic-power-coefficient`, `cpu_s2idle` + 8 CPU attachments |
| `kernel/mainline/config/tarkin-mainline.fragment` | battery/charger dependency closure, thermal block, `THERMAL_OF`, `CPU_IDLE`; duplicate symbol removed |
| `packages/manifest.sh` | `TARKIN_PKGS_POWER`, `dbus-openrc`/`elogind-openrc` subpackages, exclusions recorded |
| `rootfs/etc/init.d/upower` | **new** — the OpenRC service Alpine does not ship |
| `rootfs/usr/local/bin/tarkin-power-doctor` | **new** |
| `rootfs/usr/local/bin/tarkin-suspend-doctor` | **new** |
| `install/install-usb.sh` | enables `dbus elogind upower` |
| `tests/test-phase25.sh` | **new**, 26 tests |
| `tests/run-all.sh` | `phase25:` entry |
| `tests/test-phase23.sh` | external-label list extended for `cpu0..7`/`cpu_off_*` (from `mt8189.dtsi`); its upstream probe no longer fails CI on a GitHub rate limit |
| `tests/test-phase24.sh` | treats a skipped phase 23 probe as a skip, not a failure |
| `docs/POWER.md` | **new** — the reference both tools point at |
| `docs/PHASE25-REPORT.md` | this file |

## 12. Delivery

Twelve commits on `arena/928e7073-postmarketOS-sur-Google-Tarkin`, pushed to the
canonical ref (the lowercase alias on the remote ends at `158445c`; it is not
pushed to and receives nothing).

*Phase 25 proper:*

| Commit | Contents |
|---|---|
| `0a41466` | DTS: battery topology comment, GPU `dynamic-power-coefficient`, `cpu_s2idle` |
| `43960d4` | config: power-supply dependency closure, thermal block, duplicate removed |
| `a2e489f` | packages + `rootfs/etc/init.d/upower` + installer activation |
| `5d431f6` | the two read-only doctors |
| `444c8dd` | `tests/test-phase25.sh` (26) wired into `run-all.sh` |
| `b8fa577` | `docs/POWER.md`, `docs/PHASE25-REPORT.md` |

*CI repairs — the phase 24 commit's run was already red, and fixing it took six
commits and four CI runs (the first four attempts each failed for a different
reason in the same family):*

| Commit | Contents |
|---|---|
| `71c9c92` | the upstream probe no longer fails on an unreachable GitHub |
| `f3f996c` | bound the probe: six `--max-time 25` requests wedged a job to timeout |
| `14a8c0b` | classify by HTTP status — `curl -f` discards the body, so the rate-limit check read an empty file |
| `ebdf76c` | this section |
| `4ec442f` | one `t_fetch` helper; phase 22 was writing 403 bodies into a tree it then `git apply`-ed |
| `75cc8a1` | phase 21: a Kconfig that could not be fetched is not an invented symbol |

**Final CI: run 47530813196 at `9089524`, attempt 2 — success**, all three jobs
(`offline tests and static checks` 2m20s, `rootfs (Alpine aarch64)` 1m01s,
`FIT and USB image` 35s). Run 47530061950 at `75cc8a1` was green too; the docs
commit above superseded it.

Attempt 1 of 47530813196 was **cancelled at the 20-minute timeout** with no step
log and no annotation other than the timeout itself, while the identical tree
finished in 2m20s on re-run. That is a runner fault, not a code fault, and it is
recorded rather than re-run quietly: the two earlier timeouts in this phase
(47524997296 and the same step) both had a real cause, and the third did not.
`gh run rerun --failed` is the correct response to a silent 20-minute timeout;
a fourth red is not.

### What the CI failure taught, because it is a result too

Four consecutive reds, none of them about power management:

| Run | Symptom | Actual cause |
|---|---|---|
| 47522354039 | "the audio stack is no longer upstream" | rate-limited runner; `-f` makes 403 and 404 the same exit 22 |
| 47524997296 | cancelled at 20 min, no log | six `--max-time 25` fetches in a sub-3-minute job |
| 47527617052 | same false claim as the first | `curl -f` discards the body, so the "is this a rate limit?" grep read an empty file |
| 47528939232 | "a non-clock file no longer applies upstream" | phase 22 wrote a JSON 403 body into the tree and `git apply`-ed it |
| 47529520760 | "the fragment names symbols no Kconfig defines" | one throttled fetch left its symbols out of the index |

The pattern is one pattern: *a check that reaches the network must distinguish
the fact changing from the machine not being able to look.* Every suite that
touches `api.github.com` now goes through `t_fetch` (`tests/lib-test.sh`), which
returns 0 for verified, 1 for a real 404 and 77 for could-not-look, and the
tests skip on 77 instead of inventing a finding. No test's assertion was
weakened: the six audio files, the ten vcodec files, the nine Kconfigs and the
panfrost patches are all still checked whenever they can be fetched.

# Power management: battery, cpufreq, thermal and suspend

The reference the two diagnostic tools point at (`tarkin-power-doctor`,
`tarkin-suspend-doctor`). Every claim below is either read from the board's own
device tree / the driver that implements it, or is marked **unverified** and not
presented as a fact.

The headline of this phase is deliberately uncomfortable: **two of the four
areas cannot be completed honestly**, because the MT8189 thermal sensor and
CPUFreq data does not exist upstream in a form this project can describe without
inventing numbers. Section 4 and section 5 say exactly what is missing and why
filling it in would have been worse than leaving it out.

## 1. Battery and charging

### The topology, which is the whole story

The battery is **not on an AP I2C bus**. ChromeOS reaches it through the
embedded controller's I2C tunnel:

```
spi0 @ 0x11010800  (CS GPIO69-72, interrupt GPIO132)
└── cros_ec: ec@0                compatible = "google,cros-ec-spi"
    └── i2c_tunnel               compatible = "google,cros-ec-i2c-tunnel"
        │                        google,remote-bus = <4>
        └── battery: sbs-battery@f   compatible = "sbs,sbs-battery", reg = <0x0f>
```

Evidence, from the verbatim ChromeOS 6.6 board tree kept in
`kernel/mainline/dts/reference/chromeos-6.6/mt8189-skywalker-tarkin.dts`:

```dts
&i2c_tunnel {
	/delete-node/ sbs-battery@b;
	battery: sbs-battery@f {
		compatible = "sbs,sbs-battery";
		reg = <0xf>;
		sbs,i2c-retry-count = <2>;
		sbs,poll-retry-count = <10>;
	};
};
```

The `@b` node is deleted and the `@f` node kept: **0x0f on remote bus 4**, not
0x0b. That is a board-specific fact, and it is why "the battery is at the usual
SBS address" would have been wrong here.

Upstream `sbs-battery.c` knows this topology explicitly. In
`sbs_read_spec_info()`:

```c
if (of_device_is_compatible(client->dev.parent->of_node, "google,cros-ec-i2c-tunnel")
    && client->flags & I2C_CLIENT_PEC) {
	dev_info(&client->dev, "Disabling PEC because of broken Cros-EC implementation\n");
	client->flags &= ~I2C_CLIENT_PEC;
}
```

That is independent confirmation that an SBS gauge behind a Cros-EC tunnel is a
supported configuration and not something this project invented.

### What the battery reports

With `CONFIG_BATTERY_SBS=m` the driver exposes a `power_supply` of type
`Battery` with, from `sbs_data[]`:

| Property | SBS register | Note |
|---|---|---|
| `CAPACITY` | `0x0D` | percent |
| `VOLTAGE_NOW` | `0x09` | µV |
| `CURRENT_NOW` | `0x0A` | µA, signed |
| `STATUS` | `0x16` | Charging / Discharging / Full / Not charging |
| `HEALTH` | via manufacturer access | reported as `Unknown` when the gauge has no answer, which is a real answer and is passed through unchanged |
| `PRESENT`, `TECHNOLOGY`, `CAPACITY_LEVEL`, `SERIAL_NUMBER` | — | |

### Charging and AC detection

There is **no charger node in the device tree**, and there must not be one:
`cros_ec_dev.c` creates the charger as a *runtime* platform device.

```c
if (cros_ec_check_features(ec, EC_FEATURE_USB_PD) &&
    !cros_ec_check_features(ec, EC_FEATURE_UCSI_PPM)) {
	retval = mfd_add_hotplug_devices(ec->dev, cros_usbpd_charger_cells, ...);
}
```

`cros_usbpd-charger.c` then registers power supplies named
**`CROS_USBPD_CHARGER<n>`** (one per port) and **`CROS_DEDICATED_CHARGER`**, with
`online`, `status`, `current_max`, `voltage_max_design`, `voltage_now`,
`input_current_limit`, `usb_type`, `model_name` and `manufacturer`. `online` is
the honest answer to "is the cable in"; `tarkin-power-doctor` reads exactly those
names.

### Why there is no `power-supplies` / `monitored-battery` wiring

`power-supplies` and `monitored-battery` are phandles to *nodes*. The charger has
no node (above), and the battery has no "simple-battery" companion. Writing
either would produce a dangling phandle describing hardware that is not
described. The battery reports its own capacity/voltage/current/status/health
and the charger reports `online`; the two meet in userspace (upower), which is
where this board's EC puts them anyway.

### Why `sbs,disable-charger-broadcasts` is not set

The property exists for boards with **no** SBS-compliant charger. This board has
one (the EC's). Whether the gauge should broadcast is a board question only
hardware can answer, so the ChromeOS values are kept unchanged.

## 2. CPU frequency

`CONFIG_ARM_MEDIATEK_CPUFREQ_HW=y` drives `mediatek-cpufreq-hw.c`.

**The frequency table is not in the device tree.** The driver reads it out of
the SoC's own LUT registers:

```c
static int mtk_cpu_create_freq_table(...)
{
	base_table = data->reg_bases[REG_FREQ_LUT_TABLE];
	for (i = 0; i < LUT_MAX_ENTRIES; i++) {
		temp = readl_relaxed(base_table + (i * LUT_ROW_SIZE));
		freq = FIELD_GET(LUT_FREQ, temp) * 1000;
		...
	}
```

and the energy model comes from `REG_EM_POWER_TBL`, also hardware:

```c
*uW = readl_relaxed(data->reg_bases[REG_EM_POWER_TBL] + i * LUT_ROW_SIZE);
```

So:

- there is **no CPU OPP table** in this project's device tree, and adding one
  would be wrong -- nothing would read it, and it would state frequencies nobody
  measured;
- **CPU DVFS is firmware-controlled**: the reference port records that "CPU DVFS
  is firmware-controlled, so cpufreq holds no regulator" and leaves `vproc2`
  `regulator-always-on`. The AP asks the hardware DVFS engine for a performance
  state; it does not set a voltage itself.

The driver sets `CPUFREQ_IS_COOLING_DEV` unconditionally in `cpufreq_driver.flags`
and registers a perf domain via `em_dev_register_perf_domain()`. That is what
makes a CPU a valid thermal cooling device (`#cooling-cells = <2>`, provided by
`mt8189.dtsi`).

Governor: the kernel default for this driver. `power-profiles-daemon` is
deliberately **not** installed (see `packages/manifest.sh`): it sets its own
governor and policy on top of a hardware DVFS engine, which is at best redundant
and at worst a fight with the hardware.

## 3. GPU power management

Already in place from phase 21 and unchanged here:

| Piece | Where |
|---|---|
| GPU OPP table (16 points, 390 MHz – 1.1 GHz, 675–900 mV) | `gpu_opp_table`, `dts/mt8189-tarkin.dts` |
| Two power domains (`MFG2`, `MFG3` = core0/core1) | `power-domains` on `gpu@13000000` |
| MFG clock with runtime PM | `clk-mt8189-mfg.c` |
| Rail | `mali-supply = <&mt6359_vproc1_buck_reg>` |

Added in this phase: **`dynamic-power-coefficient = <1427>`**. Panfrost builds a
devfreq cooling device, and its energy model comes from that coefficient; without
it the cooling device exists, is listed in a cooling-map, and throttles nothing
measurable. The value is ChromeOS's for MT8189, taken from the reference port
(`kernel/mainline/dts/reference/quigon/mt8189-quigon-thermal.dtsi`), not fitted
here.

`CONFIG_DEVFREQ_THERMAL=y` and `CONFIG_PM_DEVFREQ=y` are set in the GPU block of
the fragment.

## 4. Thermal: what exists, and the honest gap

### What the board has

MT8189 has two LVTS controllers with 18 sensors. The reference port documents the
layout, sourced from ChromeOS's `mt8189.dtsi` and coreboot:

| Controller | Address | Sensors |
|---|---|---|
| MCU (`lvts_mcu`) | `0x10316000`, IRQ 218/219 | 4 big CPUs (2 sensors each), 8 little CPU sensors, DSU |
| AP (`lvts_ap`) | `0x10315000` | SoC top ×3, APU, GPU ×2 |

Coreboot sets each controller up (device init, RC calibration, sampling, and the
119 °C hardware reset through thermal-protection stage 3) and marks it with
`0x555` in `LVTS_SPARE0`; calibration lives in efuse words 0–22 at `0x1a4`
(golden temperature in word 0 `[7:0]`).

ChromeOS's policy, per the same source: one "max of all sensors" zone with the
power allocator governor, target 85 °C, critical 115 °C, plus a 119 °C critical
trip on every sensor.

### The gap

**There is no MT8189 support in the LVTS driver, and no MT8189 sensor id
anywhere upstream.** Checked directly:

- `drivers/thermal/mediatek/lvts_thermal.c` `lvts_of_match[]` lists
  `mt7987`, `mt7988`, `mt8186`, `mt8188`, `mt8192`, `mt8195`, `mt8196` -- **no
  `mt8189`**;
- `include/dt-bindings/thermal/mediatek,lvts-thermal.h` defines 24 `MT8196_*`
  ids and **zero** `MT8189_*` ids;
- `Documentation/devicetree/bindings/thermal/mediatek,lvts-thermal.yaml` does not
  enumerate an MT8189 compatible.

The reference thermal DTSI uses `mediatek,mt8189-lvts-mcu`/`-ap` and ids like
`MT8189_MCU_BIG_CPU0`, and says so itself: it "needs the MT8189 LVTS driver
patch". **That patch is not in this repository.** The `lvts_thermal.c` hunk that
*is* present (`mainline-mt8189-vdec-working.patch`) is a settle-timeout fix, not
the MT8189 platform data.

Consequences, and the decision:

- **No `thermal-zones` block is added to `dts/mt8189-tarkin.dts`.** A zone that
  references `MT8189_MCU_BIG_CPU0` would not compile (the macro is undefined),
  and a zone with a made-up sensor number would describe a sensor that is not
  there. Neither is acceptable, so neither is done.
- `CONFIG_MTK_LVTS_THERMAL=y` and `CONFIG_MTK_THERMAL=y` stay enabled: they are
  correct for the board's intent and cost nothing, and the moment a real MT8189
  LVTS series lands they are what binds it.
- `CONFIG_THERMAL_OF`, `CONFIG_CPU_THERMAL`, `CONFIG_CPU_FREQ_THERMAL` and
  `CONFIG_DEVFREQ_THERMAL` are set anyway, because a zone added later (or by a
  firmware/patch combination) must actually throttle. A passive trip whose
  cooling device does nothing is the worst outcome: thermal protection that
  looks present and is not.
- `tests/test-phase25.sh` **fails** if a thermal zone or an `MT8189_*` sensor id
  appears in the device tree, so this omission cannot be quietly "fixed" by
  inventing one.

### Kernel thermal protection is never disabled

`CONFIG_CMDLINE=""`, no `thermal.disable_thermal`, no
`thermal.force_power_on`. The test asserts all three.

## 5. Suspend and resume

### There is no Suspend-to-RAM

The firmware exposes **no PSCI SYSTEM_SUSPEND**, so `/sys/power/state` will not
contain `mem`. That is normal for this board and is **not** a fault; a diagnostic
that expected `mem` would call a working machine broken.

Suspend is **s2idle**. The deepest state is a PSCI CPU_SUSPEND at the *system*
power level, and TF-A plus the SPM put the SoC into its sleep state (DRAM into
self-refresh, wake sources armed, the EC sees the sleep signal) when the last CPU
enters it.

```dts
cpu_s2idle: cpu-s2idle {
	compatible = "arm,idle-state";
	arm,psci-suspend-param = <0x020180ff>;
	local-timer-stop;
	entry-latency-us = <10000>;
	exit-latency-us = <10000>;
	min-residency-us = <0xffffffff>;
};
```

Value, name and the "this is what ChromeOS does" claim come from ChromeOS's own
`mt8189.dtsi` via the reference port
(`kernel/mainline/dts/reference/quigon/mt8189-quigon-suspend.dtsi`), verbatim.
`min-residency-us = <0xffffffff>` is load-bearing: it keeps the runtime idle
governor out of this state forever, so it is only entered as system sleep.

The state is appended to **all eight** CPUs (`<&cpu_off_l &cpu_s2idle>` for the
little cores, `<&cpu_off_b &cpu_s2idle>` for the big ones); a state defined but
attached to no CPU is entered by nobody, and the test counts the eight.

### Per-device suspends, and what the reference port had to patch

The reference port needed four driver changes for a cycle to survive. None of
them is in this repository's tree, and this phase does not claim them:

| Device | Problem | What quigon's patch does | State here |
|---|---|---|---|
| Display power domains | `DISP` power-off fails part way through suspend and blocks the display memory path | keep `DISP` always-on | **not applied** |
| PCIe (the Wi-Fi slot) | taking the link down breaks the MT7925 across a cycle | keep PCIe up in s2idle, as ChromeOS | **not applied**; `pcie-mediatek-gen3.c` hunks exist in `patches/quigon/mainline-mt8189-suspend.patch` for `mtk_dp.c` and the PCIe controller |
| xHCI / `xhci-mtk` | the USB3 port must be powered down for the IP to sleep; wakeup must go through the SPM (`SSUSB_UWK_V1_10` = 110) | `mediatek,u3p-dis-msk = <0x1>`, `wakeup-source`, `mediatek,syscon-wakeup = <&peri_ao 0x214 110>` | **not applied** |
| `mtk_dp` (eDP TX v2) | powering the port down further left AUX timing out | skip `mtk_dp_power_disable()` for `edp_ver` | **not applied** |

Also recorded there: `MFG1`'s bus protection needs the EMI config syscon
(`emicfg-ao-mem`, set/clear at `0x84`/`0x88`) as `mediatek,smi`. Our device tree
**already** declares `emicfg_ao_mem: syscon@10270000` and points MFG1 at it, so
that particular blocker is closed here.

### The three claims, kept apart

| Claim | Evidence | This tool |
|---|---|---|
| **theoretical** | `/sys/power/state` lists `s2idle`; the DT has an idle state | reported, never called "working" |
| **armed** | every device the path needs has bound, wake sources exist, no recorded blocker | `tarkin-suspend-doctor` exit 0 |
| **validated** | `/sys/power/suspend_stats/success > 0` **and** `fail == 0` | reported as `validated`, and never produced by the tool |

`tarkin-suspend-doctor` reads `/sys/power/suspend_stats/{success,fail,last_failed_dev}`
and reports `not performed` until a cycle has actually happened. It never writes
`/sys/power/state`; a diagnostic that suspends the machine it is diagnosing
cannot report the result.

## 6. Userspace

| Package | Why | Provides |
|---|---|---|
| `upower` | the D-Bus power API desktops read | `/usr/libexec/upowerd` |
| **`rootfs/etc/init.d/upower`** (shipped here) | **Alpine's upower builds a systemd unit only** -- `-Dsystemdunitdir=...`, subpackages `-dev/-doc/-lang/-systemd/-udev/-zsh-completion`, no `-openrc`, no `/etc/init.d/upower` | the OpenRC service |
| `dbus-openrc` | the system bus upowerd needs | `/etc/init.d/dbus` |
| `elogind` + `elogind-openrc` | logind API; what a desktop calls to suspend | `/etc/init.d/elogind` |
| `lm-sensors` | `sensors` for reading thermal/hwmon by hand | `sensors` |

The installer enables them in dependency order: `dbus elogind upower`.

**Deliberately not installed:** `power-profiles-daemon`, `tlp`, `tuned`,
`thermald`. All four exist in Alpine and all four are wrong here -- the first
three impose a userspace cpufreq policy on a hardware DVFS engine, and `thermald`
is Intel-only. The thermal policy that matters is in the kernel (section 4), and
a second userspace policy next to it would be a second, disagreeing one.

## 7. The two doctors

```sh
tarkin-power-doctor   [--json]   # battery, charger, AC, capacity, cpufreq,
                                 # frequencies, thermal zones, cooling devices,
                                 # GPU PM, suspend, wakeup sources, upower
tarkin-suspend-doctor [--json]   # sleep states, idle states, EC, power domains,
                                 # USB, PCIe, GPU, audio, Wi-Fi/BT, wakeups,
                                 # known blockers, validation
```

Exit codes, both: **0** = every checkable level is present, **1** = a level failed,
**3** = not the CM1406 (nothing measured).

State vocabulary, used strictly: `ok`, `available`, `missing`, `unknown`, `n/a`,
`not performed`, `incomplete`, `validated`. `unknown` means *could not look*
(no `upower` installed, no sysfs) and is never folded into `missing`.

Both are read-only: no `rc-service`, no `modprobe`, no `apk add`, no `loginctl`,
no `cpupower`, and nothing written into `/sys`, `/proc`, `/etc` or `/var`.
`tests/test-phase25.sh` checks those verbs in command position.

## 8. What is proven and what is not

**Proven (offline, against source and the board's own tree):** the battery's bus
and address; that upstream `sbs-battery` supports the Cros-EC tunnel; the exact
power-supply names the charger creates; the cpufreq table's hardware origin; the
GPIO/rail facts around the GPU; the s2idle parameter and its origin; that all
three power packages' names resolve in Alpine; that Alpine's upower has no OpenRC
unit and this project supplies one; that the DTS/Kconfig/tools agree.

**Not proven, needs the board:** that the SBS gauge answers through the tunnel;
that the EC reports `EC_FEATURE_USB_PD`; that capacity/health read sanely; that
cpufreq exposes a table on this unit; that *any* thermal zone exists (it will not,
until an LVTS MT8189 series lands); that a suspend cycle completes, or resumes;
that the battery survives a cycle (the reference port's display/PCIe/USB patches
are what made that work there, and they are not applied here).

Run both doctors on the machine and paste the JSON into a report. That is the
only way any line above becomes a fact.

# qalm Sensors: what this Mac knows that macOS doesn't show

Measured on 2026-12-01 on the target machine: MacBook Air 13" (2025), Mac16,12, Apple M4 (4P + 6E), 16 GB, 2560×1664 built-in panel, no fan, macOS 26.5.2 (25F84). Every value below came from a probe in `tools/probes/` run as a normal user with no root, no `sudo`, no setting changed and no SMC write. Run them all with `tools/probes/run_all.sh`.

**Classes.** **P** = public documented API. **U** = public framework, undocumented keys or symbols (IORegistry properties, AppleSMC user client, `IOHIDEventSystemClient`). **X** = private framework loaded with `dlopen`/`dlsym` (DisplayServices, CoreBrightness, MultitouchSupport, MediaRemote, libIOReport).

**Spec conflict.** `MVP-SPEC.md` rule C4 says "Public APIs only". Everything marked U or X breaks that rule. A `QalmSensors` feature must either be a separately switched, clearly labelled opt-in module (rule C8) with C4 amended for read-only sensor access, or ship P-class metrics only. That is a product decision, not something this doc decides.

**Update cost.** *cheap* = one sub-millisecond syscall or registry read, fine to poll at 1 Hz. *poll at N Hz* = the recommended rate. *event-driven* = a notification or listener exists. Rule C7 (no polling except the pasteboard timer) means any sensor polling must run only while an qalm sensor view is visible.

Probe files: `power.swift`, `thermal_hid.swift`, `smc.swift`, `ioreport.swift`, `cpu_gpu_mem.swift`, `display.swift`, `notch.swift`, `audio.swift`, `storage.swift`, `network.swift`, `bluetooth.swift`, `trackpad.swift`, `misc.swift`.

---

## 1. Display

| Metric | Observed on this Mac | API and exact call or key | Class | Permission | Update cost | Notes and risks |
|---|---|---|---|---|---|---|
| Brightness, 0–1 | 0.6258 | `DisplayServicesGetBrightness(CGDirectDisplayID, float*) -> int32` (returned 0) | X | none | poll 1 Hz, or on `com.apple.BrightnessChanged`-style events | This is the brightness slider position. `CoreDisplay_Display_GetUserBrightness` returned 1.0 and is **wrong** on Apple silicon; don't use it |
| Brightness in nits (direct) | **180.2 nits** | IORegistry `IOMobileFramebufferShim` (the one that has `BLNitsCap`): `IOMFBBrightnessLevel` = 11806978, a 16.16 fixed-point value, so ÷65536 | U | none | cheap, poll 1 Hz | The display pipeline's commanded backlight luminance. It follows auto-brightness and slider animation. See the method below |
| Panel nits caps | `BLNitsCap` 420.0, `RTPLCBLNitsCap` 525.0, `IOMFBIndicatorNitsCap` 524.7, `Brightness_Scale` 1.073 | same entry, all 16.16 | U | none | cheap | Apple rates the panel at 500 nits. `BLNitsCap` (420) is lower than the rating and may be a current (thermal or battery) cap. Its meaning is inferred, not verified |
| Auto-brightness on? | false (supported: true) | `DisplayServicesHasAmbientLightCompensation(id)`, `DisplayServicesAmbientLightCompensationEnabled(id, Bool*) -> int32` (0 = success; the value is written through the pointer, so calling it with one argument crashes) | X | none | cheap | |
| Can change brightness | true | `DisplayServicesCanChangeBrightness(id)` | X | none | once | Read only. Not used to change anything |
| Ambient light | **114 lux** | IORegistry class `AppleSPUVD6286`, key `CurrentLux` (int) | U | none | cheap, poll 1 Hz | The class name is SoC-specific (SPU ALS driver). Match by property `CurrentLux`, not by class. The framebuffer's `AmbientBrightness` (16.16) = 114.3 agrees |
| Resolution | 1470×956 pt, 2940×1912 backing px, scale 2.0 | `NSScreen.frame`, `backingScaleFactor`, `CGDisplayCopyDisplayMode` | P | none | event-driven (`NSApplication.didChangeScreenParametersNotification`) | Default "looks like 1470×956" mode, downsampled to the 2560×1664 panel |
| Physical size | 290.6 × 189.0 mm | `CGDisplayScreenSize` | P | none | once | |
| Refresh rate / ProMotion | 60 Hz fixed; min = max refresh interval 0.016666 s | `NSScreen.maximumFramesPerSecond`, `minimumRefreshInterval`, `maximumRefreshInterval`, `CGDisplayMode.refreshRate` | P | none | event-driven | No ProMotion on the Air. ProMotion would show as min ≠ max interval |
| EDR headroom | current 1.0, potential 2.0, reference 0.0 | `NSScreen.maximumExtendedDynamicRangeColorComponentValue` / `maximumPotentialExtendedDynamicRangeColorComponentValue` / `maximumReferenceExtendedDynamicRangeColorComponentValue` | P | none | event-driven (changes with brightness and HDR content) | Current is 1.0 while nothing is showing HDR. Reference 0 = no reference mode (not an XDR panel) |
| Color profile | "Color LCD", 4064-byte ICC | `NSScreen.colorSpace?.localizedName`, `.iccProfileData` | P | none | event-driven | |
| Vendor / model | vendor 1552 (0x610 Apple), model 41059 | `CGDisplayVendorNumber`, `CGDisplayModelNumber` | P | none | once | Serial omitted on purpose |
| True Tone | supported, available, **enabled** | CoreBrightness `CBTrueToneClient` `-supported`, `-available`, `-enabled` (BOOL) | X | none | poll on demand | ObjC class looked up at runtime |
| Night Shift | status call ok; `enabled`=0 (off now), mode 0 (no schedule), stored custom schedule 22:00→07:00, strength 0.5, available 1; first byte (`active`)=1 | CoreBrightness `CBBlueLightClient -getBlueLightStatus:(StatusData*)`, `-getStrength:(float*)` | X | none | poll on demand | The `StatusData` struct layout is reverse-engineered: {BOOL active, BOOL enabled, BOOL sunSchedulePermitted, int mode, {int h,int m}×2 schedule, u64 disableFlags, BOOL available}. Treat `enabled` as "on now". `active`=1 with everything else off is unexplained, so don't show it |
| Panel identity | ManufacturerID 00-10-fa, LegacyManufacturerID 1552 | `IOMobileFramebufferShim` → `DisplayAttributes.ProductAttributes` | U | none | once | |

**Brightness-to-nits method.** Read nits directly from `IOMFBBrightnessLevel ÷ 65536` on the `IOMobileFramebufferShim` entry that carries `BLNitsCap`. That is the luminance the display controller is driving now (180.2 nits here). Its accuracy is only as good as Apple's factory backlight calibration, roughly ±5–10% against a real meter. It reports what the controller commands, not a measurement. Fallback when the key is missing: `nits ≈ 500 × slider^2.2`. For slider 0.6258 that predicts 178.6 nits against 180.2 read, within 1%, so the slider is a gamma-2.2 perceptual mapping of 0–500 nits. The fallback is checked at one point only; the slider was not moved, so the full curve is unverified. The direct read is the BetterDisplay-style number and is what qalm should show.

## 2. Notch geometry

| Metric | Observed | API | Class | Permission | Update cost | Notes |
|---|---|---|---|---|---|---|
| Screen frame | (0, 0, 1470, 956) pt | `NSScreen.frame` | P | none | event-driven | |
| Safe area insets | top 32, left/bottom/right 0 | `NSScreen.safeAreaInsets` | P | none | event-driven | `top > 0` is the reliable "has a notch" test |
| Left aux area | (0, 924, 646, 32) | `NSScreen.auxiliaryTopLeftArea` | P | none | event-driven | |
| Right aux area | (825, 924, 645, 32) | `NSScreen.auxiliaryTopRightArea` | P | none | event-driven | |
| **Notch rectangle** | **x 646, y 924, w 179, h 32 pt** (AppKit, bottom-left origin). Top-left origin: x 646, y 0. 358×64 backing pixels | `NSRect(x: left.maxX, y: frame.maxY - insets.top, width: right.minX - left.maxX, height: insets.top)` | P | none | event-driven | Changes with display mode ("More Space" and so on); recompute on screen-parameter changes |
| Menu bar height | 33 pt from `frame.maxY - visibleFrame.maxY`; `NSStatusBar.system.thickness` = 22 | `NSScreen.visibleFrame` | P | none | event-driven | On notched Macs the menu bar is 32–33 pt. `thickness` (22) is the item height, **not** the bar height |
| Overlay over the notch | A borderless `NSPanel` (`.borderless, .nonactivatingPanel`, level `.statusBar + 1` = 26, `canJoinAllSpaces`/`stationary`/`fullScreenAuxiliary`, clear background, `ignoresMouseEvents`) at (606, 904, 259, 52) was placed exactly where asked: not constrained, `isVisible` true, WindowServer bounds Y=0 (flush with the top edge), on screen. Shown 2 s with a red outline, then closed | AppKit | P | none | n/a | Drawing over the notch area works. The pixels physically under the camera housing aren't visible, so draw *around* the notch (Dynamic-Island style: black fill that extends the notch). Windows at this level sit above the menu bar; keep them click-through unless hovered (rule C2) |

## 3. Audio

| Metric | Observed | API | Class | Permission | Update cost | Notes |
|---|---|---|---|---|---|---|
| Default output | "MacBook Air Speakers", transport `bltn`, data source `ispk` | `kAudioHardwarePropertyDefaultOutputDevice`, `kAudioDevicePropertyTransportType`, `kAudioDevicePropertyDataSource` | P | none | event-driven (`AudioObjectAddPropertyListenerBlock`) | Transport FourCCs: `bltn` built-in, `blue` Bluetooth, `usb `, `ccwd` Continuity |
| Default input | "MacBook Air Microphone", `bltn`, `imic` | `kAudioHardwarePropertyDefaultInputDevice` | P | none | event-driven | Querying properties does **not** need mic permission. Only capturing does |
| Sample rate | 48000 Hz (both) | `kAudioDevicePropertyNominalSampleRate` | P | none | event-driven | |
| Bit depth / format | out: lpcm 32-bit 2 ch; in: lpcm 32-bit 1 ch | stream `kAudioStreamPropertyPhysicalFormat` | P | none | event-driven | |
| Buffer size | 512 frames | `kAudioDevicePropertyBufferFrameSize` | P | none | event-driven | |
| Latency | out 60 + safety 48 frames; in 14 + 36 frames | `kAudioDevicePropertyLatency`, `kAudioDevicePropertySafetyOffset` (scoped) | P | none | event-driven | Add stream latency and buffer for the true end-to-end figure |
| Output volume | scalar 0.0625, **−47.6 dB**, mute 0 | `kAudioHardwareServiceDeviceProperty_VirtualMainVolume` (AudioToolbox), `kAudioDevicePropertyVolumeDecibels`, `kAudioDevicePropertyMute` | P | none | event-driven | dB isn't shown anywhere in macOS UI. Good qalm metric |
| Input gain | scalar 0.353, −3.5 dB | same, input scope | P | none | event-driven | |
| Device running somewhere | out 0, in 0 | `kAudioDevicePropertyDeviceIsRunningSomewhere` | P | none | event-driven | This is the "mic in use" signal, the same as the orange dot |
| Who uses audio | 31 process objects, none running | `kAudioHardwarePropertyProcessObjectList` → `kAudioProcessPropertyPID`, `…IsRunningInput/Output`, `…BundleID` (macOS 14+) | P | none | event-driven | Names *which app* has the mic open, which macOS only shows in Control Center |
| All devices | built-in mic, built-in speakers, iPhone Continuity mic | `kAudioHardwarePropertyDevices` | P | none | event-driven | Device names can contain the owner's name |
| AirPods battery | L 89%, R 93%, case 8% (AirPods connected, not the audio route) | `system_profiler SPBluetoothDataType -json` → `device_connected[].…device_batteryLevelLeft/Right/Case` | P (CLI) | none | poll ≤ 1/min (spawns a process, ~50 ms) | CoreAudio has no battery property. See section 9 |

## 4. Battery and power

All `AppleSmartBattery` values are read with `IOServiceGetMatchingService(…, IOServiceMatching("AppleSmartBattery"))` + `IORegistryEntryCreateCFProperties` (U, no permission, cheap, poll every 5–10 s; also event-driven through `IOPSNotificationCreateRunLoopSource`).

| Metric | Observed | Key | Class | Notes |
|---|---|---|---|---|
| Percent | 17% (UI-rounded); SoC 17 | IOPS `Current Capacity`; `CurrentCapacity`; `BatteryData.StateOfCharge` | P / U | |
| Raw charge | 762 mAh of 4566 mAh | `AppleRawCurrentCapacity`, `AppleRawMaxCapacity` | U | |
| Design capacity | 4629 mAh | `DesignCapacity` | U | |
| Health | **98.6%** (4566/4629). IOPS `BatteryHealth` = "Good" | computed | U / P | `NominalChargeCapacity` 4693 is the figure System Settings rounds into "Maximum Capacity" (101% → shown as 100%). Pick one formula and say which |
| Cycle count | 88 of 1000 design | `CycleCount`, `DesignCycleCount9C` | U | |
| Battery temperature | 29.6 °C (`Temperature` 2960 = 0.01 °C); `VirtualTemperature` 22.69 °C; HID gas-gauge sensors 22.0–22.8 °C | `Temperature` | U | `Temperature` reads high while charging; the gas-gauge HID sensors agree with `VirtualTemperature` |
| Voltage | 11.581 V pack; cells 3.858 / 3.862 / 3.861 V | `Voltage` (mV), `BatteryData.CellVoltage` | U | 3-cell pack. Cell imbalance is a nice health metric |
| Amperage | +1.862 A (charging) | `Amperage`, `InstantAmperage` (mA, signed) | U | |
| Battery power | +21.56 W (V×I) | computed, or `PowerTelemetryData.BatteryPower` = 21563 mW | U | |
| **System power in** | **28.61 W** at 19.94 V / 1.435 A | `PowerTelemetryData.SystemPowerIn`, `SystemVoltageIn`, `SystemCurrentIn` | U | Power drawn from the adapter now |
| **System load** | **7.05 W** | `PowerTelemetryData.SystemLoad` (mW) | U | What the whole Mac is consuming. Works on battery too |
| Adapter loss | 0.698 W | `PowerTelemetryData.AdapterEfficiencyLoss` | U | |
| Adapter | "30W USB-C Power Adapter", Apple Inc., 30 W, 20 V / 1.49 A contract, PD menu 5/9/15/20 V, FW 01030053 | `IOPSCopyExternalPowerAdapterDetails()` (P); `AdapterDetails` (U) | P | Drop `SerialString` |
| Charging state | IsCharging yes, ExternalConnected yes, FullyCharged no, NotChargingReason 0, ChargerInhibitReason 0, ChargingCurrent 5453 mA, ChargingVoltage 3956 mV | `IsCharging`, `ChargerData.*` | U | `NotChargingReason` ≠ 0 explains "Not Charging" (e.g. a hold at the limit or temperature) |
| Time remaining | to full 192–201 min; `IOPSGetTimeRemainingEstimate()` = −2 (unlimited, on AC) | IOPS `Time to Full Charge`/`Time to Empty`; `AvgTimeToFull` | P / U | 65535 = unknown |
| Optimized charging / charge limit | No limit active: `/Library/Preferences/com.apple.powerd.charging.plist` `policies` is an empty keyed archive; SMC `CHTE` = 0; IOPS has no "Optimized Battery Charging Engaged" key now | file read + SMC | U | **Not verified with a limit set.** IOPS adds `Optimized Battery Charging Engaged` when it's active. The plist format is undocumented |
| Low Power Mode | false | `ProcessInfo.isLowPowerModeEnabled` (event: `NSProcessInfoPowerStateDidChange`), IOPS `LPM Active` | P | |
| Gauge chip | `DeviceName` bq40z651, ChemID 29845 | U | | |
| Lifetime | max temp 37 °C, min 2 °C, avg 21.6 °C, max charge current 5.317 A, max discharge −3.189 A, pack 10.205–13.374 V, operating time 13300 h? (unit unclear) | `BatteryData.LifetimeData.*` | U | Units partly unknown |
| Other useful keys | `Qmax` per cell (4926/4893/4864), `WeightedRa` (cell resistance 63/72/78), `PermanentFailureStatus` 0, `BatteryCellDisconnectCount` 0, `CarrierMode`, `DailyMaxSoc`/`DailyMinSoc` | `BatteryData` | U | `Serial` (pack serial) is present: never show it |

## 5. Thermal and power

| Metric | Observed | API and exact key | Class | Permission | Update cost | Notes and risks |
|---|---|---|---|---|---|---|
| Thermal state | 0 (nominal) | `ProcessInfo.thermalState`, `thermalStateDidChangeNotification` | P | none | event-driven | |
| Thermal pressure | 0 (nominal) | `notify_register_check("com.apple.system.thermalpressurelevel")` + `notify_get_state` | P (libnotify; name undocumented) | none | event-driven (`notify_register_dispatch`) | 5 levels, finer than `thermalState` |
| SoC die temps | PMU `tdie1–14` 29.1–32.3 °C, PMU2 `tdie1–10` 26.6–28.5 °C, `NAND CH0 temp` 27 °C, 6× `gas gauge battery` 22.0–22.8 °C (47 services) | `IOHIDEventSystemClientCreate` → `SetMatching({PrimaryUsagePage: 0xff00, PrimaryUsage: 5})` → `CopyServices` → `IOHIDServiceClientCopyEvent(s, 15, 0, 0)` → `IOHIDEventGetFloatValue(e, 15<<16)`; name from `Product` | U | none | poll 0.5–1 Hz (~1 ms for all) | Ignore `tdev` values near −22 °C (unpopulated) and `tcal` (51.8 = calibration constant). "SoC temperature" = max of PMU `tdie*` |
| HID current/voltage rails | page 0xff08 usage 2/3 return 39/42 services, but values are ~15000–16000 (garbage) | same API, type 25 | U | none | — | **Not usable** with this field/type combination. Use SMC or IOReport for power instead |
| SMC temperatures | 2129 keys in total. Useful `flt` keys: `Tp0*`/`Tp1*`/`Tp3*` P-cluster 35–77 °C (sets of three, likely instant/avg/max: use the lowest of each set), `Te0*` E-cluster 31–45 °C, `Tg0*` GPU 30–37 °C, `Ts0*` SoC/SRAM 30–40 °C, `TB0T/TB1T/TB2T` battery 22.5–23 °C, `TCMz` 44.4 °C, `TVh0–2` 41–46 °C (VR hot spots), `TPD0–F`/`TRD0–8` 27–33 °C, `TAOL` 22.4 °C (airflow/ambient), `TW0P` 29.5 °C (Wi-Fi) | AppleSMC user client: `IOServiceOpen("AppleSMC")`, `IOConnectCallStructMethod(conn, 2, …)` with the 80-byte `SMCParamStruct`, `data8` = 9 (key info) then 5 (read); `#KEY` + `data8` = 8 to enumerate | U | none | cheap per key (~10–50 µs); poll ≤ 1 Hz | Key meanings on M4 are community-inferred, not documented. `flt` is little-endian float32; `ui16`/`ui32` are **little-endian** on Apple silicon. Read-only selectors only (5, 8, 9) |
| SMC power | `PSTR` 6.16 W (system total), `PDTR` 28.6 W (DC in), `PPBR` 1.15 W, `PHPS` 0.81 W, `PMVC` 1.50 W, `PZC0`/`PZC1` 0.8 W | SMC `flt` | U | none | cheap | `PSTR` tracks `PowerTelemetryData.SystemLoad` (7.05 W at a different instant). Prefer the battery registry; use SMC as a cross-check |
| Fans | none (no `FNum`/`F0Ac` keys) | SMC | U | — | — | Fanless Air: say "passive cooling", don't show 0 RPM |
| Lid (SMC) | `MSLD` = 0 (open) | SMC | U | none | cheap | Also in IORegistry, see section 11 |
| CPU/GPU/ANE power | CPU 0.81 W (PCPU 0.51, ECPU 0.30), GPU 0.17 W, DRAM 0.27 W, AMCC 0.19 W, DISP 0.11 W, DCS 0.12 W; per core PCPU0–3, ECPU0–5; ANE, ISP, AVE, VDEC, PCIe channels present (≈0 at idle) | libIOReport: `IOReportCopyChannelsInGroup("Energy Model", nil, 0,0,0)` → `IOReportCreateSubscription` → `IOReportCreateSamples` ×2 → `IOReportCreateSamplesDelta` → `IOReportSimpleGetIntegerValue(ch, 0)` ÷ Δt, scaled by `IOReportChannelGetUnitLabel` (mJ / nJ) | X | **none, no root** | poll 1 Hz (one subscription, ~1–3 ms per sample) | This is what `powermetrics` shows, without root. The `GPU Energy` channel is in nJ while others are in mJ: always scale by unit |
| Per-cluster frequency | Residency per P-state for ECPU0–5 (V0P7…V7P0, 8 states) and PCPU0–3 (V0P19…, 20 states), GPU `GPUPH` OFF/P1… | IOReport group "CPU Stats" / subgroup "CPU Core Performance States"; "GPU Stats" / "GPU Performance States"; `IOReportStateGetCount`/`GetNameForIndex`/`GetResidency` | X | none | poll 1 Hz | Turn residency into MHz with the DVFS tables below: avg freq = Σ(residency_i × f_i) / Σ non-idle residency |
| DVFS tables | E-cluster `voltage-states1-sram`: 900, 1080, 1476, 1860, 2172, 2496, 2808, 2892 MHz (8 states). P-cluster `voltage-states5-sram`: 912 → **4464 MHz** (20 states). GPU AGX `perf-states` (Hz, mV): 338 → 1470 MHz | IORegistry `pmgr` node properties (Data, u32 pairs) and `sgx` node `perf-states` | U | none | once | The P-core 4.46 GHz top state matches M4 specs. GPU table entries come in pairs of variants (e.g. 1056/1053), so de-duplicate |
| `powermetrics` | not run | needs root | — | root | — | Not available. IOReport covers most of it |

## 6. CPU, GPU and memory

| Metric | Observed | API | Class | Permission | Update cost | Notes |
|---|---|---|---|---|---|---|
| Chip / model | Apple M4, Mac16,12 | `sysctlbyname("machdep.cpu.brand_string")`, `hw.model` | P | none | once | |
| Clusters | perflevel0 "Performance" 4 cores, 16 MB L2; perflevel1 "Efficiency" 6 cores, 4 MB L2 | `hw.nperflevels`, `hw.perflevelN.physicalcpu/.name/.l2cachesize` | P | none | once | |
| Core → cluster map | logical 0–5 = E, 6–9 = P | IORegistry `IOPlatformDevice` entries with `cluster-type` "E"/"P" and `logical-cpu-id` | U | none | once | Don't assume the order; read it |
| Per-core usage | cpu0 23.2%, cpu1 15%, cpu2 8%, cpu3 5%, cpu4–9 2–3% over 1 s | `host_processor_info(PROCESSOR_CPU_LOAD_INFO)`, tick deltas | P | none | poll 1 Hz | `vm_deallocate` the returned array every call or it leaks |
| Load average | 2.74 / 3.53 / 2.83 | `getloadavg` | P | none | cheap | |
| GPU utilization | Device 25%, Renderer 25%, Tiler 25%, in-use system memory 697 MB, alloc 2.72 GB; 8 GPU cores | IORegistry `IOAccelerator` (AGXAcceleratorG16) → `PerformanceStatistics` dict: `Device Utilization %`, `Renderer Utilization %`, `Tiler Utilization %`, `In use system memory` | U | none | poll 1 Hz | Matches Activity Monitor's GPU History |
| Memory pressure | level 1 (normal); `memorystatus_level` 54% | `sysctl kern.memorystatus_vm_pressure_level`, `kern.memorystatus_level`; events via `DispatchSource.makeMemoryPressureSource` | P | none | event-driven | |
| Swap | 2729 MB used of 4096 MB | `sysctl vm.swapusage` (`xsw_usage`) | P | none | cheap | |
| Breakdown | free 0.12, active 4.16, inactive 4.09, wired 2.48, compressed 4.55, app 5.44, cached 2.86 GB; 105.5 M compressions, 642 k swap-outs | `host_statistics64(HOST_VM_INFO64)`; app = `internal_page_count − purgeable_count`, cached = `external_page_count + purgeable_count`, compressed = `compressor_page_count` | P | none | poll 0.5–1 Hz | Same formulas as Activity Monitor. Page size is 16 KB |

## 7. Storage

| Metric | Observed | API | Class | Permission | Update cost | Notes |
|---|---|---|---|---|---|---|
| Volumes | `/` "Macintosh HD", APFS, 245.1 GB total, 20.6 GB available, 28.5 GB "available for important usage" | `FileManager.mountedVolumeURLs` + `URLResourceValues` (`volumeAvailableCapacityForImportantUsageKey`, …) | P | none | event-driven (`NSWorkspace.didMountNotification`) | "Important usage" counts purgeable space. Finder shows that figure |
| Encrypted flag | `volumeIsEncrypted` = false although FileVault is On | `URLResourceKey.volumeIsEncryptedKey` | P | none | — | **Misleading** on the APFS system/data volume pair. Use `fdesetup status` |
| SSD model / firmware | "APPLE SSD AP0256Z", firmware 2973.120 | IORegistry `AppleANS3CGv2Controller`: `Model Number`, `Firmware Revision` | U | none | once | Serial omitted |
| **NVMe SMART** | critical warning 0, temp 26 °C, spare 100% (threshold 99%), **percentage used 0%**, **data read 24.97 TB, written 7.20 TB**, power cycles 112, **power-on 311 h**, unsafe shutdowns 8, media errors 0 | `IOServiceGetMatchingServices({IOPropertyMatch: {"NVMe SMART Capable": true}})` (an `IOEmbeddedNVMeBlockDevice`) → `IOCreatePlugInInterfaceForService(dev, AA0FA6F9-C2D6-457F-B10B-59A13253292F, kIOCFPlugInInterfaceID)` → `QueryInterface(CCD1DB19-FD9A-4DAF-BF95-12454B230AB6)` → vtable +40 `SMARTReadData(self, 512-byte buf)` | U | **none, no root** | poll ≤ 1/hour | Buffer is the standard NVMe log page 0x02. Data units × 512 000 bytes. Release the interface (+24) and destroy the plugin |
| Disk throughput | since boot read 709.7 GB, written 240.3 GB; live 69.6 KB/s read | IORegistry `IOBlockStorageDriver` → `Statistics` → `Bytes (Read)`, `Bytes (Write)`, `Operations`, `Total Time` (ns) | U (keys are public constants in `IOBlockStorageDriver.h`) | none | poll 1 Hz | Sum across drivers; latency = Δtime / Δops |

## 8. Network

| Metric | Observed | API | Class | Permission | Update cost | Notes |
|---|---|---|---|---|---|---|
| Per-interface throughput | en0 in 2.4 KB/s, out 4.5 KB/s | `getifaddrs`, `AF_LINK` entries, `if_data.ifi_ibytes/ifi_obytes` deltas | P | none | poll 1 Hz | `if_data` counters are **32-bit and wrap at 4 GB** (en0 is already at 3.1 GB). For totals use `sysctl(NET_RT_IFLIST2)` → `if_msghdr2.ifm_data` (`if_data64`) |
| Primary interface | en0 | `SCDynamicStoreCopyValue("State:/Network/Global/IPv4")["PrimaryInterface"]` | P | none | event-driven (SCDynamicStore notifications) | |
| VPN / utun | utun0–utun10 up, little traffic | interface names `utun*`, `ipsec*`, `ppp*` | P | none | event-driven | `utun` interfaces exist without any VPN (iCloud Private Relay, Continuity, etc.). Call it a VPN only when the primary interface or a scoped default route is a utun, or `NEVPNManager`/`SCNetworkConnection` says so |
| Wi-Fi RSSI / noise / SNR | −59 dBm / −96 dBm / 37 dB | `CWWiFiClient.shared().interface()` → `rssiValue()`, `noiseMeasurement()` | P | none | poll 0.5 Hz | |
| Channel / band / width | ch 120, 5 GHz, 40 MHz | `wlanChannel()` → `channelNumber`, `channelBand`, `channelWidth` | P | none | event-driven (`CWEventDelegate`) | |
| PHY / Tx rate | 802.11ax (raw 6), 309 Mbps | `activePHYMode()`, `transmitRate()` | P | none | poll | |
| Security | 9 = WPA2 Enterprise | `security()` (`CWSecurity` raw value) | P | none | event-driven | |
| Tx power | 1496 "mW" | `transmitPower()` | P | none | — | Implausible value; don't show it |
| SSID / BSSID | **nil** | `ssid()`, `bssid()` | P | **Location Services** (CoreLocation authorization for the app) | — | Without Location permission both return nil. `countryCode()` was nil too |
| Public IP | not called | any HTTPS echo service | — | network | on demand | Possible, but it sends a request to a third party. Make it opt-in |

## 9. Bluetooth

| Metric | Observed | API | Class | Permission | Update cost | Notes |
|---|---|---|---|---|---|---|
| Controller | On, BCM_4388C2, firmware 23.5.224.1477 | `system_profiler SPBluetoothDataType -json` → `controller_properties` | P (CLI) | none | once | |
| Connected devices + battery | AirPods (product 0x2024): left 89%, right 93%, case 8% | `system_profiler SPBluetoothDataType -json` → `device_connected[]` keys `device_batteryLevelLeft/Right/Case/Main`, `device_minorType`, `device_productID` | P (CLI) | none | poll ≤ 1/min (process spawn, 50 ms here) | The most reliable no-permission path for AirPods. Values are strings like "89%" |
| IOBluetooth API | **process killed by TCC** (`__TCC_CRASHING_DUE_TO_PRIVACY_VIOLATION__`) | `IOBluetoothDevice.pairedDevices()`, `IOBluetoothHostController.default()` | P | **Bluetooth** (TCC) + `NSBluetoothAlwaysUsageDescription` in Info.plist | event-driven | Without the Info.plist key macOS kills the process outright. qalm' hand-built bundle must add the key before touching IOBluetooth. With permission, the undocumented selectors `batteryPercentLeft/Right/Case/Single` exist on `IOBluetoothDevice` (unverified: not run) |
| HID accessory battery | Only the internal keyboard/trackpad (`BatteryPercent` nil) | IORegistry `AppleDeviceManagementHIDEventService` → `BatteryPercent` | U | none | poll 1/min | Magic Keyboard/Mouse/Trackpad show up here when connected. None were connected |

## 10. Trackpad (Force Touch)

| Metric | Observed | API | Class | Permission | Update cost | Notes |
|---|---|---|---|---|---|---|
| NSEvent pressure | API present; a window was shown for 3 s with a `pressureChange(with:)` override; no events (nobody pressed) | `NSView.pressureChange(with:)` → `NSEvent.pressure` (0–1), `.stage` (0/1/2), `.stageTransition`; `NSPressureConfiguration` | P | none | event-driven | Only inside qalm' own window and only while the cursor is over it. Normalized and nonlinear, saturating at the deep-click stage |
| MultitouchSupport device | 1 device, built-in, surface 121.94 × 74.08 mm, family 110 (0x6e, "26 cols × 18 rows" sensor), `MTDeviceSupportsForce` true; `MTDeviceStart` returned 0; 0 contact frames in 3 s (expected) | `MTDeviceCreateList()`, `MTDeviceIsBuiltIn`, `MTDeviceGetSensorSurfaceDimensions` (1/100 mm), `MTDeviceGetFamilyID`, `MTDeviceSupportsForce`, `MTRegisterContactFrameCallback`, `MTDeviceStart(dev, 0)`, `MTDeviceStop` | X | none observed (worked from Terminal; a hardened, signed app may need Input Monitoring; unverified) | event-driven (~90–125 Hz frames while touched) | Per-finger contact struct has position, velocity, `size`, `zDensity`, `pressure`, ellipse axes and angle. The struct layout is reverse-engineered and changes between OS versions. **This probe couldn't verify per-finger pressure values, since no one touched the trackpad** |

**Weighing-scale verdict.** It works as a novelty, not as an instrument. TrackWeight (open source) uses a fork of the OpenMultitouchSupport wrapper around MultitouchSupport. Its README says the Force Touch pressure arrives already in roughly grams. The trackpad only reports pressure while it senses capacitance, so a finger must stay on the pad: you rest a finger, add the object, and read the lowest pressure that keeps contact. Calibration was done by putting the trackpad on a kitchen scale and adjusting against known weights. It gives no accuracy figure, no maximum load and no linearity data. Metal objects may need paper underneath. My assessment, partly inferred:
- **Resolution** is about a gram, but finger force is mixed into every reading. The finger's own variable force is the main error, likely several grams.
- **Maximum load** is set by the force sensors' range, which tops out around the deep-click threshold of a few hundred grams. Heavier objects saturate it or trigger clicks and haptics.
- **Linearity** is good in the middle of the range and worse near both ends (unverified here).
- **Calibration** for qalm would be a tare with the finger alone, then a two-point fit using known masses (for example coins: a US nickel is 5.000 g). Store the coefficients per device.

Public `NSEvent.pressure` isn't usable as a scale: it is normalized, tied to click stages and only arrives while clicking. A scale feature requires X-class MultitouchSupport, so it fits a lab or toy section at most.

**Contact layout as qalm reads it** (`ContactLayout.mtTouch96` in `QalmSensors/Force/ContactFrameParser.swift`, macOS 14 to 26, 96-byte stride; read-only, through `dlopen`). Offsets: 16 identifier (Int32), 20 state, 32/36 position x/y (normalised 0…1 from the bottom-left), 48 zTotal, 52 pressure (≈ grams, TrackWeight's claim), 56 angle (radians), 60/64 ellipse major/minor axis (mm). A recorded finger on macOS 26.5.2 (25F84) read angle 1.30 rad and axes 8.31 × 7.23 mm. Only touching contacts (states 3 to 5) become `ForceFrame.touches` and count in `contacts`, but `grams` and `normalized` sum the pressure of settled contacts only (state 4), since pressure ramps while a finger makes or breaks contact. A single contact above 2000 g is clamped to 2000 g instead of dropping the frame (a dropped frame looks like a lift-off). The device list and pointer are re-acquired from `MTDeviceCreateList` on every start and dropped on stop; a failed start is retried after "Undocumented sensors" is switched off and on. The touches carry positions clamped to 0…1, axes clamped to 0…100 mm and a non-finite angle or axis read as 0 (they only draw the scale's pad diagram, so an odd value never drops the frame). The existing range checks on state, pressure, zTotal and position still drop a frame whose layout looks wrong. Positions are used only to draw the current frame; nothing is stored or written.

## 11. Misc

| Metric | Observed | API | Class | Permission | Update cost | Notes |
|---|---|---|---|---|---|---|
| Uptime | 270 252 s awake (≈ 3.1 days, excludes sleep) | `ProcessInfo.systemUptime` (awake time); `clock_gettime(CLOCK_MONOTONIC_RAW)`/`CLOCK_MONOTONIC` include sleep | P | none | cheap | Show both "since boot" and "awake time" |
| Boot time | 2026-11-26 23:19:57 UTC | `sysctl kern.boottime` | P | none | once | |
| Last sleep / wake | sleep 10:18:35, wake 10:19:29 UTC | `sysctl kern.sleeptime`, `kern.waketime` | P/U | none | event-driven (`NSWorkspace.didWakeNotification`) | |
| Wake reason | `smc.sysState.Wake(0x70070000) lid SMC.OutboxNotEmpty RTP.multi-touch` | `sysctl kern.wakereason` | U | none | on wake | Raw, but readable: here "opened the lid, touched the trackpad" |
| Sleep reason | "Notification Wake Back to Sleep" | IOPMrootDomain `Last Sleep Reason` | U | none | on wake | `Last Wake Reason` was nil. Use `kern.wakereason` |
| Power log | `Wake from Deep Idle [CDNVA] : due to … lid … UserActivity Assertion Using AC (Charge:14%)` | `pmset -g log` (read-only CLI) | P (CLI) | none | on demand (slow; the log is large: tail it) | Gives the history of sleeps, dark wakes and wake requests (e.g. dasd) |
| Lid state | `AppleClamshellState` = 0 (open), `AppleClamshellCausesSleep` = 0 | IORegistry `IOPMrootDomain` | U | none | cheap / interest notification | |
| Keyboard backlight | 0.692, auto true, built-in true | CoreBrightness `KeyboardBrightnessClient` `-copyKeyboardBacklightIDs`, `-brightnessForKeyboard:(u64)`, `-isAutoBrightnessEnabledForKeyboard:`, `-isKeyboardBuiltIn:` | X | none | poll on demand | The `kbd-backlight` registry node has no level property |
| Camera in use | built-in, Desk View and 2 Continuity cameras: all `runningSomewhere` = 0 | CoreMediaIO `kCMIOHardwarePropertyDevices` → `kCMIODevicePropertyDeviceIsRunningSomewhere` | P | none (no camera permission needed to query) | poll 1 Hz or `CMIOObjectAddPropertyListenerBlock` | Same signal as the green dot |
| Mic in use | 0 | CoreAudio `kAudioDevicePropertyDeviceIsRunningSomewhere` on input devices (section 3) | P | none | event-driven | |
| SIP | enabled | `csrutil status` (read-only) | P (CLI) | none | once | |
| FileVault | On | `fdesetup status` | P (CLI) | none | once | |
| Gatekeeper | assessments enabled | `spctl --status` | P (CLI) | none | once | |
| Serial number | readable (10 chars, not printed) | IORegistry `IOPlatformExpertDevice` `IOPlatformSerialNumber` | U | none | once | **Sensitive.** Never log it, show it unmasked or send it to Claude |
| Time Machine | "No destinations configured"; `tmutil latestbackup` fails to mount | `tmutil destinationinfo`, `tmutil latestbackup` | P (CLI) | `latestbackup` may need Full Disk Access when a destination exists | on demand | Nothing to show on this Mac |
| Now Playing (MediaRemote) | `MRMediaRemoteGetNowPlayingInfo` called back with **0 keys**; `…ApplicationIsPlaying` → false. Same from an unsigned `swiftc` binary | MediaRemote `MRMediaRemoteGetNowPlayingInfo(queue, block)` | X | none | event-driven (`MRMediaRemoteRegisterForNowPlayingNotifications`) | **Inconclusive**: nothing was playing. Since macOS 15.4, MediaRemote is widely reported to return nothing to non-Apple processes. Workarounds route through an Apple-signed host such as `/usr/bin/perl`, which is fragile. Assume it's broken for qalm on macOS 26 |
| Now Playing (fallback) | not run (would trigger an Automation prompt) | AppleScript via `NSAppleScript`: `tell application "Music" to get {name, artist} of current track` / same for "Spotify" | P | **Automation** (TCC per target app) + `NSAppleEventsUsageDescription` | poll on demand | Check `NSRunningApplication` for the bundle ID first so the script never launches the player |

---

## Recommended Swift implementation notes (`QalmSensors`)

**Module shape.** Make `QalmSensors` its own target that depends on nothing but `QalmCore` (the existing core target), and make it a `FeatureModule` with its own switch (C8). Give it one `SensorHub` actor that owns a single 1 Hz timer that runs only while a sensor view or the notch overlay is visible (C7). Each source is a small `struct` conforming to `protocol SensorSource { func sample() -> [Reading] }` and reporting `availability: .available | .needsPermission(String) | .unavailable(reason)`. A failed source returns `.unavailable` and the UI hides the row (C10: say why in Settings).

**Loading X frameworks safely.**
```swift
enum Private {
    static func handle(_ path: String) -> UnsafeMutableRawPointer? { dlopen(path, RTLD_NOW | RTLD_LOCAL) }  // load once, cache, never dlclose
    static func fn<T>(_ h: UnsafeMutableRawPointer?, _ name: String, as: T.Type) -> T? {
        guard let h, let p = dlsym(h, name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }
}
```
- Paths: `/System/Library/PrivateFrameworks/{DisplayServices,CoreBrightness,MultitouchSupport,MediaRemote}.framework/<Name>` and `/usr/lib/libIOReport.dylib`. They live in the dyld shared cache, so a missing file on disk doesn't matter: dlopen still works.
- Every symbol is optional. A `nil` means the feature is unavailable, never a crash.
- ObjC classes (`CBTrueToneClient`, `CBBlueLightClient`, `KeyboardBrightnessClient`): `NSClassFromString` after `dlopen`, check `responds(to:)`, then call through `method(for:)` cast to an `@convention(c)` type. Never use `perform(_:)` for BOOL or float returns.
- Struct out-parameters (Night Shift `StatusData`): pass an over-allocated, zeroed buffer (64 bytes) and read fields by offset.
- Gate every X source behind an OS-version allowlist (`ProcessInfo.operatingSystemVersion`). On an unknown major version, run one self-test sample and disable the source if the values are implausible.

**Signatures verified on this Mac (macOS 26.5.2).** The MultitouchSupport ones were corrected to match OpenMultitouchSupport's header: the contact-frame callback returns `Void` and `MTDeviceStop` takes one argument (the earlier `Int32` return and second argument were harmless on arm64):
```swift
// DisplayServices
typealias DSGetBrightness = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32   // 0 = success
typealias DSBool          = @convention(c) (CGDirectDisplayID) -> Bool  // CanChangeBrightness, HasAmbientLightCompensation, AmbientLightCompensationEnabled
// libIOReport
typealias IOReportCopyChannelsInGroup = @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFMutableDictionary>?
typealias IOReportMergeChannels       = @convention(c) (CFMutableDictionary, CFMutableDictionary, CFTypeRef?) -> Void
typealias IOReportCreateSubscription  = @convention(c) (UnsafeRawPointer?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> OpaquePointer?
typealias IOReportCreateSamples       = @convention(c) (OpaquePointer, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
typealias IOReportCreateSamplesDelta  = @convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
typealias IOReportChannelGetString    = @convention(c) (CFDictionary) -> Unmanaged<CFString>?   // GetGroup, GetSubGroup, GetChannelName, GetUnitLabel (+0, unretained)
typealias IOReportSimpleGetIntegerValue = @convention(c) (CFDictionary, Int32) -> Int64
typealias IOReportStateGetCount       = @convention(c) (CFDictionary) -> Int32
typealias IOReportStateGetNameForIndex = @convention(c) (CFDictionary, Int32) -> Unmanaged<CFString>?
typealias IOReportStateGetResidency   = @convention(c) (CFDictionary, Int32) -> Int64
typealias IOReportChannelGetFormat    = @convention(c) (CFDictionary) -> UInt8   // 1 simple, 2 state
// MultitouchSupport
typealias MTDeviceCreateList = @convention(c) () -> Unmanaged<CFArray>?
typealias MTDeviceGetSensorSurfaceDimensions = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32
typealias MTContactFrameCallback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Void
typealias MTRegisterContactFrameCallback = @convention(c) (UnsafeMutableRawPointer, MTContactFrameCallback) -> Void
typealias MTDeviceStart = @convention(c) (UnsafeMutableRawPointer, Int32) -> Int32
typealias MTDeviceStop = @convention(c) (UnsafeMutableRawPointer) -> Int32   // one argument
// MediaRemote
typealias MRGetNowPlayingInfo = @convention(c) (DispatchQueue, @escaping @convention(block) (CFDictionary?) -> Void) -> Void
// IOKit HID (U, exported but not in Swift headers): declare with @_silgen_name
@_silgen_name("IOHIDEventSystemClientCreate") func IOHIDEventSystemClientCreate(_: CFAllocator?) -> Unmanaged<AnyObject>?
@_silgen_name("IOHIDEventSystemClientSetMatching") func IOHIDEventSystemClientSetMatching(_: AnyObject, _: CFDictionary) -> Int32
@_silgen_name("IOHIDEventSystemClientCopyServices") func IOHIDEventSystemClientCopyServices(_: AnyObject) -> Unmanaged<CFArray>?
@_silgen_name("IOHIDServiceClientCopyProperty") func IOHIDServiceClientCopyProperty(_: AnyObject, _: CFString) -> Unmanaged<AnyObject>?
@_silgen_name("IOHIDServiceClientCopyEvent") func IOHIDServiceClientCopyEvent(_: AnyObject, _: Int64, _: Int32, _: Int64) -> Unmanaged<AnyObject>?
@_silgen_name("IOHIDEventGetFloatValue") func IOHIDEventGetFloatValue(_: AnyObject, _: Int32) -> Double
```
Prefer `dlsym(RTLD_DEFAULT, …)` over `@_silgen_name` in the app so a missing symbol degrades instead of failing at load time.

**Specific guidance.**
- **IOReport:** create one subscription at start (Energy Model + CPU/GPU performance-state groups), keep the previous sample and compute deltas each tick. Release the samples. Scale by each channel's unit label.
- **SMC:** the struct must be exactly 80 bytes with `result` at offset 40. Assert it with `MemoryLayout` (the C `keyInfo` struct needs 3 bytes of padding after `dataAttributes`). Open the connection once and issue only selector 2 with `data8` ∈ {5, 8, 9}. Never 6 (write). Cache key info (`data8` = 9) per key.
- **IORegistry:** read single keys with `IORegistryEntryCreateCFProperty` rather than whole property dictionaries (`AppleSmartBattery` is large). For battery changes, use `IOPSNotificationCreateRunLoopSource` instead of polling.
- **Sendability (Swift 6):** wrap IOKit handles and CF objects in `final class … : @unchecked Sendable` boxes owned by the `SensorHub` actor. MultitouchSupport callbacks arrive on a private thread, so hop to the actor.
- **Privacy:** never read or show `IOPlatformSerialNumber`, the battery `Serial`, adapter `SerialString` or the Wi-Fi MAC unless the user asks, and never send them to Claude. Device names may contain the user's name.
- **Permissions to declare** in qalm' Info.plist only if those sources ship: `NSBluetoothAlwaysUsageDescription` (IOBluetooth, required or the process is killed), `NSLocationUsageDescription` (Wi-Fi SSID), `NSAppleEventsUsageDescription` (Music/Spotify fallback).

## Not available without root (or not available at all) on this Mac

- `powermetrics` (needs root). IOReport gives the same CPU/GPU/ANE energy and residency data without it.
- SMC writes of any kind (fan control, charge limit through `CHWA`/`CHTE`, etc.). Not attempted, by design.
- `sudo`-only `pmset` changes, `fs_usage`, `dtrace`, `opensnoop` (per-process disk I/O). Read-only `pmset -g` works.
- Per-process network bytes: `nettop` works as a normal user, but there's no public API. Not probed.
- Wi-Fi SSID/BSSID: not root, but blocked without Location permission.
- IOBluetooth device list: not root, but blocked without Bluetooth TCC (the process is killed).
- MediaRemote Now Playing for third-party processes: blocked by entitlement checks since macOS 15.4, by public reports. Here it returned empty, inconclusive.
- Fan RPM: no fan on this machine.
- ProMotion and XDR reference modes: not present on this hardware.
- Optimized-charging decision details (why charging was deferred, the predicted unplug time): only in powerd's private state; not found readable.
- HID current/voltage rail sensors (page 0xff08): enumerable, but the values from the tested event field are garbage.

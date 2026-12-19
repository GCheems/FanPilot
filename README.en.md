# FanPilot

[简体中文](README.md) · English

FanPilot is a macOS menu bar app for hardware monitoring and fan control. It shows CPU usage and available temperature and fan readings. On compatible hardware, it offers three adaptive profiles, Quiet, Balanced, and Max Cooling, plus a calibration wizard.

[Source releases](https://github.com/GCheems/FanPilot/releases) · [Hardware test results (Chinese)](docs/ACCEPTANCE.md) · [Contributing (Chinese)](CONTRIBUTING.md) · [MIT License](LICENSE)

## System requirements and compatibility

FanPilot requires macOS 27.0 or later. Hardware testing to date has been on a Mac mini with M4 (`Mac16,10`).

| Feature | Availability in the current version |
| --- | --- |
| CPU usage | CPU usage sampling in the monitor is available across Mac models. |
| Fan monitoring | On Macs with fans, FanPilot displays available data for the first fan when the SMC provides compatible readings. |
| CPU and GPU hotspots | The current temperature sensor keys are configured for the Mac mini with M4 (`Mac16,10`). |
| Adaptive fan control and calibration | Enabled only on Mac mini with M4 (`Mac16,10`) running macOS 27.2.1 build `26B131` or macOS 27.3 build `26C62`. FanPilot checks sensors, fan status, and its self-test before taking control. The 27.3 build has passed a local self-test and handoff to system automatic; long-term operation remains to be observed. |

Active fan control uses the System Management Controller (SMC) through a privileged helper that needs macOS approval. Other configurations run in read-only mode. Use `--inspect` below to check which temperature and fan readings are available on your Mac.

## Build from source

### Run tests and inspect hardware

Use Xcode 27 or later. The tests and read-only hardware inspection run through SwiftPM without an Apple Development signing certificate.

```sh
git clone https://github.com/GCheems/FanPilot.git
cd FanPilot
./Packaging/swiftpm.sh test
./Packaging/swiftpm.sh run FanPilot --inspect
```

`--inspect` reports temperatures, sensor coverage, fan speed, and hardware compatibility without installing or authorizing the helper.

### Build an installable app

Set up a valid Apple Development signing certificate in your local Keychain. You can create one under your team in Xcode after signing in with your Apple Account.

```sh
./Packaging/build-app.sh
```

The packaging script signs the app and helper with the same team identity. It uses the first valid Apple Development signing identity in your Keychain by default. To select a specific identity, list the available identities with `security find-identity -v -p codesigning`, then set `FANPILOT_SIGNING_IDENTITY` to its full name or fingerprint.

Build caches go to `.build/`, and the locally signed app goes to `dist/FanPilot.app`. Git ignores both directories. Releases provide source archives. Anyone with a copy of a signed app bundle can read its signing certificate subject and Team ID.

## Install and use

The app interface is in Simplified Chinese. The steps below include the labels you will see.

1. Move `dist/FanPilot.app` to **Applications** and open it.
2. Quit other fan tools, such as Macs Fan Control. If another tool has set the fan to manual mode, use that tool to return it to automatic first.
3. Select **FanPilot 自适应控制** (Adaptive Control). If prompted, allow FanPilot in **System Settings → General → Login Items & Extensions**. FanPilot continues the request after approval. Select **取消等待** (Cancel Waiting) to cancel a pending start.
4. Select **系统自动** (System Automatic) to return fan control to macOS. FanPilot remembers this choice after confirming the handoff. If prompted to confirm the handoff, select **重试确认系统自动** (Retry System Automatic Confirmation).

Step 1 is enough for read-only monitoring. The remaining steps apply to adaptive control.

If a self-test is required, FanPilot waits for actual and target fan speeds of 1,600 RPM or less, complete temperature readings, and nominal or fair system thermal pressure. The self-test requests at least 1,800 RPM and can request a higher speed based on the current profile and temperature. After the helper confirms the handoff back to macOS, adaptive control enters standby. macOS continues to control the fan during standby.

## Monitoring and adaptive control

When CPU temperature readings are available, the menu bar shows the smoothed CPU temperature by default, with a color band based on the latest reading. The monitor shows current hotspot temperatures, CPU usage, actual and target fan speeds, and recent history. When adaptive control is active, it can also show the temperature the helper uses for fan control. FanPilot samples every 2 seconds while the monitor is visible and every 4 seconds when only the menu bar is visible and neither adaptive control nor calibration is running. Adaptive control uses fresh readings from the helper when available.

### Fan profiles

- FanPilot uses the hotter of the CPU and GPU hotspots, normally with an 8-second exponential smoothing time constant. Balanced requests 2,100 RPM at 80 °C.
- When Quiet or Balanced controls the fan, a 100–200 RPM increase requires support from two consecutive raw readings if readings are complete and the latest raw hotspot is below 90 °C.
- Max Cooling uses the higher of the raw and smoothed temperatures to respond quickly on the way up and slow the fan gradually on the way down. It requests 2,400 RPM at 70 °C, 3,600 RPM at 75 °C, and 4,900 RPM at 80 °C.

### Protection and recovery

- A failed temperature read is retried once. If only one sensor read is missing and both CPU and GPU still have valid readings, adaptive control can continue for up to 15 seconds after the last complete sample. FanPilot can increase the speed of a fan it controls and holds off on speed reductions.
- If multiple sensor reads or an entire sensor group are missing, FanPilot waits up to 5 seconds from the last usable sample, subject to the 15-second limit from the last complete sample. If readings are insufficient and an available hotspot reaches 97 °C, the helper immediately attempts to return any fan it controls to macOS.
- After stopping because of temporary missing readings or high thermal pressure, FanPilot confirms that macOS has control. It retries adaptive control after at least 8 consecutive seconds of complete readings, hotspots below 97 °C, acceptable thermal pressure, and system automatic mode. FanPilot checks the same conditions after waking from sleep. If the handoff cannot be confirmed on quit, the recovery controls remain available.

## Calibrate temperature and fan speed

Open **本机校准…** (Calibration) and choose a quick three-round or full four-round run. Quick calibration tests System Automatic, Balanced, and a third profile selected by the wizard. Full calibration tests System Automatic and all three adaptive profiles.

Keep room temperature, workload, and the unit of work consistent. For each round, start sampling, run the workload for six minutes, and enter the total work completed. Pause the workload between rounds until the temperature returns close to the starting baseline and stays there for 30 seconds.

The wizard compares CPU and GPU hotspot P95 and mean actual fan speed over the final three minutes, along with the total work completed. Among rounds with a CPU hotspot P95 of 85 °C or lower and throughput of at least 97% of the System Automatic baseline, it recommends the one with the lowest average fan speed. You can repeat a round near either threshold and select **应用推荐** (Apply Recommendation) when ready.

## Update or uninstall

Select **系统自动** (System Automatic) and confirm the menu bar status. Open **更多操作** (More Actions), select **移除后台授权** (Remove Background Authorization), then quit FanPilot.

To update, replace the app in **Applications**, reopen it, and enable adaptive control again so macOS loads the matching helper. To uninstall, move the app to the Trash.

## Report an issue

Include the FanPilot version, Mac model, macOS version and build, and reproduction steps. Run `--inspect` as shown above to get hardware readings. macOS unified logs use the `com.fanpilot.local` subsystem. The `temperature` category records missing readings, and `fan` records control events.

```sh
log show --last 10m --info --style compact --predicate 'subsystem == "com.fanpilot.local"'
```

Remove usernames, personal paths, email addresses, and signing identities before posting logs. [GitHub Issues](https://github.com/GCheems/FanPilot/issues)

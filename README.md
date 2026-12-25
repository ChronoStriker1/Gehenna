# Gehenna

Gehenna is a native macOS app and input daemon for the Razer Tartarus Pro. It provides key remapping, macros, per-app profiles, and lighting controls.

## Features

- Three mapping layers, hold-to-switch layers, per-app profiles, and a keymap overlay.
- Four-way or eight-way D-pad mapping and wheel bindings.
- Macro recording and editing, including delay steps and grouped libraries.
- Spectrum, wave, static, breathing, reactive, starlight, and off lighting modes, with brightness and supported speed controls.
- A menu bar app and a Status tab for daemon control and logs.

## Requirements

- macOS 13 or later.
- Razer Tartarus Pro with USB vendor/product ID `1532:0244`.
- Xcode 16 or another Swift 6 toolchain to build from source.
- Input Monitoring permission to read device input and Accessibility permission to emit remapped input.

## Build and run

```sh
git clone https://github.com/ChronoStriker1/Gehenna.git
cd Gehenna
swift build
swift run GehennaApp
```

Connect the Tartarus Pro. In macOS **System Settings → Privacy & Security**, grant Input Monitoring and Accessibility to the application or executable requesting them. Restart it after changing permissions.

Open Keymap to choose bindings, then use Status to start the daemon. Test a simple mapping in a text editor before adding macros or per-app profiles. Use Lighting to change device effects.

For an existing packaged build, install `Gehenna.app` in `/Applications` and verify it with:

```sh
./scripts/verify-app-bundle.sh /Applications/Gehenna.app
```

`swift build` produces executables; it does not create an installable app bundle. The packaged app starts daemon mode through its own executable so macOS permissions apply to the same app identity.

## How it works

The HID layer reads Tartarus events through IOKit. The daemon resolves the active profile and layer, runs the corresponding binding or macro, and emits macOS input events. The GUI exchanges status, active-app information, and control commands with the daemon over local Unix sockets.

While it remaps, the daemon blocks the keypad's own keystrokes with a macOS key mapping that applies to that device only, so other keyboards are not affected. It restores the previous mapping when it stops. If it is killed and the keypad stays silent, start it again or reconnect the keypad.

The daemon normally runs as your user. Optional seize mode requests exclusive device access; availability depends on permissions and whether another process owns the device. The app uses it with a fallback: a normal user can seize the wheel but not the keys. A seized wheel does only what its bindings say, and scrolls in the direction set by the macOS natural scrolling option. A wheel that is not seized keeps its own scrolling and click: a plain scroll binding uses that scrolling as is, and any other wheel binding runs in addition to it.

A held key repeats with the macOS key repeat delay and rate. Macros, modifiers, and Caps Lock do not repeat.

## Configuration

Editable profiles and macros are stored in:

```text
~/Library/Application Support/Gehenna/profiles.json
~/Library/Application Support/Gehenna/macros.json
```

The `configs/` directory supplies default profiles, macros, and the Tartarus Windows-default map. Use the GUI to edit everyday bindings.

## Command-line tools

```sh
swift run GehennaCLI --help
swift run GehennaCLI list --vendor 0x1532 --product 0x0244
swift run GehennaDaemon --enable-output
```

Run one input daemon at a time. Stop the GUI-managed daemon before starting a command-line instance.

To change lighting through daemon control:

```sh
swift run GehennaCLI lighting --product 0x0244 --index 0 --effect spectrum
swift run GehennaCLI lighting --product 0x0244 --index 0 --brightness 180
swift run GehennaCLI lighting --product 0x0244 --index 0 --static 00AAFF --readback
```

For startup at login, run `./scripts/launchd-install.sh`. To remove it, run `./scripts/launchd-uninstall.sh`. The installer records the current project or app path; rerun it if that location changes. See [LaunchAgent setup](docs/launchd.md).

## Troubleshooting

- **No device:** check the USB connection and run the device-list command. Other Razer models are outside the target hardware.
- **Input Monitoring denied, kIOReturnNotPermitted:** grant Input Monitoring, restart the app, and use the normal user daemon.
- **Bindings do not produce input:** check Accessibility permission and that output injection is enabled.
- **Exclusive-access error:** stop any other daemon before probing or restarting.
- **Seize unavailable:** use `--seize-fallback` to continue without exclusive access. See [permissions](docs/permissions.md) for the optional privileged path.

## Development

```sh
swift test
```

The main modules are `GehennaHID` for device access, `GehennaCore` for profiles and macros, and `GehennaDaemonShared` for runtime handling. See the [data model](docs/data-model.md), [input map](docs/input-map.md), and [OpenRazer attribution](docs/third-party-openrazer.md).

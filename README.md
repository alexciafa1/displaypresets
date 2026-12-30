<p align="center">
  <img src="docs/app-icon.png" alt="Display Presets icon" width="112">
</p>

<h1 align="center">Display Presets</h1>

<p align="center">Your displays. Your layouts. One click.</p>
<p align="center"><b>macOS · Apple silicon · v0.5.2 beta · MIT</b></p>
<p align="center"><a href="https://github.com/alexciafa1/displaypresets/releases"><b>Download · GitHub Releases</b></a></p>

Display Presets is a small, native macOS menu bar utility for switching between multiple-display setups. Save the arrangement, primary display and which monitors should be active, then recall a setup without repeatedly opening System Settings.

<p align="center">
  <img src="docs/screenshots/presets.png" alt="Display Presets with sample Work, Focus and Presentation setups" width="700">
</p>

## Features

- Create, edit and apply named display presets from the app or menu bar.
- Arrange monitors by dragging and choose the primary display.
- Specify which monitors should be enabled or disabled in a preset without changing the live setup while editing.
- Enable or disable individual connected displays (experimental).
- Automatically revert an unconfirmed display change after 15 seconds, with a manual restore action.
- Missing required displays make presets unavailable; absent displays that were saved as off are optional. Reconnection refreshes availability.
- Native SwiftUI/AppKit interface, English and Italian, light and dark appearance, and optional launch at login.
- Local storage only. No account, telemetry or network access.

<p align="center">
  <img src="docs/screenshots/editor.png" alt="The preset editor with three synthetic displays" width="540">
</p>

## Requirements and beta status

- Apple silicon (arm64).
- macOS 14 (deployment target) or newer. Tested on an Apple silicon M4 Mac with two external monitors; other hardware and macOS versions are not yet certified.
- Extended desktops; mirrored arrangements are not supported.
- Display enable/disable uses **undocumented SkyLight APIs**. System updates, cables and display firmware may change the behavior. A reversible physical off/on test and automatic restoration succeeded on the test Mac; the full matrix of monitors, reconnect scenarios and sleep/wake is not yet verified.

Display Presets is a beta. Keep at least one usable physical screen active. Before disabling a display for the first time, make sure your work is saved. If a monitor cannot be recovered, reconnect it physically, use another port if needed, or sign out/restart as a last resort. The app does not intentionally disable every display or automatically apply a preset when you connect a monitor. Some window positions may change when a display is disconnected.

## Install

Download the compiled Apple silicon beta from [GitHub Releases](https://github.com/alexciafa1/displaypresets/releases). Extract the ZIP and move the application to Applications. No build is required. This beta is ad-hoc signed, **not notarized**. If macOS blocks a downloaded binary, build from the source instead. The app does not need Accessibility, Screen Recording, administrator access or any network service for its core functionality.

### Build from source

Install the Xcode command line tools if necessary, open a terminal in this repository, and run:

```bash
./build.sh
```

The script compiles for arm64, checks the two localization tables, signs the bundle locally, and runs self-tests. The app is written to:

```text
build.noindex/Display Presets.app
```

The build prefers the 15.2 SDK when present (the SDK used on the test Mac), otherwise it uses the active macOS SDK. To use a different local SDK:

```bash
MACOS_SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)" ./build.sh
```

## Getting started

1. Open Display Presets. Its icon appears in the menu bar.
2. Select **New Preset**, name it, choose which displays are on, arrange them and choose the primary display.
3. Save the preset. The real displays are unchanged until you apply it.
4. Choose a preset from the menu bar or press its Play icon. Confirm the change within 15 seconds or the app attempts to restore the previous arrangement.
5. The **Displays** panel provides live display controls and a restore action. **Settings** includes language and launch at login.

If a preset is unavailable, the app indicates the missing display or unexpected active display. Displays not specified as off in a saved preset are never intentionally turned off as a side effect of applying it.

## Privacy and implementation

The app uses Swift, SwiftUI, AppKit, Quartz Display Services and ServiceManagement, plus dynamically resolved private SkyLight functions for experimental display power control. All presets and recovery identifiers are saved locally in the application's Application Support folder. No user configurations, identifiers, logs or credentials are included in this repository. Screenshots use synthetic display names and configurations.

For more details, see [Testing and recovery](docs/TESTING.md) and [Changelog](CHANGELOG.md). Related open-source projects documenting the private display API pattern include [ScreenTune](https://github.com/antonorlov/screen_tune) and [displaytoggle](https://github.com/calvincchan/displaytoggle); no third-party source is bundled.

## License

MIT. See [LICENSE](LICENSE).

# Testing and recovery

## Automated tests

Run `./build.sh`. The built app's `--self-test` tests model validity, geometry and primary display, overlap and gap rejection, persistence and old preset migration, safe recovery identifier selection, atomic recovery cache, editor toggles, layout adaptation, optional-off/missing display scenarios and bilingual translations. It does not change actual displays.

For an already built bundle:

```bash
"build.noindex/Display Presets.app/Contents/MacOS/Display Presets" --self-test
```

## Manual beta checklist

Save work, use at least two active physical screens, and keep a way to restore display configuration.

- Open from Applications and via the menu bar; test English and Italian and restart.
- Create a preset with one display off, save it and confirm the physical configuration is unchanged until applying.
- Apply a layout-only preset and test both confirmation and 15-second timeout.
- Test off/on of one secondary monitor, then confirm that a timeout restores it.
- Physically unplug a display required to be on; verify the preset becomes unavailable, then reconnect and verify availability.
- A disconnected display that is saved as off should not block an otherwise compatible preset.
- Try sleep/wake, unplugging a previously software-disabled monitor, and disconnecting an external display while the built-in panel is disabled. Results vary by hardware; these require actual testing.
- Confirm all existing presets remain saved after each change.

Test status: model/unit checks passed; live GUI editing, actual secondary off/on and automatic restoration passed on the development M4 Mac. Cable reconnect and sleep/wake permutations have not been comprehensively tested.

## Recovery

Use **Displays → Enable All** or **Restore Previous Arrangement** if available. A software-disabled display may disappear from macOS's enumerated displays; the app retains a same-boot recovery identifier and only uses it to try enabling the previously disabled display. If a physically disconnected monitor is still reported as recoverable by macOS, a preset may fail at activation rather than show unavailable immediately. No arbitrary display ID is used to turn off a screen.

If recovery fails, physically reconnect the affected monitor; if necessary, sign out/restart after saving work. Do not leave yourself without a usable screen. Do not kill WindowServer or change security protections to recover.

## Reporting issues

Describe the macOS version, Mac model, display connection types, expected versus actual behavior and whether a timeout restored the setup. Redact personal names, display UUIDs/serial numbers, usernames and paths from diagnostic output. Please do not attach full local preset or recovery files.

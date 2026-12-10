# ChargePeek

A tiny macOS menu bar app that shows the battery level of your wireless mouse and keyboard. It's built for Logitech gear and works without G HUB or Logi Options+.

```
🖱 89%   ⌨ 20%⚡
```

## Why

I use a Logitech G502 X Plus on a LIGHTSPEED receiver and an MX Keys over Bluetooth. I wanted to know when either one needed charging. That turned out to be harder than it should be.

macOS only shows battery levels for some Bluetooth devices. Anything on a Logitech receiver is invisible to it, and it didn't show my MX Keys either.

Logitech's answer is to install G HUB or Logi Options+. Both are big apps that run background services and ask for broad permissions. I didn't want all of that just to see a number.

The options I looked at:

- **G HUB / Logi Options+.** They work, but they're heavy for this job.
- **Solaar.** Great tool, but it's Linux only.
- **The macOS battery widget.** Bluetooth only, and it didn't list my keyboard.
- **A one-off script.** Fine for a quick check, but I wanted it in the menu bar.

So I built a small utility. It's three Swift files and uses only frameworks that ship with macOS. There are no drivers, daemons, accounts or auto-updaters.

## What it does

- Shows each device's battery level in the menu bar, with a ⚡ when it's charging.
- Lists more detail in the menu: percentage, charging state and whether it's plugged in.
- Dims a device that stopped answering (usually because it's asleep) and shows when it was last seen.
- Refreshes every 5 minutes, a few seconds after your Mac wakes, and whenever you hit **Refresh Now** (⌘R).
- Can start at login from its menu.

## Permissions

| Permission | Needed for | Required? |
|---|---|---|
| None | Logitech devices on a receiver or USB cable | |
| Bluetooth | Battery level of Bluetooth LE devices | Asked on first launch |
| Input Monitoring | Exact level and charging state for Logitech Bluetooth devices | Optional, never asked unless you choose it |

Input Monitoring deserves an explanation. On a Logitech receiver, the battery data travels on its own channel, so reading it needs no permission at all. Over Bluetooth, macOS bundles that channel with your keystrokes, and the only way in is Input Monitoring. Logitech's own apps have the same limit and ask for it too.

ChargePeek never reads keystrokes. Without Input Monitoring it falls back to the standard Bluetooth battery level, which is shown as "about" in the menu. If you want the exact reading, pick **Get Exact Keyboard Battery…** from the menu and macOS will ask you. You can turn it off again anytime in System Settings › Privacy & Security.

## Devices

Tested:

- G502 X Plus on a LIGHTSPEED receiver
- MX Keys over Bluetooth LE

Should work (untested, reports welcome):

- Logitech mice and keyboards on LIGHTSPEED, Unifying or Bolt receivers
- Logitech G devices on a USB cable
- Logitech devices over classic Bluetooth (needs Input Monitoring)
- Non-Logitech Bluetooth LE keyboards and mice that report battery the standard way

Won't work:

- Most Logitech wireless headsets, which report battery differently
- Very old Unifying devices that predate HID++ 2.0 (roughly pre-2013)

A heads-up on the MX Keys: it reports battery in coarse steps (5%, 20% and so on), over Bluetooth and Logitech's own protocol alike. So "20%" really means "somewhere around 20%". There's no more precise number to get.

## Install

ChargePeek needs macOS 13 or later. It runs on Apple Silicon and Intel Macs.

**Download.** Grab `ChargePeek-<version>.zip` from [Releases](https://github.com/warpgatelabs/chargepeek/releases), unzip it and drag ChargePeek to your Applications folder. It's signed and notarized by Apple, so it opens without warnings. Look for the mouse and keyboard icons in your menu bar.

**Build from source.** You'll need the Xcode command line tools (`xcode-select --install`).

```sh
git clone https://github.com/warpgatelabs/chargepeek.git
cd chargepeek
./build.sh install
```

That builds a universal app, copies it to `~/Applications` and launches it.

**Signing.** `build.sh` signs with your Apple Development certificate if you have one, and ad-hoc otherwise. With ad-hoc signing, macOS forgets ChargePeek's permissions every time you rebuild, so you'll get the Bluetooth prompt again. To use a specific certificate:

```sh
CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./build.sh install
```

## Troubleshooting

**A device is missing or dimmed.** It's probably asleep. Move the mouse or press a key, then hit Refresh Now.

**Check what the devices report.** ChargePeek logs the raw values it reads:

```sh
/usr/bin/log show --last 10m --predicate 'subsystem == "com.warp-gate.chargepeek"' --style compact
```

(Use the full path. In zsh, plain `log` is a built-in command.)

**Test receivers from the terminal.** This prints what's on your Logitech receivers and USB cables, with no permission prompts:

```sh
build/ChargePeek.app/Contents/MacOS/ChargePeek --list
```

## Releasing

Bump `CFBundleShortVersionString` in `Info.plist`, merge to `master`, then:

```sh
RELEASE_NOTES=notes.md ./release.sh --publish
```

That signs with the Developer ID, notarizes, tags `v<version>` and creates the GitHub release with the zip and its SHA-256. Run `./release.sh` without `--publish` to only build `dist/ChargePeek-<version>.zip`. See the top of `release.sh` for the signing and notarization settings.

## How it works

Logitech devices speak a protocol called HID++ 2.0. ChargePeek opens the vendor HID interface of each Logitech receiver or device through IOKit, pings each slot, and asks for:

- `0x0005` Device Name and Type, for the label and icon
- `0x1004` Unified Battery (newer devices), `0x1001` Battery Voltage (many G devices) or `0x1000` Battery Status (older devices)

For Bluetooth LE devices it also reads the standard GATT Battery Service (`0x180F`) through CoreBluetooth. When both sources describe the same device, HID++ wins.

Devices that only report voltage get an estimate from a typical Li-ion discharge curve, shown as "about" in the menu.

## Not affiliated with Logitech

ChargePeek is an independent project. Logitech, LIGHTSPEED, G HUB, Logi Options+, MX Keys and G502 are trademarks of Logitech. They're named here only to say what ChargePeek works with.

## License

Copyright © 2026 Warpgate LLC

ChargePeek is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version. See [LICENSE](LICENSE).

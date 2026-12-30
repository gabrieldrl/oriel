# Oriel

Oriel streams your Mac to your iPhone or iPad, so you can see and control it from anywhere.

![A Mac's desktop, streaming to an iPad with Oriel](design/screenshots/oriel-hero.jpg)

## Features

- Stream your whole desktop, or just one app
- Switch between your Mac's desktops, or add extra displays
- Retina resolution, up to 120 fps
- Hear your Mac's sound on your device
- Control it with touch, a trackpad or a keyboard, with a shared clipboard
- Connect over Wi‑Fi, a USB cable, or your own VPN such as Tailscale
- Turn your Mac's screen off while you use it
- Keep your Mac awake while you're away
- See its CPU, memory, power, battery, network and disk, in the app or in widgets
- No account, no server, no subscription

## Screenshots

| | |
|---|---|
| ![Your Macs](design/screenshots/oriel-home.jpg) | ![Desktops and displays](design/screenshots/oriel-displays.jpg) |
| ![Streaming a single app](design/screenshots/oriel-apps.jpg) | ![Your Mac's stats](design/screenshots/oriel-stats.jpg) |

## Install

You need to build and sign Oriel yourself. You'll need:

- A Mac with Apple silicon, on macOS 27 or later
- An iPhone or iPad, on iOS 27 or later
- Xcode 27.1 or later, signed in with your Apple Account

**1. Get the code**

```
git clone https://github.com/gabrieldrl/oriel.git
cd oriel
```

**2. iPhone and iPad app**

Open `iOSClient/Sill.xcodeproj`. In Signing & Capabilities, for both the `Sill` and `OrielWidgets`
targets, pick your team and change the bundle ID to your own (the widgets' must be the app's
followed by `.widgets`). Then run it on your device.

**3. Mac app**

Put your Team ID in `team` in `Sources/SillAwakeXPC/SillAwakeXPC.swift`. Oriel needs it to keep your
Mac awake. Then build, sign and install:

```
Scripts/make-app.sh --install --open
```

**4. Pair them**

Choose Pair iPhone or iPad… in Oriel's menu on your Mac, and scan the code with your device.

There's also a ready-made `Oriel.dmg` for the Mac in
[Releases](https://github.com/gabrieldrl/oriel/releases/latest), but it isn't notarized and can't
keep your Mac awake. The first time you open it, allow it in System Settings › Privacy & Security.

[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) has everything else.

## Credits

Oriel is built on [Sill](https://github.com/Saffsanity/sill) by Noah Saffer. It isn't affiliated
with or endorsed by the Sill project.

## License

[Apache License 2.0](LICENSE). Copyright 2026 Noah Saffer; modifications copyright 2026 Gabriel Lam.

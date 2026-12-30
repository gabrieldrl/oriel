# The Mac's stats as widgets

Gabriel, 2026-12-18: "can we develop a widget or a widget set for Oriel? The widgets will be 1x1 or
2x1, and they will display either a single stat in a graph, exactly the same UX as we use on the stats
dashboard … or have on a 1x1 1 stat, and then on a 2x1 up to 4 stats … completely customizable via the
native iOS widget settings."

## What it does

- **Mac Graph** (small, medium): one reading over time, as a card of the stats screen draws it
  (MetricChart, shared): CPU, memory, power, network (download and upload) or battery, over 5 or 30
  minutes. Medium has the axes and the reading's line ("21 GB of 48 GB"); small the value and the
  line alone.
- **Mac Stats** (small, medium): readings now. Small shows one (a ring with the value in it where the
  reading has a whole, else the value large); medium up to four, two by two (one row for two or
  fewer). Readings: CPU, memory, power, battery, network, disk (used, with what is free).
- Set in iOS's own widget settings (Edit Widget): the Mac (any saved Mac, the one used last by
  default) and the readings; the Stats widget's second to fourth readings show only for medium.
- The last line: the Mac's name and the time of its readings; a lock or a warning beside the name
  when the last fetch failed; older than 20 minutes, the widget dims. A tap opens that Mac's stats
  in the app (`oriel://stats?mac=…`), full screen from the home screen, the sheet over a stream.

## How

1. **The widget fetches by itself** (`iOSClient/Widgets/WidgetProvider.swift`, MacGlance): each reload
   dials the Mac's saved addresses in the dial's order (RemoteDialPolicy.order: a shared subnet,
   then the VPN's) on `oriel-stats/1`, as the stats screen does, with MacStatsLink, and keeps the
   first report: it carries the last 30 minutes. A widget has no Bonjour browser, so a Mac nearby is
   reached at its LAN address. WidgetKit allows a few dozen reloads a day: 15 minutes after a fetch,
   5 after a failure (MacWidgetPolicy). Widgets of one Mac reloading together share a fetch (an actor,
   and a snapshot younger than a minute serves). The last snapshot of each Mac is kept in the
   extension's caches and shown when a fetch fails.
2. **A glance, not a watcher** (additive wire): `MacStatsRequest.glance` true. The Mac sends the
   history as to anyone, logs "Stats: ‹device› glanced", and counts it as no one watching: no disk scan
   (MacStatsPolicy.diskScanDue's `watched`), no daemon registration or powermetrics. So a Mac whose
   power comes from the daemon (a desktop) shows power in a widget only for the minutes a device
   watched its stats screen; a laptop's comes from its battery and is always there.
3. **What the app shares** (WidgetShare): the saved Macs' JSON in a Keychain item (service
   `com.gabrieldrl.sill.widgets`, AfterFirstUnlockThisDeviceOnly), written when the list loads or
   changes (StreamClient.init, storeSavedMacs), and the widgets reloaded then. Both targets list one
   access group, `‹team›.com.gabrieldrl.sill` (Sill.entitlements, Widgets.entitlements): the app's own,
   so this device's key (DeviceIdentity, made before the widgets) is readable by the widget where it
   was, with no migration. No App Group: a personal team may not have one.
4. **Locked**: the device key stays WhenUnlockedThisDeviceOnly (a decision of the remote-access plan,
   not changed here). A reload while the device is locked cannot sign the handshake: the widget keeps
   its last snapshot, says so with a lock, and tries again in 5 minutes.
5. **The Mac choice is options, not an AppEntity** (MacOptions): an EntityQuery built with the iOS 27.2
   SDK references `EntityQuery.displayRepresentations(for:)`, which iOS 27.0 lacks, and the extension
   then fails to load (dyld, symbol missing). The deployment target is 27.0.
6. Shared with the app, moved out to be compiled into both: `Palette.swift` (Color(hex:), Palette),
   `DeviceTLS.swift` (from StreamClient+Home), `RemoteDialPolicy.localIPv4Networks` (from
   StreamClient+Remote), `MacStatsStyle.swift` (the readings' colours, the disk kinds' colours,
   MetricChart). Pure: `MacWidgetPolicy.swift` (`Tests/checks/mac-stats`).

## Results

- `Tests/checks/mac-stats`: 127 checks (20 for the widgets and the glance), and its mutants (13 new).
- iOS 27.0 simulator against `SillHost --synthetic --pairing --remote=47455` on loopback: paired with
  `-SillPairURL`, the Oriel icon turned into a medium widget (Mac Graph, CPU): the host logged
  "Stats: iPhone 18 Pro (iPhone19,2 simulator) glanced from away", and the widget drew the host's CPU
  history and its value, the Mac's name and the time.
- Not reached in the simulator: Edit Widget. The iOS 27.0 beta runtime's configuration service failed
  ("Unable to find widget configuration request on extension item", in WorkflowUI, before Oriel's
  extension was asked), and the widget gallery listed no Oriel widgets after the first failed load.

## Untested, on a device

- Edit Widget: the Mac's list, the readings, the medium-only readings of Mac Stats.
- The gallery's previews; small Mac Graph; small and medium Mac Stats.
- A fetch over Wi‑Fi at the LAN address (local network privacy for an extension), and over Tailscale.
- A reload while locked (the lock), the 15-minute rhythm, the dimming after 20 minutes.
- A tap opening the Mac's stats from the home screen and over a stream.

# The Mac's stats on the device

Gabriel, 2026-12-17: "once we have connected, clicking on the mac name will bring up this view, but
also clicking a stats icon from the home screen before we have connected we can also access this
screen, and if we access it without first connecting to the screen of the mac it will be full view
and not a liquid glass modal. it will display stats about the mac such as battery left, cpu, memory,
disk usage, network usage, power draw (all over time in a couple of graphs)." Then: "oriel should
request admin rights via its daemon if needed."

## What it does

- **One screen of the Mac's stats, a card a reading** (Gabriel, 2026-12-17): CPU, memory and power
  each its value now over its own graph, the last 5 minutes or the last 30 (one switch for the
  three); the battery a square card (a ring, charging and time left) beside a square network card
  (down and up now); the disk a bar split by kind as System Settings › General › Storage shows it,
  each kind's size, and what it reads and writes now, no graph.
- **The graphs glide**: they scroll continuously, one sample (2 s) behind the Mac, so each new
  sample is drawn past the right edge before the edge reaches it (`MacStatsDisplay.scrollEnd`); the
  numbers roll to each new value.
- **The disk's kinds** (`MacDiskUsage`): Applications and Developer always; with Full Disk Access
  (optional, a row in Settings › Permissions; the device says how to allow it), Documents, Photos,
  Music & Movies and iCloud Drive too. macOS is the System volume (`diskutil apfs list`), System Data
  the rest of what is used. A scan walks every file of those folders at background priority, only
  while a device watches, every 30 minutes, and at once after a grant (`MacStatsPolicy.diskScanDue`).
- **From the stream**: a tap on the Mac's name over the picture (the iPad's, the iPhone's top bar)
  opens it as a sheet, Liquid Glass at its half height, the stream still under it.
- **From the home screen, before connecting**: a stats button on each card (and Stats in its menus)
  opens it full screen, with Done. Nothing is streamed and the Mac sees no session: its sound stays
  on its speakers, its screen stays on, its menu bar doesn't say a device is connected.
- **The history is the Mac's**: Oriel samples every 2 s while it runs and keeps the last 30 minutes,
  so the graphs are full the moment the screen opens, then move live.

## How

1. **Its own link, `oriel-stats/1`.** A third ALPN beside `oriel/1` and `oriel-pair/1`
   (`RemoteTLS.statsALPN`; `serverALPNs` keeps the first two, the floor). Trusted as a session is
   (DoorPolicy: at home a paired key, or any key while Require pairing is off; away a paired key with
   Remote Access on, else goodbye `remoteOff`), at both doors, but never a session: it reaches
   `MacStatsService`, never `serve`, the device gate, the catalog or a feature that follows sessions.
   Judged again every 2 s from the snapshot as it is then, so Remove, Require pairing or Remote Access
   off ends it within one sample. At most 16 links at once; the 17th gets goodbye `busy`.
2. **The wire (additive).** Kind 57 `macStats`, only on that link. Device → host: one `MacStatsRequest`
   (`{"v":1}`) within the admission deadline, else closed. Host → device: `MacStatsReport`, first with
   the whole history, then every 2 s with the new sample; each carries the Mac's totals and its now:
   `every`, `memTotal`, `diskTotal`, `diskFree`, `battery` (present), `onPower`, `minutesLeft`,
   `power` ("mac": the whole Mac, from its battery's telemetry; "chip": CPU, GPU and Neural Engine, from
   powermetrics through the daemon; absent: none), `powerProblem` ("approval", "unavailable") and
   `samples`. A sample: `t`, `cpu` (0…1), `mem` (bytes used, as Activity Monitor counts it), `in`/`out`
   (bytes/s), `read`/`write` (disk bytes/s), `batt` (0…1), `charging`, `watts`. Every field optional.
   `WindowList.stats` 1 says a host serves it, so a device connected to an older Oriel says "Update
   Oriel on ‹Mac›" without dialling.
3. **The Mac** (`Sources/SillHost/MacStats/`): `MacStatsPolicy`, pure (`Tests/checks/mac-stats`): the
   rates from counters (a counter that went back is a reset: no rate), CPU from ticks, memory used,
   the history's trim, the battery's minutes, which power source, when to ask the daemon.
   `MacStatsSampler`: the readings (host_statistics CPU ticks, host_statistics64 VM, sysctl
   NET_RT_IFLIST2's 64-bit counters for Ethernet-type interfaces (Wi-Fi, Ethernet, AWDL; not loopback
   or tunnels, which would count a VPN's traffic twice), IOBlockStorageDriver statistics, the root
   volume's capacity each minute, IOPS, AppleSmartBattery's PowerTelemetryData `SystemLoad` in mW).
   `MacStatsService`: the 2 s timer on its own queue, the history, the links.
4. **Root, through the daemon.** A Mac whose battery reports `SystemLoad` (every Apple silicon laptop)
   needs no root. One without it (a Mac mini, Studio, Pro, iMac) asks SillAwake, Oriel's launch daemon
   (docs/extended-use-plan.md), for `power`: `powermetrics -n 1 -i 250 --samplers cpu_power`, its
   `combined_power`. Registered the first time a device watches such a Mac and the daemon isn't yet;
   macOS asks in Login Items, and the device says so. Asked each sample while a device watches, every
   30 s otherwise. Never in a synthetic host or the CLI (no daemon in their bundle).
5. **The device** (`iOSClient/MacStats/`): `MacStatsLink` dials like MacProbe and the home dial (the
   nearby row first, then the saved addresses in the dial's order; the Mac's pin, this device's
   certificate), sends the request, reads reports, and dials again 5 s after it drops while the screen
   shows. `MacStatsModel` keeps what it heard. `MacStatsScreen` shows it (Swift Charts); `MacStatsDisplay`
   (pure, `Tests/checks/mac-stats`) words and windows it.
6. **A demo for its look** (DEBUG): `-SillStatsDemo full|sheet` with `-SillStatsCase laptop|desktop|
   approval|offline|older` shows the screen on a made-up Mac, 30 minutes of history and a sample every
   2 s, in a simulator with no Mac (ContentView's MacStatsDemo, MacStatsModel.demo).

## Open questions, with the defaults taken

1. History: 30 minutes at 2 s (900 samples, about 90 KB once, as the screen opens). Longer is a
   change of `MacStatsPolicy.keep` and the picker.
2. Power on a desktop is the chip's, not the whole Mac's (no root-free reading has that), labelled so.
   On a laptop, the whole Mac's draw, charging included or not: `SystemLoad` is what the Mac uses, not
   what the adapter gives it.
3. Disk: space by kind, and activity now (read/write), no graph: space hardly moves in 30 minutes.
   Without Full Disk Access the guarded folders are never read (macOS would ask, folder by folder,
   mid-scan): their bytes are in System Data. Each file counts once, as the first kind that holds it
   (iCloud Drive before Documents, so Desktop & Documents in iCloud count as iCloud Drive). Sizes
   are allocated bytes: clones count in full, so a kind is cut to what is left of the used space.
4. The iPhone held sideways has no name to tap (its column has no name): Stats from the home card only.
5. Sampling runs whenever Oriel does, so the history is there; it costs a few system calls every 2 s.

## Results

- `Tests/checks/mac-stats`: 107 checks pass (the wire, the policy's readings, the disk scan's rules,
  the display's words, the disk bar and the gliding edge), with a mutant for each rule.
- The screen in the iPhone 18 Pro simulator through the demo, full screen and as the sheet.

## Untested on a device

- The whole link against Oriel.app: a home card's stats, the name's sheet, the log's "Stats:" lines.
- A disk scan on a real Mac, with and without Full Disk Access (its time, the log's "measured the
  disk" line, the kinds against System Settings' own), and the grant read at once.
- Power through the daemon on a desktop Mac.

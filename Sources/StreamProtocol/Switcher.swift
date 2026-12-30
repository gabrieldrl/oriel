import Foundation

/// What the host streams. The client decides; the host only ever streams one source.
public enum StreamSource: Codable, Hashable {
    case none
    case window(UInt32)   // CGWindowID, stable for the life of the window
    case desktop          // the Mac's main display
    /// One of the Mac's extended displays (Displays.swift), by its `ExtendedDisplay.id`. A device sends
    /// it only to a host whose window list says `displays` 1 or more; a host never sends it: its
    /// window list says `desktop` with `showing`, which an older device reads as the Desktop.
    case display(UInt32)
}

/// One on-screen Mac window, as the client sees it. WindowList order is stable: first seen first.
public struct WindowInfo: Codable, Hashable, Identifiable {
    public var id: UInt32
    public var title: String
    public var appName: String
    public var bundleID: String
    public var width: Int      // points
    public var height: Int

    public init(id: UInt32, title: String, appName: String, bundleID: String, width: Int, height: Int) {
        self.id = id; self.title = title; self.appName = appName; self.bundleID = bundleID
        self.width = width; self.height = height
    }
}

/// An installed app, for the drawer's "All apps" section.
public struct AppInfo: Codable, Hashable, Identifiable {
    public var id: String { bundleID }
    public var name: String
    public var bundleID: String

    public init(name: String, bundleID: String) { self.name = name; self.bundleID = bundleID }
}

public struct WindowList: Codable {
    public var macName: String
    public var windows: [WindowInfo]
    public var active: StreamSource
    /// Random, picked once per launch of the host and the same in every list to every device: two
    /// connections whose lists carry the same one reach the same running host. A name cannot tell
    /// that (two Macs can share one, and mDNS renames neither when they share no link), and a
    /// device moving its session from AWDL to the network must not land on another Mac. Optional:
    /// nil from a host older than 2026-09-24, and an older device ignores the key.
    public var launchID: String?
    /// The host's version: Sill.app's CFBundleShortVersionString ("0.4.0"); nil from SillHost (no
    /// bundle) and from hosts before 2026-09-25. For later devices: which Mac to update, and to what
    /// (docs/update-notice-plan.md §14).
    public var hostVersion: String?
    /// The host's SillProtocol.current; nil from hosts before 2026-09-25, which speak 1. The JSON key
    /// is "protocol".
    public var `protocol`: Int?
    /// Which trackpad gestures this host takes (kind 28, Gesture.swift): 1 is the six of
    /// `TrackpadGesture.names`, each turned into the Mac's own shortcut. Nil from every host before
    /// 2026-09-27, to which a device sends no kind 28. A later generation of gestures says 2 and
    /// goes only to a host that says so.
    public var gestures: Int?
    /// What this host takes and sends of the clipboard (kind 32, Clipboard.swift): 1 is text
    /// (`ClipboardPolicy.generation`). Nil from every host before 2026-10-14, and from one whose Share
    /// clipboard with devices is off: a device sends no kind 32 to either. A later generation
    /// (images) says 2, and a device sends images only to a host that says so. An Int, as `gestures`:
    /// pull request #66's `Bool` (never released) does not decode here and becomes an Int as it
    /// rebases.
    public var clipboard: Int?
    /// Whether this host sends its sound (kinds 47 and 48, Sound.swift): 1 is AAC-ELD stereo
    /// (`SoundControl.generation`). Nil from every host before 2026-10-22, to which a device sends no
    /// kind 48.
    public var sound: Int?
    /// Whether this host makes extended displays for its devices (kinds 49 to 51, Displays.swift): 1 is
    /// `DisplayControl.generation`. Nil from every host before 2026-10-22 and from one that cannot make
    /// them (no AppKit loop, the private API missing): a device sends it no kind 50 and no
    /// `StreamSource.display`.
    public var displays: Int?
    /// While `active` is `desktop`: the extended display streaming (its `ExtendedDisplay.id`), nil for
    /// the Mac's own. The JSON key is "showing".
    public var showing: UInt32?
    /// Whether this host can turn its screen off and its own input away while a device works it (kind
    /// 52, Curtain.swift): 1 is `CurtainControl.generation`. Nil from a host without it: a device sends
    /// it no kind 52.
    public var curtain: Int?
    /// Whether this host lists its desktops and switches them (kinds 53 to 55, Desktops.swift): 1 is
    /// `DesktopControl.generation`. Nil from a host without them: a device sends it no kind 54.
    public var desktops: Int?
    /// Whether this host keeps itself awake for Extended Use (kind 56, KeepAwake.swift): 1 is
    /// `KeepAwake.generation`. Nil from a host without it: a device sends it no kind 56.
    public var keepAwake: Int?
    /// Whether this host serves its stats on an `oriel-stats/1` link (kind 57, MacStats.swift): 1 is
    /// `MacStatsReport.generation`. Nil from a host without them: a connected device says "Update Oriel".
    public var stats: Int?

    public init(macName: String, windows: [WindowInfo], active: StreamSource, launchID: String? = nil,
                hostVersion: String? = nil, protocol: Int? = nil, gestures: Int? = nil, clipboard: Int? = nil,
                sound: Int? = nil, displays: Int? = nil, showing: UInt32? = nil, curtain: Int? = nil,
                desktops: Int? = nil, keepAwake: Int? = nil, stats: Int? = nil) {
        self.macName = macName; self.windows = windows; self.active = active; self.launchID = launchID
        self.hostVersion = hostVersion; self.protocol = `protocol`; self.gestures = gestures
        self.clipboard = clipboard; self.sound = sound; self.displays = displays; self.showing = showing
        self.curtain = curtain; self.desktops = desktops; self.keepAwake = keepAwake
        self.stats = stats
    }

    /// What streams, as a device of this generation reads it: `display` for an extended display.
    public var source: StreamSource {
        if active == .desktop, let showing { return .display(showing) }
        return active
    }
}

public struct LaunchApp: Codable {
    public var bundleID: String
    public init(bundleID: String) { self.bundleID = bundleID }
}

/// Client → host: what the bar's long-press menu asks of a window, the three traffic lights.
public struct WindowCommand: Codable {
    public enum Action: String, Codable { case close, minimize, fullScreen }
    public var id: UInt32
    public var action: Action
    public init(id: UInt32, action: Action) { self.id = id; self.action = action }
}

/// JSON payloads. Everything here is small and infrequent; frames never go through JSON.
public enum Wire {
    public static func encode<T: Encodable>(_ value: T) -> Data {
        (try? JSONEncoder().encode(value)) ?? Data()
    }
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        try? JSONDecoder().decode(type, from: data)
    }
}

/// Binary image payloads: a key, then the image bytes.
public enum ImageBlob {
    /// windowID(4, BE) + JPEG
    public static func encodeThumbnail(windowID: UInt32, jpeg: Data) -> Data {
        var d = Data(capacity: 4 + jpeg.count)
        d.appendBigEndian(windowID)
        d.append(jpeg)
        return d
    }
    public static func decodeThumbnail(_ d: Data) -> (windowID: UInt32, jpeg: Data)? {
        guard d.count > 4 else { return nil }
        return (d.readBigEndian(UInt32.self, at: 0), d.subdata(in: (d.startIndex + 4)..<d.endIndex))
    }

    /// bundleIDLength(2, BE) + bundleID UTF-8 + PNG
    public static func encodeIcon(bundleID: String, png: Data) -> Data {
        let id = Data(bundleID.utf8)
        var d = Data(capacity: 2 + id.count + png.count)
        d.appendBigEndian(UInt16(id.count))
        d.append(id)
        d.append(png)
        return d
    }
    public static func decodeIcon(_ d: Data) -> (bundleID: String, png: Data)? {
        guard d.count > 2 else { return nil }
        let len = Int(d.readBigEndian(UInt16.self, at: 0))
        guard d.count > 2 + len else { return nil }
        let idStart = d.startIndex + 2
        guard let id = String(data: d.subdata(in: idStart..<(idStart + len)), encoding: .utf8) else { return nil }
        return (id, d.subdata(in: (idStart + len)..<d.endIndex))
    }
}

import Foundation
import Security
import WidgetKit

/// What the app hands its widgets (docs/mac-widgets-plan.md): the saved Macs (SavedMacs' JSON), in a
/// Keychain item both share through their access group `‹team›.com.gabrieldrl.sill` (each target's
/// entitlements), readable after the first unlock so a widget refreshes while the device is locked.
/// No App Group: a personal team may not have one. This device's key stays where it was, readable
/// only while unlocked (DeviceIdentity); a widget that refreshes while locked shows what it had.
enum WidgetShare {
    static let service = "com.gabrieldrl.sill.widgets"
    static let account = "savedMacs"
    /// The widgets' kinds (WidgetKit's reload names).
    static let graphKind = "MacGraph"
    static let statsKind = "MacStats"

    /// The app, when its saved Macs are loaded or change: written only when they differ, and the
    /// widgets reloaded then.
    static func publish(_ text: String) {
        guard read() != text else { return }
        let data = Data(text.utf8)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: account]
        let update: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, nil)
        }
        #if DEBUG
        if status != errSecSuccess { print("widgets: the saved Macs weren’t shared (\(status))") }
        #endif
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// The saved Macs' JSON as the app last shared it; nil before it ever has.
    static func read() -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: account,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// A widget's tap: the app opens that Mac's stats (StreamClient.handleOpenURL).
    static func statsURL(_ macID: String) -> URL {
        URL(string: "oriel://stats?mac=\(macID)")!
    }

    /// The Mac ID of a widget's tap, nil for any other link.
    static func statsMac(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == "oriel", url.host?.lowercased() == "stats",
              let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "mac" })?.value,
              !id.isEmpty else { return nil }
        return id
    }
}

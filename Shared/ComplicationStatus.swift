import Foundation

/// The entire payload shared with the complication. No thread content or machine identifiers.
struct ComplicationStatus: Codable, Equatable {
    static let kind = "WristThreadsInbox"

    let needsYou: Int
    let working: Int
    let updatedAt: Date

    var expiresAt: Date { updatedAt.addingTimeInterval(15 * 60) }

    func isFresh(at date: Date) -> Bool {
        updatedAt <= date && date < expiresAt
    }

    // The Watch polls every six seconds. Refresh immediately for changed counts,
    // but only advance the displayed time once a minute for an unchanged inbox.
    func shouldReplace(_ previous: Self?) -> Bool {
        guard let previous else { return true }
        return needsYou != previous.needsYou || working != previous.working
            || updatedAt < previous.updatedAt || updatedAt.timeIntervalSince(previous.updatedAt) >= 60
    }
}

#if os(watchOS)
import Security

enum ComplicationCache {
    // Only the status group is shared with the extension. Let Keychain resolve
    // the signed access groups for lookups, including after App Store re-signing.
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "WristThreadsInbox",
        kSecAttrAccount as String: "inbox-status-v1"
    ]

    static func read() -> ComplicationStatus? {
        var request = query
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(ComplicationStatus.self, from: data)
    }

    static func update(_ status: ComplicationStatus?) -> Bool {
        var request = query
        guard let status else { return SecItemDelete(request as CFDictionary) == errSecSuccess }
        guard status.shouldReplace(read()), let data = try? JSONEncoder().encode(status) else { return false }
        let attributes = [kSecValueData as String: data]
        let result = SecItemUpdate(request as CFDictionary, attributes as CFDictionary)
        guard result == errSecItemNotFound else { return result == errSecSuccess }
        request[kSecValueData as String] = data
        request[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        // A wildcard development profile can use a different prefix from the
        // explicit distribution profiles. Never fall back to the pairing group.
        for key in ["WristThreadsComplicationGroup", "WristThreadsDevelopmentGroup"] {
            guard let group = Bundle.main.object(forInfoDictionaryKey: key) as? String,
                  !group.isEmpty, !group.hasPrefix("."), !group.contains("$(") else { continue }
            request[kSecAttrAccessGroup as String] = group
            let status = SecItemAdd(request as CFDictionary, nil)
            if status != errSecMissingEntitlement { return status == errSecSuccess }
        }
        return false
    }
}
#endif

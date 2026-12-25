import Foundation
import LocalAuthentication
import Security

/// A saved login as the AutoFill extension gets it.
public struct AutoFillLogin: Codable, Sendable, Hashable, Identifiable {
    public var id, origin, username, password: String

    public init(id: String, origin: String, username: String, password: String) { (self.id, self.origin, self.username, self.password) = (id, origin, username, password) }

    public var host: String { URLComponents(string: origin)?.host?.lowercased() ?? "" }
    /// The site as people read it.
    public var site: String { origin.hasPrefix("https://") ? String(origin.dropFirst(8)) : origin }

    /// Those that belong to what asks, and the rest. `asking` are hosts or whole addresses, as iOS gives them. A login of the site around
    /// another one, or of a part of it, counts too: this only sorts the list, and you still pick.
    public static func sorted(_ all: [AutoFillLogin], for asking: [String]) -> (here: [AutoFillLogin], others: [AutoFillLogin]) {
        let hosts = asking.compactMap { a in URLComponents(string: a.contains("://") ? a : "https://" + a)?.host?.lowercased() }
        func belongs(_ l: AutoFillLogin) -> Bool {
            let own = l.host
            return !own.isEmpty && hosts.contains { h in
                h == own || own.contains(".") && h.hasSuffix("." + own) || h.contains(".") && own.hasSuffix("." + h)
            }
        }
        return (all.filter(belongs), all.filter { !belongs($0) })
    }
}

/// The logins that Valerie leaves for its AutoFill extension: a copy, there only while the extension is turned on. It has a keychain group of
/// its own, the only one that the extension can read, so the app's keys and its own list of logins stay out of reach. Each reading takes
/// Face ID, Touch ID or the passcode, which the Keychain itself asks for. Only the app writes.
public enum AutoFillBox {
    public enum Trouble: Error, Equatable { case nothingYet, canceled, failed(OSStatus) }

    /// With the team's prefix, from Info.plist.
    private static var group: String? { Bundle.main.object(forInfoDictionaryKey: "ValerieAutoFillGroup") as? String }

    private static func item(_ group: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "Valerie AutoFill", kSecAttrAccount: "logins", kSecAttrAccessGroup: group,
         kSecUseDataProtectionKeychain: true, kSecAttrSynchronizable: false]
    }

    /// Puts these there instead of what was. An item behind Face ID can be replaced without a face, but not changed.
    public static func replace(with logins: [AutoFillLogin]) throws(Trouble) {
        guard let group, let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .userPresence, nil),
              let data = try? JSONEncoder().encode(logins) else { throw .failed(errSecParam) }
        try erase()
        let status = SecItemAdd(item(group).merging([kSecValueData: data, kSecAttrAccessControl: access]) { $1 } as CFDictionary, nil)
        guard status == errSecSuccess else { throw .failed(status) }
    }

    public static func erase() throws(Trouble) {
        guard let group else { throw .failed(errSecParam) }
        let status = SecItemDelete(item(group) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw .failed(status) }
    }

    /// Asks for a face, a finger or the passcode, and waits for it: not on the main thread.
    public static func read(_ why: String) throws(Trouble) -> [AutoFillLogin] {
        guard let group else { throw .failed(errSecParam) }
        let context = LAContext()
        context.localizedReason = why
        var out: CFTypeRef?
        let query = item(group).merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne, kSecUseAuthenticationContext: context]) { $1 }
        switch SecItemCopyMatching(query as CFDictionary, &out) {
        case errSecSuccess: break
        case errSecItemNotFound: throw .nothingYet
        case errSecUserCanceled: throw .canceled
        case let status: throw .failed(status)
        }
        guard let data = out as? Data, let all = try? JSONDecoder().decode([AutoFillLogin].self, from: data) else { throw .failed(errSecDecode) }
        return all
    }
}

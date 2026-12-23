import Foundation
import Security

/// A page that the share sheet hands over.
public struct SharedLink: Codable, Sendable, Equatable {
    public var id = UUID().uuidString
    public var url, title: String
    /// For the reading list, and not to open.
    public var later: Bool
    public var at = Date().timeIntervalSince1970

    public init(url: String, title: String, later: Bool) { (self.url, self.title, self.later) = (url, title, later) }

    static func decoded(_ items: [Data]) -> [SharedLink] { items.compactMap { try? JSONDecoder().decode(SharedLink.self, from: $0) }.sorted { $0.at < $1.at } }
}

/// The share sheet leaves pages here and Valerie takes them. It's a keychain group of the two and not an app group, because every profile of the
/// team allows those already. The share sheet's own group is this one only, so it can't read the app's keys. Each page is an item of its own.
public enum SharedLinks {
    private static func query(_ more: [CFString: Any] = [:]) -> CFDictionary {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "Valerie shared page", kSecUseDataProtectionKeychain: true].merging(more) { $1 } as CFDictionary
    }

    /// Without a group in the query, it goes to the first one that the caller has: in the share sheet, the shared one.
    public static func leave(_ s: SharedLink) -> Bool {
        guard let data = try? JSONEncoder().encode(s) else { return false }
        return SecItemAdd(query([kSecAttrAccount: s.id, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, kSecValueData: data]), nil) == errSecSuccess
    }

    /// Everything there, the oldest first. Whoever deletes an item has it, so none is taken twice.
    public static func take() -> [SharedLink] {
        var out: CFTypeRef?
        guard SecItemCopyMatching(query([kSecMatchLimit: kSecMatchLimitAll, kSecReturnData: true]), &out) == errSecSuccess else { return [] }
        return SharedLink.decoded(out as? [Data] ?? []).filter { SecItemDelete(query([kSecAttrAccount: $0.id])) == errSecSuccess }
    }
}

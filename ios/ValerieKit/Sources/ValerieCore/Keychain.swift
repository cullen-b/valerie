import Foundation
import Security

/// Generic passwords named as the desktop names them (src/passwords.rs), so the sync key arrives through iCloud Keychain.
public struct Keychain: SecretStore {
    public static let githubService = "Valerie GitHub"
    public static let googleService = "Valerie Google"

    public init() {}

    private func item(_ service: String, _ account: String, synced: Bool) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
         kSecUseDataProtectionKeychain: true, kSecAttrSynchronizable: synced]
    }

    /// What's kept on this device only goes before what came through iCloud.
    public func get(_ service: String, _ account: String) -> String? { read(service, account, synced: false) ?? read(service, account, synced: true) }

    private func read(_ service: String, _ account: String, synced: Bool) -> String? {
        var q = item(service, account, synced: synced), out: CFTypeRef?
        q[kSecReturnData] = true
        q[kSecMatchLimit] = kSecMatchLimitOne
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status != errSecSuccess, status != errSecItemNotFound { Log.line("keychain", "reading \(service) failed (\(status))") }
        return (out as? Data).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Saving for this device only leaves the copy in iCloud alone: your other devices may be using it.
    public func set(_ service: String, _ account: String, _ value: String?, synced: Bool) {
        SecItemDelete(item(service, account, synced: false) as CFDictionary)
        if synced { SecItemDelete(item(service, account, synced: true) as CFDictionary) }
        guard let value else { return }
        let add = item(service, account, synced: synced).merging([kSecAttrLabel: service, kSecAttrAccessible: Self.access(synced: synced), kSecValueData: Data(value.utf8)]) { $1 }
        let status = SecItemAdd(add as CFDictionary, nil)
        if status != errSecSuccess { Log.line("keychain", "saving \(service) failed (\(status))") }
    }

    /// What isn't for iCloud Keychain doesn't leave in a backup either.
    static func access(synced: Bool) -> CFString { synced ? kSecAttrAccessibleAfterFirstUnlock : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly }

    /// The first version let backups take what it had saved for this device only.
    public func keepOutOfBackups(_ service: String, _ account: String) {
        let status = SecItemUpdate(item(service, account, synced: false) as CFDictionary, [kSecAttrAccessible: Self.access(synced: false)] as CFDictionary)
        if status != errSecSuccess, status != errSecItemNotFound { Log.line("keychain", "changing \(service) failed (\(status))") }
    }
}

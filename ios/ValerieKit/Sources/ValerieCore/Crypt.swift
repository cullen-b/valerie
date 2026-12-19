import Clibsodium
import Foundation

public enum CryptError: Error, Equatable { case newerFormat, wrongPassphrase, notValerieFile, cantDecrypt, notEnoughMemory }

/// The sync encryption, byte for byte what src/crypt.rs writes: Argon2id for the key, XChaCha20-Poly1305 for files.
public enum Crypt {
    public typealias Key = [UInt8]
    static let magic = Array("VLR1".utf8)
    static let check = Array("valerie sync key".utf8)
    private static let ready = sodium_init() >= 0

    public struct KeyFile: Codable, Sendable, Equatable {
        public var version: Int
        public var kdf: String
        public var m_kib: Int
        public var t: Int
        public var p: Int
        public var salt: String
        public var check: String
    }

    public static func hex(_ b: some Sequence<UInt8>) -> String { b.map { String(format: "%02x", $0) }.joined() }

    public static func unhex(_ s: String) -> [UInt8]? {
        let c = Array(s.utf8)
        guard c.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        for i in stride(from: 0, to: c.count, by: 2) {
            guard let b = UInt8(String(decoding: c[i..<i + 2], as: UTF8.self), radix: 16) else { return nil }
            out.append(b)
        }
        return out
    }

    /// Swift's system generator is the cryptographic one on Apple systems.
    public static func random(_ n: Int) -> [UInt8] { (0..<n).map { _ in UInt8.random(in: 0...255) } }

    /// Slow on purpose (64 MiB of memory): call it off the main thread.
    static func derive(_ passphrase: String, salt: [UInt8], mKiB: Int, t: Int) throws -> Key {
        precondition(ready)
        guard salt.count == 16 else { throw CryptError.newerFormat }
        let pass = Array(passphrase.trimmingCharacters(in: .whitespacesAndNewlines).utf8CString)
        var key = Key(repeating: 0, count: 32)
        let ok = crypto_pwhash(&key, 32, pass, UInt64(pass.count - 1), salt, UInt64(t), mKiB * 1024, crypto_pwhash_ALG_ARGON2ID13)
        guard ok == 0 else { throw CryptError.notEnoughMemory }
        return key
    }

    public static func newKeyFile(_ passphrase: String) throws -> (KeyFile, Key) {
        let salt = random(16)
        let key = try derive(passphrase, salt: salt, mKiB: 65536, t: 3)
        return (KeyFile(version: 1, kdf: "argon2id", m_kib: 65536, t: 3, p: 1, salt: hex(salt), check: hex(try seal(key, check))), key)
    }

    public static func unlock(_ kf: KeyFile, passphrase: String) throws -> Key {
        guard kf.version == 1, kf.kdf == "argon2id", kf.p == 1, let salt = unhex(kf.salt) else { throw CryptError.newerFormat }
        let key = try derive(passphrase, salt: salt, mKiB: kf.m_kib, t: kf.t)
        guard fits(kf, key) else { throw CryptError.wrongPassphrase }
        return key
    }

    public static func fits(_ kf: KeyFile, _ key: Key) -> Bool {
        guard let c = unhex(kf.check), let v = try? open(key, c) else { return false }
        return v == check
    }

    public static func seal(_ key: Key, _ plain: some Collection<UInt8>) throws -> [UInt8] {
        precondition(ready && key.count == 32)
        let nonce = random(24), message = Array(plain)
        var out = [UInt8](repeating: 0, count: message.count + 16)
        var length: UInt64 = 0
        guard crypto_aead_xchacha20poly1305_ietf_encrypt(&out, &length, message, UInt64(message.count), nil, 0, nil, nonce, key) == 0 else {
            throw CryptError.cantDecrypt
        }
        return magic + nonce + out
    }

    public static func open(_ key: Key, _ data: some Collection<UInt8>) throws -> [UInt8] {
        precondition(ready)
        let d = Array(data)
        guard d.count >= 44, Array(d[0..<4]) == magic, key.count == 32 else { throw CryptError.notValerieFile }
        let nonce = Array(d[4..<28]), sealed = Array(d[28...])
        var out = [UInt8](repeating: 0, count: sealed.count)
        var length: UInt64 = 0
        guard crypto_aead_xchacha20poly1305_ietf_decrypt(&out, &length, nil, sealed, UInt64(sealed.count), nil, 0, nonce, key) == 0 else {
            throw CryptError.cantDecrypt
        }
        return Array(out[0..<Int(length)])
    }
}

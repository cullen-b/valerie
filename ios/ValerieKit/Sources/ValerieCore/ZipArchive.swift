import Compression
import Foundation

/// Unpacks a .zip that a person picked. Nothing in it is trusted: every name, size and checksum is looked at, and what doesn't add up
/// stops it before the first file is written.
public struct ZipArchive {
    public struct Limits: Sendable {
        public var archive = 60 << 20, file = 50 << 20, total = 200 << 20, count = 5000
        public init() {}
    }

    struct Item { var path: String, method: Int, crc: UInt32, packed: Int, size: Int, at: Int }

    private let data: Data
    let items: [Item]

    public init(_ data: Data, limits: Limits = Limits()) throws(ExtensionProblem) {
        // A slice keeps the numbers of what it was cut from.
        let data = data.startIndex == 0 ? data : Data(data)
        guard data.count <= limits.archive else { throw .tooBig }
        self.data = data
        guard let end = Self.end(of: data), let count = data.u16(end + 10), let start = data.u32(end + 16) else { throw .notAZip }
        // Bigger archives have their numbers elsewhere, and parts on several disks went out with floppies.
        guard count != 0xFFFF, start != 0xFFFF_FFFF, data.u16(end + 4) == 0, data.u16(end + 8) == count else { throw .notAZip }
        guard count <= limits.count else { throw .tooBig }
        var items: [Item] = [], seen = Set<String>(), at = start, total = 0
        for _ in 0..<count {
            guard data.u32(at) == 0x0201_4B50, let flags = data.u16(at + 8), let method = data.u16(at + 10), let crc = data.u32(at + 16), let packed = data.u32(at + 20),
                  let size = data.u32(at + 24), let name = data.u16(at + 28), let extra = data.u16(at + 30), let note = data.u16(at + 32),
                  let mode = data.u16(at + 40), let offset = data.u32(at + 42), at + 46 + name <= end else { throw .damaged }
            guard let path = String(data: data[(at + 46)..<(at + 46 + name)], encoding: .utf8) else { throw .unsafe }
            at += 46 + name + extra + note
            let parts = try ExtensionFiles.parts(path.hasSuffix("/") ? String(path.dropLast()) : path)
            // Links could lead out of the folder. A computer's file kinds: 8 is a file, 4 a folder, 0 when it doesn't say.
            guard [0, 4, 8].contains(mode >> 12) else { throw .unsafe }
            if path.hasSuffix("/") || parts[0] == "__MACOSX" || parts.contains(where: { $0.hasPrefix(".") }) { continue }
            guard flags & 0x41 == 0, method == 0 || method == 8 else { throw .cantRead }
            guard seen.insert(path.precomposedStringWithCanonicalMapping.lowercased()).inserted else { throw .unsafe }
            total += size
            guard size <= limits.file, total <= limits.total else { throw .tooBig }
            items.append(Item(path: path, method: method, crc: UInt32(crc), packed: packed, size: size, at: offset))
        }
        self.items = items
    }

    /// Writes the extension in it: the folder with manifest.json, at the top or one folder down as most .zip files have it.
    public func unpackExtension(to folder: URL) throws {
        var inside = ""
        if !items.contains(where: { $0.path == "manifest.json" }) {
            let tops = Set(items.map { $0.path.split(separator: "/")[0] })
            guard tops.count == 1, let top = tops.first, items.contains(where: { $0.path == "\(top)/manifest.json" }) else { throw ExtensionProblem.noManifest }
            inside = "\(top)/"
        }
        for i in items { try ExtensionFiles.write(try contents(of: i), String(i.path.dropFirst(inside.count)), in: folder) }
    }

    func contents(of i: Item) throws(ExtensionProblem) -> Data {
        guard data.u32(i.at) == 0x0403_4B50, let name = data.u16(i.at + 26), let extra = data.u16(i.at + 28) else { throw .damaged }
        let from = i.at + 30 + name + extra
        guard from + i.packed <= data.count else { throw .damaged }
        let packed = data[from..<(from + i.packed)]
        var out = Data()
        if i.method == 0 {
            guard i.packed == i.size else { throw .damaged }
            out = Data(packed)
        } else if i.size > 0 {
            // One byte more than it says it has, so that a longer one shows.
            out = Data(count: i.size + 1)
            let got = out.withUnsafeMutableBytes { to in
                packed.withUnsafeBytes { from in
                    guard let f = from.bindMemory(to: UInt8.self).baseAddress, let t = to.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(t, to.count, f, from.count, nil, COMPRESSION_ZLIB)
                }
            }
            guard got == i.size else { throw .damaged }
            out.removeLast()
        }
        guard Self.crc(out) == i.crc else { throw .damaged }
        return out
    }

    /// Its list of files is found from the end, behind a note of at most 65535 bytes.
    private static func end(of d: Data) -> Int? {
        guard d.count >= 22 else { return nil }
        return stride(from: d.count - 22, through: max(0, d.count - 22 - 0xFFFF), by: -1).first { d.u32($0) == 0x0605_4B50 && d.u16($0 + 20) == d.count - $0 - 22 }
    }

    private static let table: [UInt32] = (0..<256).map { n in (0..<8).reduce(UInt32(n)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 } }

    static func crc(_ d: Data) -> UInt32 {
        table.withUnsafeBufferPointer { t in
            d.withUnsafeBytes { b in
                var c: UInt32 = 0xFFFF_FFFF
                for x in b { c = t[Int((c ^ UInt32(x)) & 0xFF)] ^ (c >> 8) }
                return c ^ 0xFFFF_FFFF
            }
        }
    }
}

private extension Data {
    func u16(_ i: Int) -> Int? { i >= 0 && i + 2 <= count ? Int(self[i]) | Int(self[i + 1]) << 8 : nil }
    func u32(_ i: Int) -> Int? { u16(i).flatMap { low in u16(i + 2).map { low | $0 << 16 } } }
}

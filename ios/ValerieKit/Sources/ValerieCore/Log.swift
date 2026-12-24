import Foundation

/// A small daily log for failures nobody sees. Never pass it tokens, keys or passphrases.
public enum Log {
    private static let queue = DispatchQueue(label: "valerie.log", qos: .utility)
    public static let folder = URL.applicationSupportDirectory.appending(path: "logs")

    public static func line(_ area: String, _ text: String) {
        let now = Date()
        queue.async {
            let day = now.formatted(.iso8601.year().month().day())
            let file = folder.appending(path: "valerie-\(day).log")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: file.path) { dropOldLogs() }
            guard let data = "\(now.formatted(.iso8601)) [\(area)] \(text)\n".data(using: .utf8) else { return }
            if let h = try? FileHandle(forWritingTo: file) {
                defer { try? h.close() }
                _ = try? h.seekToEnd()
                try? h.write(contentsOf: data)
            } else {
                try? data.save(to: file)
            }
        }
    }

    /// The lines of the last hours, oldest first, with everything written so far.
    public static func recent(hours: Double, now: Date = .now) -> String {
        let since = now.addingTimeInterval(-hours * 3600)
        return queue.sync {
            let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).sorted { $0.path < $1.path }
            return files.flatMap { lines((try? String(contentsOf: $0, encoding: .utf8)) ?? "", since: since) }.joined(separator: "\n")
        }
    }

    /// A line without a time of its own goes with the one before it.
    static func lines(_ text: String, since: Date) -> [String] {
        var keeps = false
        return text.split(separator: "\n").compactMap { l in
            if let at = l.split(separator: " ", maxSplits: 1).first.flatMap({ try? Date(String($0), strategy: .iso8601) }) { keeps = at >= since }
            return keeps ? String(l) : nil
        }
    }

    private static func dropOldLogs() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for f in files.sorted(by: { $0.path > $1.path }).dropFirst(7) { try? FileManager.default.removeItem(at: f) }
    }
}

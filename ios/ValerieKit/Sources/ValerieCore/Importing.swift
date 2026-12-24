import Foundation

public enum ImportProblem: LocalizedError, Equatable {
    case nothing, damaged, tooBig, locked

    public var errorDescription: String? {
        switch self {
        case .nothing: "There are no bookmarks, passwords or history in this file that Valerie can read."
        case .damaged: "The file is damaged. Export it again and try once more."
        case .tooBig: "The file is too big for Valerie to read."
        case .locked: "The file is locked with a password, or packed in a way that Valerie can’t read."
        }
    }
}

/// What another browser wrote for you to take along: the .zip that Safari makes, or one file with bookmarks (.html), passwords (.csv) or
/// Safari’s history (.json). Safari names its files in your language, so what a file holds says which one it is. Payment cards are left alone.
public struct BrowserExport: Sendable, Equatable {
    public indirect enum Mark: Sendable, Equatable {
        case page(url: String, title: String), folder(name: String, marks: [Mark])
        public var count: Int { switch self { case .page: 1; case .folder(_, let marks): marks.reduce(0) { $0 + $1.count } } }
    }

    public struct Password: Sendable, Equatable {
        public var origin, username, password: String
        public init(origin: String, username: String, password: String) { (self.origin, self.username, self.password) = (origin, username, password) }
    }

    public var bookmarks: [Mark] = []
    public var readingList: [ReadingList.Item] = []
    public var history: [HistoryEntry] = []
    public var passwords: [Password] = []
    /// Passwords of apps and other things without a website, which nothing here could fill in.
    public var withoutSite = 0
    /// Logins with a key for one-time codes. The phone can’t make those, so you should know before you throw the old ones away.
    public var codes = 0
    /// Rows of a .csv that don’t add up, and notes kept with a password: both stay behind.
    public var skipped = 0, notes = 0
    /// Files in the .zip that should have held something but can’t be read.
    public var unread: [String] = []

    public var bookmarkCount: Int { bookmarks.reduce(0) { $0 + $1.count } }
    public var isEmpty: Bool { bookmarks.isEmpty && readingList.isEmpty && history.isEmpty && passwords.isEmpty }

    static let deepest = 16, longestURL = 8192, longestTitle = 300, mostPasswordBytes = 10 << 20, mostOfAKind = 20_000

    public init() {}

    public init(_ data: Data, now: Int = BrowserState.now()) throws(ImportProblem) {
        if data.starts(with: [0x50, 0x4B]) {
            var limits = ZipArchive.Limits()
            (limits.archive, limits.file, limits.total, limits.count) = (100 << 20, 100 << 20, 200 << 20, 500)
            do {
                let zip = try ZipArchive(data, limits: limits)
                for i in zip.items { if !take(try zip.contents(of: i), now) { unread.append(i.path) } }
            } catch {
                throw switch error { case .tooBig: .tooBig; case .cantRead: .locked; default: .damaged }
            }
        } else {
            guard data.count <= 100 << 20 else { throw .tooBig }
            if !take(data, now) { throw .damaged }
        }
        history.sort { $0.last > $1.last }
        // More than anybody has, and few enough to look through at once.
        history = Array(history.prefix(Self.mostOfAKind))
        readingList = Array(readingList.prefix(Self.mostOfAKind))
        if isEmpty && withoutSite == 0 { throw unread.isEmpty && skipped == 0 ? .nothing : .damaged }
    }

    /// False: it’s one of ours, but broken.
    private mutating func take(_ data: Data, _ now: Int) -> Bool {
        var bytes = [UInt8](data)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        switch bytes.first(where: { $0 > 32 }) {
        case nil: return true
        case UInt8(ascii: "{"): return takeHistory(Data(bytes), now)
        case UInt8(ascii: "<"): takeBookmarks(bytes, now); return true
        default: return takePasswords(bytes)
        }
    }

    private static func title(_ s: String) -> String { String(s.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(longestTitle)) }
    private static func isPage(_ url: String) -> Bool { url.utf8.count <= longestURL && Logins.origin(of: url) != nil }

    // MARK: history

    private struct SafariFile: Decodable {
        struct Visit: Decodable {
            var url: String, title: String?, time_usec: Int?, visits_count: Int?, destination_url: String?, latest_visit_was_load_failure: Bool?
        }
        var history: [Visit]?
    }

    private mutating func takeHistory(_ data: Data, _ now: Int) -> Bool {
        guard let file = try? JSONDecoder().decode(SafariFile.self, from: data) else { return false }
        // An address that only sent you on isn’t a page you read.
        for v in file.history ?? [] where Self.isPage(v.url) && v.destination_url == nil && v.latest_visit_was_load_failure != true {
            history.append(HistoryEntry(url: v.url, title: Self.title(v.title ?? ""), visits: min(1_000_000, max(1, v.visits_count ?? 1)), last: min(now, max(0, (v.time_usec ?? 0) / 1_000_000))))
        }
        return true
    }

    // MARK: bookmarks

    /// Every browser writes them as the web page that Netscape made up: a heading, then a list with what’s in that folder.
    private mutating func takeBookmarks(_ b: [UInt8], _ now: Int) {
        struct Open { var name: String?, isReading: Bool, marks: [Mark] = [] }
        var lists = [Open(name: nil, isReading: false)], heading: (name: String, isReading: Bool)?, i = 0

        func close() {
            let done = lists.removeLast()
            if let name = done.name, !done.marks.isEmpty { lists[lists.count - 1].marks.append(.folder(name: name, marks: done.marks)) } else { lists[lists.count - 1].marks += done.marks }
        }

        while let start = b[i...].firstIndex(of: UInt8(ascii: "<")) {
            var end = start + 1, quoted = false
            while end < b.count, quoted || b[end] != UInt8(ascii: ">") {
                if b[end] == UInt8(ascii: "\"") { quoted.toggle() }
                end += 1
            }
            guard end < b.count else { break }
            let inside = b[(start + 1)..<end], name = String(decoding: inside.prefix { $0 > 32 }, as: UTF8.self).uppercased()
            i = end + 1
            func words() -> String {
                let stop = b[i...].firstIndex(of: UInt8(ascii: "<")) ?? b.count
                return Self.title(Self.plain(String(decoding: b[i..<stop], as: UTF8.self)))
            }
            switch name {
            case "H3": heading = (words(), Self.value("ID", in: inside) == "com.apple.ReadingList")
            case "DL":
                // A folder too deep to open comfortably gives what it has to the one around it.
                let deep = lists.count > Self.deepest
                lists.append(Open(name: deep ? nil : heading.map { $0.name.isEmpty ? "Folder" : $0.name }, isReading: heading?.isReading ?? lists[lists.count - 1].isReading))
                heading = nil
            case "/DL": if lists.count > 1 { close() }
            case "A":
                guard let url = Self.value("HREF", in: inside), Self.isPage(url) else { continue }
                if lists[lists.count - 1].isReading {
                    let added = Self.value("ADD_DATE", in: inside).flatMap { Int($0) } ?? now
                    readingList.append(ReadingList.Item(url: url, title: words(), added: min(now, max(0, added))))
                } else { lists[lists.count - 1].marks.append(.page(url: url, title: words())) }
            default: break
            }
        }
        while lists.count > 1 { close() }
        bookmarks += lists[0].marks
    }

    /// What an attribute says, by its name in capitals.
    private static func value(_ name: String, in tag: ArraySlice<UInt8>) -> String? {
        var i = tag.startIndex
        func skip(_ on: (UInt8) -> Bool) { while i < tag.endIndex, on(tag[i]) { i += 1 } }
        skip { $0 > 32 }
        while i < tag.endIndex {
            skip { $0 <= 32 }
            let from = i
            skip { $0 > 32 && $0 != UInt8(ascii: "=") }
            let key = String(decoding: tag[from..<i], as: UTF8.self).uppercased()
            guard i < tag.endIndex, tag[i] == UInt8(ascii: "=") else {
                if i == from { return nil }
                continue
            }
            i += 1
            let isQuoted = i < tag.endIndex && tag[i] == UInt8(ascii: "\"")
            if isQuoted { i += 1 }
            let begin = i
            skip { isQuoted ? $0 != UInt8(ascii: "\"") : $0 > 32 }
            if key == name { return plain(String(decoding: tag[begin..<i], as: UTF8.self)) }
            if isQuoted, i < tag.endIndex { i += 1 }
        }
        return nil
    }

    /// Turns &amp; and its like back into what they stand for.
    static func plain(_ s: String) -> String {
        guard s.contains("&") else { return s }
        let names = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "\u{27}", "nbsp": " "]
        var out = "", rest = Substring(s)
        while let at = rest.firstIndex(of: "&") {
            out += rest[..<at]
            rest = rest[at...]
            guard let end = rest.prefix(12).firstIndex(of: ";") else {
                out += "&"
                rest = rest.dropFirst()
                continue
            }
            let word = rest[rest.index(after: at)..<end], number = word.hasPrefix("#x") || word.hasPrefix("#X") ? UInt32(word.dropFirst(2), radix: 16) : word.hasPrefix("#") ? UInt32(word.dropFirst()) : nil
            if let c = names[String(word)] ?? number.flatMap(Unicode.Scalar.init).map({ String(Character($0)) }) {
                out += c
                rest = rest[rest.index(after: end)...]
            } else {
                out += "&"
                rest = rest.dropFirst()
            }
        }
        return out + rest
    }

    // MARK: passwords

    /// Columns by name, as the desktop knows them (`import_csv`): Safari, Chrome, Firefox, 1Password and Bitwarden all differ.
    /// A password saved wrong is worse than one that’s missing, so whatever looks odd stays out and is counted.
    private mutating func takePasswords(_ b: [UInt8]) -> Bool {
        func words(_ field: [UInt8]) -> String? { String(data: Data(field), encoding: .utf8) }
        // Some other text or table, which can be long.
        guard let head = Self.table(b, first: true)?.first?.map({ (words($0) ?? "").trimmingCharacters(in: .whitespaces).lowercased() }) else { return true }
        func column(_ names: String...) -> Int? { names.lazy.compactMap { head.firstIndex(of: $0) }.first }
        guard let site = column("url", "website", "login_uri"), let secret = column("password", "login_password") else { return true }
        guard b.count <= Self.mostPasswordBytes, let rows = Self.table(b) else { return false }
        let name = column("username", "login_username", "user"), code = column("otpauth", "login_totp", "totp"), note = column("notes", "note", "extra")
        for row in rows.dropFirst() {
            func text(_ i: Int?) -> String? { i.map { words(row[$0]) } ?? "" }
            // More or fewer fields than the heading has: a comma in the password without quotes around it, or a row cut off.
            guard row.count == head.count, let password = text(secret), let username = text(name), let sites = text(site) else { skipped += 1; continue }
            if text(note) != "" { notes += 1 }
            guard !password.isEmpty else { continue }
            guard password.utf8.count <= Logins.longest, username.utf8.count <= Logins.longest, !username.contains(where: \.isNewline) else { skipped += 1; continue }
            // One login can have several addresses; the first is the one it was made on.
            let first = sites.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            guard let origin = Logins.origin(of: first.contains("://") || !first.contains(".") ? first : "https://" + first) else { withoutSite += 1; continue }
            if text(code) != "" { codes += 1 }
            passwords.append(Password(origin: origin, username: username, password: password))
        }
        return true
    }

    /// Rows and fields of a .csv: a field in quotes can hold commas, new lines and doubled quotes. nil when the last quote never ends.
    static func table(_ b: [UInt8], first: Bool = false) -> [[[UInt8]]]? {
        let quote = UInt8(ascii: "\""), comma = UInt8(ascii: ","), line = UInt8(ascii: "\n"), back = UInt8(ascii: "\r")
        var rows: [[[UInt8]]] = [], row: [[UInt8]] = [], field: [UInt8] = [], quoted = false, i = 0
        func endRow() {
            row.append(field)
            if row != [[]] { rows.append(row) }
            (row, field) = ([], [])
        }
        while i < b.count, !first || rows.isEmpty && row.count < 100 {
            let c = b[i]
            i += 1
            if quoted {
                if c != quote { field.append(c) } else if i < b.count, b[i] == quote { field.append(c); i += 1 } else { quoted = false }
            } else if c == quote, field.isEmpty { quoted = true } else if c == comma { row.append(field); field = [] } else if c == line { endRow() } else if c == back {
                if i >= b.count || b[i] != line { endRow() }
            } else { field.append(c) }
        }
        guard !quoted else { return nil }
        if !field.isEmpty || !row.isEmpty { endRow() }
        return rows
    }
}

extension BrowserState {
    /// How many bookmarks one import brings at most: each becomes a tab in a list that every device reads.
    public static let mostBookmarks = 5000

    /// Puts bookmarks in a folder among a space’s kept tabs, with their own folders in it. Pages that the space has saved already stay out,
    /// so the same file twice adds nothing. Returns how many came in, and how many didn’t because there were too many.
    public mutating func addBookmarks(_ marks: [BrowserExport.Mark], named name: String, in space: Int) -> (added: Int, left: Int) {
        guard spaces.indices.contains(space), spaces[space].kind != .private else { return (0, 0) }
        let saved = Set(Self.ids(in: spaces[space].pinned + spaces[space].kept).compactMap { tabs[$0].map { $0.pinnedURL ?? $0.url } })
        var count = 0, left = 0
        func take(_ marks: [BrowserExport.Mark]) -> [Node] {
            marks.compactMap { m in
                switch m {
                case .page(let url, let title):
                    guard !saved.contains(url) else { return nil }
                    guard count < Self.mostBookmarks else { left += 1; return nil }
                    count += 1
                    let id = newID()
                    tabs[id] = Tab(id: id, url: url, title: title, lastActive: Self.now())
                    tabs[id]?.pinnedURL = url
                    return .tab(id)
                case .folder(let name, let marks):
                    let inside = take(marks)
                    return inside.isEmpty ? nil : .folder(id: newID(), name: name, open: false, children: inside)
                }
            }
        }
        let nodes = take(marks)
        if !nodes.isEmpty { spaces[space].kept.append(.folder(id: newID(), name: name, open: false, children: nodes)) }
        return (count, left)
    }
}
import Foundation

public enum ImportProblem: LocalizedError, Equatable {
    case nothing, damaged, tooBig, locked

    public var errorDescription: String? {
        switch self {
        case .nothing: "There are no bookmarks, passwords or history in this file that Valerie can read."
        case .damaged: "The file is damaged. Export it again and try once more."
        case .tooBig: "The file is too big for Valerie to read."
        case .locked: "The file is locked with a password, or packed in a way that Valerie can’t read."
        }
    }
}

/// What another browser wrote for you to take along: the .zip that Safari makes, or one file with bookmarks (.html), passwords (.csv) or
/// Safari’s history (.json). Safari names its files in your language, so what a file holds says which one it is. Payment cards are left alone.
public struct BrowserExport: Sendable, Equatable {
    public indirect enum Mark: Sendable, Equatable {
        case page(url: String, title: String), folder(name: String, marks: [Mark])
        public var count: Int { switch self { case .page: 1; case .folder(_, let marks): marks.reduce(0) { $0 + $1.count } } }
    }

    public struct Password: Sendable, Equatable {
        public var origin, username, password: String
        public init(origin: String, username: String, password: String) { (self.origin, self.username, self.password) = (origin, username, password) }
    }

    public var bookmarks: [Mark] = []
    public var readingList: [ReadingList.Item] = []
    public var history: [HistoryEntry] = []
    public var passwords: [Password] = []
    /// Passwords of apps and other things without a website, which nothing here could fill in.
    public var withoutSite = 0
    /// Logins with a key for one-time codes. The phone can’t make those, so you should know before you throw the old ones away.
    public var codes = 0
    /// Rows of a .csv that don’t add up, and notes kept with a password: both stay behind.
    public var skipped = 0, notes = 0
    /// Files in the .zip that should have held something but can’t be read.
    public var unread: [String] = []

    public var bookmarkCount: Int { bookmarks.reduce(0) { $0 + $1.count } }
    public var isEmpty: Bool { bookmarks.isEmpty && readingList.isEmpty && history.isEmpty && passwords.isEmpty }

    static let deepest = 16, longestURL = 8192, longestTitle = 300, mostPasswordBytes = 10 << 20, mostOfAKind = 20_000

    public init() {}

    public init(_ data: Data, now: Int = BrowserState.now()) throws(ImportProblem) {
        if data.starts(with: [0x50, 0x4B]) {
            var limits = ZipArchive.Limits()
            (limits.archive, limits.file, limits.total, limits.count) = (100 << 20, 100 << 20, 200 << 20, 500)
            do {
                let zip = try ZipArchive(data, limits: limits)
                for i in zip.items { if !take(try zip.contents(of: i), now) { unread.append(i.path) } }
            } catch {
                throw switch error { case .tooBig: .tooBig; case .cantRead: .locked; default: .damaged }
            }
        } else {
            guard data.count <= 100 << 20 else { throw .tooBig }
            if !take(data, now) { throw .damaged }
        }
        history.sort { $0.last > $1.last }
        // More than anybody has, and few enough to look through at once.
        history = Array(history.prefix(Self.mostOfAKind))
        readingList = Array(readingList.prefix(Self.mostOfAKind))
        if isEmpty && withoutSite == 0 { throw unread.isEmpty && skipped == 0 ? .nothing : .damaged }
    }

    /// False: it’s one of ours, but broken.
    private mutating func take(_ data: Data, _ now: Int) -> Bool {
        var bytes = [UInt8](data)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        switch bytes.first(where: { $0 > 32 }) {
        case nil: return true
        case UInt8(ascii: "{"): return takeHistory(Data(bytes), now)
        case UInt8(ascii: "<"): takeBookmarks(bytes, now); return true
        default: return takePasswords(bytes)
        }
    }

    private static func title(_ s: String) -> String { String(s.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(longestTitle)) }
    private static func isPage(_ url: String) -> Bool { url.utf8.count <= longestURL && Logins.origin(of: url) != nil }

    // MARK: history

    private struct SafariFile: Decodable {
        struct Visit: Decodable {
            var url: String, title: String?, time_usec: Int?, visits_count: Int?, destination_url: String?, latest_visit_was_load_failure: Bool?
        }
        var history: [Visit]?
    }

    private mutating func takeHistory(_ data: Data, _ now: Int) -> Bool {
        guard let file = try? JSONDecoder().decode(SafariFile.self, from: data) else { return false }
        // An address that only sent you on isn’t a page you read.
        for v in file.history ?? [] where Self.isPage(v.url) && v.destination_url == nil && v.latest_visit_was_load_failure != true {
            history.append(HistoryEntry(url: v.url, title: Self.title(v.title ?? ""), visits: min(1_000_000, max(1, v.visits_count ?? 1)), last: min(now, max(0, (v.time_usec ?? 0) / 1_000_000))))
        }
        return true
    }

    // MARK: bookmarks

    /// Every browser writes them as the web page that Netscape made up: a heading, then a list with what’s in that folder.
    private mutating func takeBookmarks(_ b: [UInt8], _ now: Int) {
        struct Open { var name: String?, isReading: Bool, marks: [Mark] = [] }
        var lists = [Open(name: nil, isReading: false)], heading: (name: String, isReading: Bool)?, i = 0

        func close() {
            let done = lists.removeLast()
            if let name = done.name, !done.marks.isEmpty { lists[lists.count - 1].marks.append(.folder(name: name, marks: done.marks)) } else { lists[lists.count - 1].marks += done.marks }
        }

        while let start = b[i...].firstIndex(of: UInt8(ascii: "<")) {
            var end = start + 1, quoted = false
            while end < b.count, quoted || b[end] != UInt8(ascii: ">") {
                if b[end] == UInt8(ascii: "\"") { quoted.toggle() }
                end += 1
            }
            guard end < b.count else { break }
            let inside = b[(start + 1)..<end], name = String(decoding: inside.prefix { $0 > 32 }, as: UTF8.self).uppercased()
            i = end + 1
            func words() -> String {
                let stop = b[i...].firstIndex(of: UInt8(ascii: "<")) ?? b.count
                return Self.title(Self.plain(String(decoding: b[i..<stop], as: UTF8.self)))
            }
            switch name {
            case "H3": heading = (words(), Self.value("ID", in: inside) == "com.apple.ReadingList")
            case "DL":
                // A folder too deep to open comfortably gives what it has to the one around it.
                let deep = lists.count > Self.deepest
                lists.append(Open(name: deep ? nil : heading.map { $0.name.isEmpty ? "Folder" : $0.name }, isReading: heading?.isReading ?? lists[lists.count - 1].isReading))
                heading = nil
            case "/DL": if lists.count > 1 { close() }
            case "A":
                guard let url = Self.value("HREF", in: inside), Self.isPage(url) else { continue }
                if lists[lists.count - 1].isReading {
                    let added = Self.value("ADD_DATE", in: inside).flatMap { Int($0) } ?? now
                    readingList.append(ReadingList.Item(url: url, title: words(), added: min(now, max(0, added))))
                } else { lists[lists.count - 1].marks.append(.page(url: url, title: words())) }
            default: break
            }
        }
        while lists.count > 1 { close() }
        bookmarks += lists[0].marks
    }

    /// What an attribute says, by its name in capitals.
    private static func value(_ name: String, in tag: ArraySlice<UInt8>) -> String? {
        var i = tag.startIndex
        func skip(_ on: (UInt8) -> Bool) { while i < tag.endIndex, on(tag[i]) { i += 1 } }
        skip { $0 > 32 }
        while i < tag.endIndex {
            skip { $0 <= 32 }
            let from = i
            skip { $0 > 32 && $0 != UInt8(ascii: "=") }
            let key = String(decoding: tag[from..<i], as: UTF8.self).uppercased()
            guard i < tag.endIndex, tag[i] == UInt8(ascii: "=") else {
                if i == from { return nil }
                continue
            }
            i += 1
            let isQuoted = i < tag.endIndex && tag[i] == UInt8(ascii: "\"")
            if isQuoted { i += 1 }
            let begin = i
            skip { isQuoted ? $0 != UInt8(ascii: "\"") : $0 > 32 }
            if key == name { return plain(String(decoding: tag[begin..<i], as: UTF8.self)) }
            if isQuoted, i < tag.endIndex { i += 1 }
        }
        return nil
    }

    /// Turns &amp; and its like back into what they stand for.
    static func plain(_ s: String) -> String {
        guard s.contains("&") else { return s }
        let names = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "\u{27}", "nbsp": " "]
        var out = "", rest = Substring(s)
        while let at = rest.firstIndex(of: "&") {
            out += rest[..<at]
            rest = rest[at...]
            guard let end = rest.prefix(12).firstIndex(of: ";") else {
                out += "&"
                rest = rest.dropFirst()
                continue
            }
            let word = rest[rest.index(after: at)..<end], number = word.hasPrefix("#x") || word.hasPrefix("#X") ? UInt32(word.dropFirst(2), radix: 16) : word.hasPrefix("#") ? UInt32(word.dropFirst()) : nil
            if let c = names[String(word)] ?? number.flatMap(Unicode.Scalar.init).map({ String(Character($0)) }) {
                out += c
                rest = rest[rest.index(after: end)...]
            } else {
                out += "&"
                rest = rest.dropFirst()
            }
        }
        return out + rest
    }

    // MARK: passwords

    /// Columns by name, as the desktop knows them (`import_csv`): Safari, Chrome, Firefox, 1Password and Bitwarden all differ.
    /// A password saved wrong is worse than one that’s missing, so whatever looks odd stays out and is counted.
    private mutating func takePasswords(_ b: [UInt8]) -> Bool {
        func words(_ field: [UInt8]) -> String? { String(data: Data(field), encoding: .utf8) }
        // Some other text or table, which can be long.
        guard let head = Self.table(b, first: true)?.first?.map({ (words($0) ?? "").trimmingCharacters(in: .whitespaces).lowercased() }) else { return true }
        func column(_ names: String...) -> Int? { names.lazy.compactMap { head.firstIndex(of: $0) }.first }
        guard let site = column("url", "website", "login_uri"), let secret = column("password", "login_password") else { return true }
        guard b.count <= Self.mostPasswordBytes, let rows = Self.table(b) else { return false }
        let name = column("username", "login_username", "user"), code = column("otpauth", "login_totp", "totp"), note = column("notes", "note", "extra")
        for row in rows.dropFirst() {
            func text(_ i: Int?) -> String? { i.map { words(row[$0]) } ?? "" }
            // More or fewer fields than the heading has: a comma in the password without quotes around it, or a row cut off.
            guard row.count == head.count, let password = text(secret), let username = text(name), let sites = text(site) else { skipped += 1; continue }
            if text(note) != "" { notes += 1 }
            guard !password.isEmpty else { continue }
            guard password.utf8.count <= Logins.longest, username.utf8.count <= Logins.longest, !username.contains(where: \.isNewline) else { skipped += 1; continue }
            // One login can have several addresses; the first is the one it was made on.
            let first = sites.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            guard let origin = Logins.origin(of: first.contains("://") || !first.contains(".") ? first : "https://" + first) else { withoutSite += 1; continue }
            if text(code) != "" { codes += 1 }
            passwords.append(Password(origin: origin, username: username, password: password))
        }
        return true
    }

    /// Rows and fields of a .csv: a field in quotes can hold commas, new lines and doubled quotes. nil when the last quote never ends.
    static func table(_ b: [UInt8], first: Bool = false) -> [[[UInt8]]]? {
        let quote = UInt8(ascii: "\""), comma = UInt8(ascii: ","), line = UInt8(ascii: "\n"), back = UInt8(ascii: "\r")
        var rows: [[[UInt8]]] = [], row: [[UInt8]] = [], field: [UInt8] = [], quoted = false, i = 0
        func endRow() {
            row.append(field)
            if row != [[]] { rows.append(row) }
            (row, field) = ([], [])
        }
        while i < b.count, !first || rows.isEmpty && row.count < 100 {
            let c = b[i]
            i += 1
            if quoted {
                if c != quote { field.append(c) } else if i < b.count, b[i] == quote { field.append(c); i += 1 } else { quoted = false }
            } else if c == quote, field.isEmpty { quoted = true } else if c == comma { row.append(field); field = [] } else if c == line { endRow() } else if c == back {
                if i >= b.count || b[i] != line { endRow() }
            } else { field.append(c) }
        }
        guard !quoted else { return nil }
        if !field.isEmpty || !row.isEmpty { endRow() }
        return rows
    }
}

extension BrowserState {
    /// How many bookmarks one import brings at most: each becomes a tab in a list that every device reads.
    public static let mostBookmarks = 5000

    /// Puts bookmarks in a folder among a space’s kept tabs, with their own folders in it. Pages that the space has saved already stay out,
    /// so the same file twice adds nothing. Returns how many came in, and how many didn’t because there were too many.
    public mutating func addBookmarks(_ marks: [BrowserExport.Mark], named name: String, in space: Int) -> (added: Int, left: Int) {
        guard spaces.indices.contains(space), spaces[space].kind != .private else { return (0, 0) }
        let saved = Set(Self.ids(in: spaces[space].pinned + spaces[space].kept).compactMap { tabs[$0].map { $0.pinnedURL ?? $0.url } })
        var count = 0, left = 0
        func take(_ marks: [BrowserExport.Mark]) -> [Node] {
            marks.compactMap { m in
                switch m {
                case .page(let url, let title):
                    guard !saved.contains(url) else { return nil }
                    guard count < Self.mostBookmarks else { left += 1; return nil }
                    count += 1
                    let id = newID()
                    tabs[id] = Tab(id: id, url: url, title: title, lastActive: Self.now())
                    tabs[id]?.pinnedURL = url
                    return .tab(id)
                case .folder(let name, let marks):
                    let inside = take(marks)
                    return inside.isEmpty ? nil : .folder(id: newID(), name: name, open: false, children: inside)
                }
            }
        }
        let nodes = take(marks)
        if !nodes.isEmpty { spaces[space].kept.append(.folder(id: newID(), name: name, open: false, children: nodes)) }
        return (count, left)
    }
}

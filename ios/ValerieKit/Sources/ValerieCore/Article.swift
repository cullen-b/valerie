import Foundation

/// A page's article as clean text, for the reader and the reading list.
public struct Article: Codable, Sendable, Equatable {
    public struct Block: Codable, Sendable, Equatable {
        /// h2, h3, h4, p, blockquote, pre, li, figcaption or img, whose text is its address.
        public var kind, text: String
        public var alt: String?
        public init(kind: String, text: String, alt: String? = nil) { (self.kind, self.text, self.alt) = (kind, text, alt) }
    }

    public var url, title: String
    public var blocks: [Block]
    public init(url: String, title: String, blocks: [Block]) { (self.url, self.title, self.blocks) = (url, title, blocks) }

    /// Reading time in minutes, at 230 words a minute.
    public var minutes: Int { max(1, Int((Double(blocks.filter { $0.kind != "img" }.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }) / 230).rounded())) }

    static func escaped(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// A page without any scripts: everything from the site is only text here, and its pictures come over http(s).
    public func html(_ s: ReaderStyle, dark systemDark: Bool) -> String {
        let theme = s.theme == .auto ? (systemDark ? .dark : .light) : s.theme
        let (back, ink, soft) = switch theme {
        case .auto, .light: ("#fbf8f2", "#26231f", "#efe9de")
        case .sepia: ("#f4ecd8", "#5b4636", "#e9dfc6")
        case .gray: ("#4a4a50", "#e7e5df", "#5a5a61")
        case .dark: ("#1d1c21", "#e6e3dc", "#2a2930")
        case .black: ("#000000", "#b9b5ac", "#17171a")
        }
        let font = switch s.font {
        case .serif: "ui-serif, \"New York\", Georgia, serif"
        case .sans: "-apple-system, system-ui, sans-serif"
        case .mono: "ui-monospace, Menlo, monospace"
        }
        let lang = ["dark", "gray", "black"].contains(theme.rawValue) ? "dark" : "light"
        var body = "", inList = false
        for b in blocks where b.kind == "img" || b.text.trimmingCharacters(in: .whitespacesAndNewlines) != title {
            if (b.kind == "li") != inList {
                body += inList ? "</ul>" : "<ul>"
                inList.toggle()
            }
            let text = Self.escaped(b.text.trimmingCharacters(in: .whitespacesAndNewlines))
            switch b.kind {
            case "img": if b.text.hasPrefix("http") { body += "<img src=\"\(text)\" alt=\"\(Self.escaped(b.alt ?? ""))\">" }
            case "figcaption": body += "<p class=caption>\(text)</p>"
            case "h2", "h3", "h4", "p", "blockquote", "pre", "li": body += "<\(b.kind)>\(text)</\(b.kind)>"
            default: body += "<p>\(text)</p>"
            }
        }
        if inList { body += "</ul>" }
        return """
        <!doctype html><html><head><meta charset=utf-8><meta name=viewport content="width=device-width, initial-scale=1">
        <meta http-equiv=Content-Security-Policy content="default-src 'none'; img-src http: https:; style-src 'unsafe-inline'">
        <meta name=referrer content=no-referrer><title>\(Self.escaped(title))</title><style>
        :root { color-scheme: \(lang); } html { background: \(back); -webkit-text-size-adjust: none; }
        body { max-width: 680px; margin: 0 auto; padding: 28px 22px 80px; font: \(s.size)px/\(s.lineHeight) \(font); color: \(ink); overflow-wrap: anywhere; }
        .site { font: 600 12px/1 -apple-system, sans-serif; letter-spacing: .04em; opacity: .75; margin-bottom: 14px; }
        h1 { font-size: 1.65em; line-height: 1.2; margin: 0 0 1em; } h2 { font-size: 1.3em; line-height: 1.3; margin: 1.6em 0 .5em; } h3, h4 { font-size: 1.1em; margin: 1.4em 0 .4em; }
        p, li { margin: 0 0 1em; } ul { padding-left: 1.2em; } img { max-width: 100%; height: auto; border-radius: 8px; margin: .6em 0; }
        blockquote { margin: 1em 0; padding: .8em 1em; border-radius: 8px; background: \(soft); }
        pre { white-space: pre-wrap; font: .8em/1.5 ui-monospace, Menlo, monospace; padding: 12px; border-radius: 8px; background: \(soft); }
        .caption { font-size: .8em; opacity: .75; }</style></head>
        <body><div class=site>\(Self.escaped(Routing.site(url)))</div><h1>\(Self.escaped(title))</h1>\(body)</body></html>
        """
    }
}

/// Pages to read later, newest first. Their text is kept on this phone, each in a file of its own.
public struct ReadingList: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable, Identifiable {
        public var id, url, title: String
        public var added: Int
        public var read = false
        /// Its text is here, so it opens without internet.
        public var hasText = false
        public init(id: String = Crypt.hex(Crypt.random(8)), url: String, title: String, added: Int, hasText: Bool = false) {
            (self.id, self.url, self.title, self.added, self.hasText) = (id, url, title, added, hasText)
        }
        public var file: String { "reading-\(id).json" }
    }

    public private(set) var items: [Item] = []
    public init() {}

    public func contains(_ url: String) -> Bool { items.contains { $0.url == url } }

    /// Puts a page on top. One that's there already comes back unread. Returns files that nobody needs any more.
    public mutating func add(_ item: Item) -> [String] {
        let old = items.filter { $0.url == item.url }
        items.removeAll { $0.url == item.url }
        items.insert(item, at: 0)
        return old.map(\.file)
    }

    /// Takes in pages from another browser's list, by when they were added. Returns how many are new.
    public mutating func add(_ more: [Item]) -> Int {
        let before = items.count
        var known = Set(items.map(\.url))
        for i in more where known.insert(i.url).inserted { items.append(i) }
        items.sort { $0.added > $1.added }
        return items.count - before
    }

    public mutating func remove(_ id: String) -> [String] {
        let old = items.filter { $0.id == id }
        items.removeAll { $0.id == id }
        return old.map(\.file)
    }

    public mutating func mark(_ id: String, read: Bool) { if let i = items.firstIndex(where: { $0.id == id }) { items[i].read = read } }
}
import Foundation

/// A page's article as clean text, for the reader and the reading list.
public struct Article: Codable, Sendable, Equatable {
    public struct Block: Codable, Sendable, Equatable {
        /// h2, h3, h4, p, blockquote, pre, li, figcaption or img, whose text is its address.
        public var kind, text: String
        public var alt: String?
        public init(kind: String, text: String, alt: String? = nil) { (self.kind, self.text, self.alt) = (kind, text, alt) }
    }

    public var url, title: String
    public var blocks: [Block]
    public init(url: String, title: String, blocks: [Block]) { (self.url, self.title, self.blocks) = (url, title, blocks) }

    /// Reading time in minutes, at 230 words a minute.
    public var minutes: Int { max(1, Int((Double(blocks.filter { $0.kind != "img" }.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }) / 230).rounded())) }

    static func escaped(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// A page without any scripts: everything from the site is only text here, and its pictures come over http(s).
    public func html(_ s: ReaderStyle, dark systemDark: Bool) -> String {
        let theme = s.theme == .auto ? (systemDark ? .dark : .light) : s.theme
        let (back, ink, soft) = switch theme {
        case .auto, .light: ("#fbf8f2", "#26231f", "#efe9de")
        case .sepia: ("#f4ecd8", "#5b4636", "#e9dfc6")
        case .gray: ("#4a4a50", "#e7e5df", "#5a5a61")
        case .dark: ("#1d1c21", "#e6e3dc", "#2a2930")
        case .black: ("#000000", "#b9b5ac", "#17171a")
        }
        let font = switch s.font {
        case .serif: "ui-serif, \"New York\", Georgia, serif"
        case .sans: "-apple-system, system-ui, sans-serif"
        case .mono: "ui-monospace, Menlo, monospace"
        }
        let lang = ["dark", "gray", "black"].contains(theme.rawValue) ? "dark" : "light"
        var body = "", inList = false
        for b in blocks where b.kind == "img" || b.text.trimmingCharacters(in: .whitespacesAndNewlines) != title {
            if (b.kind == "li") != inList {
                body += inList ? "</ul>" : "<ul>"
                inList.toggle()
            }
            let text = Self.escaped(b.text.trimmingCharacters(in: .whitespacesAndNewlines))
            switch b.kind {
            case "img": if b.text.hasPrefix("http") { body += "<img src=\"\(text)\" alt=\"\(Self.escaped(b.alt ?? ""))\">" }
            case "figcaption": body += "<p class=caption>\(text)</p>"
            case "h2", "h3", "h4", "p", "blockquote", "pre", "li": body += "<\(b.kind)>\(text)</\(b.kind)>"
            default: body += "<p>\(text)</p>"
            }
        }
        if inList { body += "</ul>" }
        return """
        <!doctype html><html><head><meta charset=utf-8><meta name=viewport content="width=device-width, initial-scale=1">
        <meta http-equiv=Content-Security-Policy content="default-src 'none'; img-src http: https:; style-src 'unsafe-inline'">
        <meta name=referrer content=no-referrer><title>\(Self.escaped(title))</title><style>
        :root { color-scheme: \(lang); } html { background: \(back); -webkit-text-size-adjust: none; }
        body { max-width: 680px; margin: 0 auto; padding: 28px 22px 80px; font: \(s.size)px/\(s.lineHeight) \(font); color: \(ink); overflow-wrap: anywhere; }
        .site { font: 600 12px/1 -apple-system, sans-serif; letter-spacing: .04em; opacity: .75; margin-bottom: 14px; }
        h1 { font-size: 1.65em; line-height: 1.2; margin: 0 0 1em; } h2 { font-size: 1.3em; line-height: 1.3; margin: 1.6em 0 .5em; } h3, h4 { font-size: 1.1em; margin: 1.4em 0 .4em; }
        p, li { margin: 0 0 1em; } ul { padding-left: 1.2em; } img { max-width: 100%; height: auto; border-radius: 8px; margin: .6em 0; }
        blockquote { margin: 1em 0; padding: .8em 1em; border-radius: 8px; background: \(soft); }
        pre { white-space: pre-wrap; font: .8em/1.5 ui-monospace, Menlo, monospace; padding: 12px; border-radius: 8px; background: \(soft); }
        .caption { font-size: .8em; opacity: .75; }</style></head>
        <body><div class=site>\(Self.escaped(Routing.site(url)))</div><h1>\(Self.escaped(title))</h1>\(body)</body></html>
        """
    }
}

/// Pages to read later, newest first. Their text is kept on this phone, each in a file of its own.
public struct ReadingList: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable, Identifiable {
        public var id, url, title: String
        public var added: Int
        public var read = false
        /// Its text is here, so it opens without internet.
        public var hasText = false
        public init(id: String = Crypt.hex(Crypt.random(8)), url: String, title: String, added: Int, hasText: Bool = false) {
            (self.id, self.url, self.title, self.added, self.hasText) = (id, url, title, added, hasText)
        }
        public var file: String { "reading-\(id).json" }
    }

    public private(set) var items: [Item] = []
    public init() {}

    public func contains(_ url: String) -> Bool { items.contains { $0.url == url } }

    /// Puts a page on top. One that's there already comes back unread. Returns files that nobody needs any more.
    public mutating func add(_ item: Item) -> [String] {
        let old = items.filter { $0.url == item.url }
        items.removeAll { $0.url == item.url }
        items.insert(item, at: 0)
        return old.map(\.file)
    }

    /// Takes in pages from another browser's list, by when they were added. Returns how many are new.
    public mutating func add(_ more: [Item]) -> Int {
        let before = items.count
        var known = Set(items.map(\.url))
        for i in more where known.insert(i.url).inserted { items.append(i) }
        items.sort { $0.added > $1.added }
        return items.count - before
    }

    public mutating func remove(_ id: String) -> [String] {
        let old = items.filter { $0.id == id }
        items.removeAll { $0.id == id }
        return old.map(\.file)
    }

    public mutating func mark(_ id: String, read: Bool) { if let i = items.firstIndex(where: { $0.id == id }) { items[i].read = read } }
}

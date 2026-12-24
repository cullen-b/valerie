import Foundation

/// "Report a Bug": what you wrote, and only the extras that you left switched on.
public struct BugReport: Sendable, Equatable {
    /// How a report leaves the phone: posted with your sign-in, on GitHub's own page with everything filled in, or as an email.
    public enum Way: Sendable, Equatable { case post, page, email }
    public struct Tab: Sendable, Equatable {
        public var title, url: String
        public init(title: String, url: String) { (self.title, self.url) = (title, url) }
    }

    public var what: String
    public var facts: [String]
    public var page: String?
    public var tabs: [Tab]
    public var log: String?

    public init(what: String, facts: [String] = [], page: String? = nil, tabs: [Tab] = [], log: String? = nil) {
        (self.what, self.facts, self.page, self.tabs, self.log) = (what.trimmingCharacters(in: .whitespacesAndNewlines), facts, page, tabs, log)
    }

    /// The first line of what you wrote.
    public var title: String {
        let line = what.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return line.count > 80 ? line.prefix(79).trimmingCharacters(in: .whitespaces) + "…" : line
    }

    /// Markdown for GitHub, plain words for an email.
    public func text(for way: Way) -> String {
        let plain = way == .email
        func part(_ name: String, _ body: String) -> String { plain ? "\(name)\n\(body)" : "<details><summary>\(name)</summary>\n\n\(body)\n\n</details>" }
        var out = [what]
        if let page { out.append(plain ? "Page: \(page)" : "**Page:** \(page)") }
        if !tabs.isEmpty {
            out.append(part("Open tabs (\(tabs.count))", tabs.map { t in
                let name = t.title.filter { !"[]<>\n".contains($0) }
                return "- " + (name.isEmpty || t.title == t.url ? "" : name + " — ") + t.url
            }.joined(separator: "\n")))
        }
        if !facts.isEmpty { out.append(part("About this copy of Valerie", facts.map { "- " + $0 }.joined(separator: "\n"))) }
        if let log, !log.isEmpty { out.append(part("Valerie's log", plain ? log : "~~~~\n\(log.replacingOccurrences(of: "~~~~", with: "~ ~ ~ ~"))\n~~~~")) }
        return out.joined(separator: "\n\n")
    }

    /// How long the text may be: an issue holds 65,536 characters, and an address much less.
    private static func fits(_ r: BugReport, _ way: Way) -> Bool {
        switch way {
        case .post: r.text(for: way).utf16.count <= 60_000
        case .page: r.issuePage(in: "o/r").absoluteString.utf8.count <= 6_500
        case .email: r.text(for: way).utf16.count <= 30_000
        }
    }

    /// The same report with the oldest lines of its log left out, and then the last tabs, until it can be sent this way. Your own
    /// words always stay.
    public func fitted(for way: Way) -> BugReport {
        guard !Self.fits(self, way) else { return self }
        func most(_ count: Int, _ make: (Int) -> BugReport) -> BugReport? {
            guard Self.fits(make(0), way) else { return nil }
            var low = 0, high = count
            while low < high {
                let middle = (low + high + 1) / 2
                if Self.fits(make(middle), way) { low = middle } else { high = middle - 1 }
            }
            return make(low)
        }
        let lines = (log ?? "").components(separatedBy: "\n")
        let shorter = most(lines.count) { n in
            var r = self
            r.log = n == 0 ? nil : lines.suffix(n).joined(separator: "\n")
            return r
        }
        if let shorter { return shorter }
        var bare = self
        bare.log = nil
        return most(tabs.count) { n in
            var r = bare
            r.tabs = Array(tabs.prefix(n))
            return r
        } ?? { bare.tabs = []; return bare }()
    }

    /// Whether everything is in the address of GitHub's page. If not, the text has to be pasted there.
    public var fitsPage: Bool { Self.fits(self, .page) }

    /// GitHub's page for a new issue, filled in.
    public func issuePage(in repo: String, withText: Bool = true) -> URL {
        let body = withText ? "&body=" + Routing.formEncode(text(for: .page)) : ""
        return URL(string: "\(GitHubAPI.site)/\(repo)/issues/new?title=\(Routing.formEncode(title))\(body)")!
    }

    /// A new email in whichever app you use for that.
    public func mail(to address: String) -> URL? {
        // A plus is a plus in a mailto: address, so a space has to be %20.
        func part(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
        return URL(string: "mailto:\(address)?subject=\(part("Valerie: " + title))&body=\(part(text(for: .email).replacingOccurrences(of: "\n", with: "\r\n")))")
    }
}

/// Where reports go (`triage` in the settings).
public struct ReportConfig: Sendable, Equatable {
    /// "owner/name", or empty.
    public var repo = ""
    /// Post with your sign-in, instead of leaving the last tap to you on GitHub's page.
    public var posts = true
    public var email = ""
    /// How much of the log is offered; 0 = none.
    public var logHours = 24.0

    init(_ y: YAMLValue, or d: YAMLValue) {
        let r = y["repo"].string ?? d["repo"].string ?? ""
        repo = r.wholeMatch(of: /[A-Za-z0-9_.\-]+\/[A-Za-z0-9_.\-]+/) == nil ? "" : r
        posts = y["file_issues"].bool ?? d["file_issues"].bool ?? true
        let e = y["email"].string ?? d["email"].string ?? ""
        email = e.wholeMatch(of: /[A-Za-z0-9_.+\-]+@[A-Za-z0-9.\-]+/) == nil ? "" : e
        logHours = max(0, y["log_hours"].double ?? d["log_hours"].double ?? 24)
    }

    /// The ways you can pick from, the one for you first: GitHub if this phone is signed in there, otherwise an email. `refused`:
    /// GitHub didn't let the sign-in post.
    public func ways(token: String?, refused: Bool = false) -> [BugReport.Way] {
        let gitHub: BugReport.Way? = repo.isEmpty ? nil : posts && !refused && token.map(GitHubAPI.canOpenIssues) == true ? .post : .page
        let mail: BugReport.Way? = email.isEmpty ? nil : .email
        return (token == nil ? [mail, gitHub] : [gitHub, mail]).compactMap(\.self)
    }
}

extension GitHubAPI {
    static var site: String {
        #if DEBUG
        if let stub = ProcessInfo.processInfo.environment["VALERIE_GITHUB_SITE"] { return stub }
        #endif
        return "https://github.com"
    }

    /// Fine-grained tokens, the kind that Valerie's setup has you make, can't write to somebody else's public repo.
    public static func canOpenIssues(_ token: String) -> Bool { !token.hasPrefix("github_pat_") }

    /// Posts an issue in your name: its address. `.notFound` and `.signedOut` mean that this sign-in can't.
    public func openIssue(in repo: String, title: String, body: String) async throws -> String {
        struct New: Encodable { var title, body: String }
        struct Made: Decodable { var html_url: String }
        let (data, r) = try await send("POST", "/repos/\(repo)/issues", body: JSONEncoder().encode(New(title: title, body: body)))
        guard (200..<300).contains(r.statusCode) else { throw Self.problem(r) }
        return try JSONDecoder().decode(Made.self, from: data).html_url
    }
}

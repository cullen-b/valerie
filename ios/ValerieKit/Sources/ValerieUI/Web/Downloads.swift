#if canImport(UIKit)
import Observation
import UIKit
import UniformTypeIdentifiers
import ValerieCore
import WebKit

/// Files from websites. Each one arrives in a folder that nobody sees, so half a file never shows up in Files, and goes to
/// the Downloads folder once it's whole. iOS opens that folder to an app only after the person picks it, once.
@Observable final class Downloads: NSObject {
    private(set) var list = DownloadList()
    @ObservationIgnored weak var browser: Browser?
    @ObservationIgnored private let store: Store
    @ObservationIgnored private let arriving: URL
    /// The web view stays for as long as its download runs, also when its tab closes.
    private struct Live { var download: WKDownload; var web: WKWebView; var file: URL?; var resumed = false }
    @ObservationIgnored private var live: [UUID: Live] = [:]
    /// What WebKit needs to go on, and the half file, which it goes on writing where it is.
    @ObservationIgnored private var rest: [UUID: (data: Data, file: URL)] = [:]
    @ObservationIgnored private var tries: [UUID: Int] = [:]
    /// Ran while the app was away, where the system may cut them off.
    @ObservationIgnored private var away: Set<UUID> = []
    @ObservationIgnored private var waiting: Set<UUID> = []
    @ObservationIgnored private var counting: Task<Void, Never>?
    @ObservationIgnored private var asksLater = false

    init(store: Store) {
        self.store = store
        arriving = store.folder.appending(path: "arriving")
        super.init()
        // What was on its way when the app was closed.
        try? FileManager.default.removeItem(at: arriving)
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { self.away.formUnion(self.live.keys) } }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cameBack() }
        }
    }

    func load() {
        var l = store.load(DownloadList.self, "downloads.json") ?? DownloadList()
        if !store.waitsForUnlock, !FileManager.default.fileExists(atPath: store.folder.appending(path: "downloads.json").path) { l.items = Self.before() }
        l.startOver()
        list = l
    }

    /// What versions without a list saved: they put everything in Valerie's own folder.
    private static func before() -> [Download] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .creationDateKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: DownloadFolder.own, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? []
        return files.compactMap { f in
            guard let v = try? f.resourceValues(forKeys: keys), v.isRegularFile == true else { return nil }
            var d = Download(name: f.lastPathComponent, url: "", profile: "", began: v.creationDate ?? .now)
            (d.state, d.size) = (.done, Int64(v.fileSize ?? 0))
            return d
        }.sorted { $0.began > $1.began }
    }

    private func save() { store.save(list.saved, "downloads.json") }

    private func change(_ id: UUID, _ edit: (inout Download) -> Void) {
        guard let i = list.items.firstIndex(where: { $0.id == id }) else { return }
        edit(&list.items[i])
        save()
    }

    private func item(_ id: UUID) -> Download? { list.items.first { $0.id == id } }

    var running: Bool { list.items.contains { $0.state == .running } }
    func uses(_ web: WKWebView) -> Bool { live.values.contains { $0.web === web } }

    /// Where the next one goes, in words.
    var folderName: String { usesOwn ? String(localized: "Valerie’s folder") : list.folderName ?? String(localized: "Downloads") }
    private var usesOwn: Bool { list.folder == nil || browser?.config.mobile.downloadsFolder == false }

    // MARK: on their way

    /// - Parameter profile: whose logins it uses; nil for a private tab.
    func begin(_ d: WKDownload, web: WKWebView, profile: String?) {
        let asked = d.originalRequest, url = asked?.url?.absoluteString ?? ""
        // What a page makes up itself can be as long as the file.
        var new = Download(name: "Download", url: url.count < 4000 ? url : "", profile: profile)
        new.asksAgain = (asked?.httpMethod ?? "GET") == "GET"
        list.items.insert(new, at: 0)
        run(new.id, d, web)
    }

    private func run(_ id: UUID, _ d: WKDownload, _ web: WKWebView, file: URL? = nil) {
        live[id] = Live(download: d, web: web, file: file, resumed: file != nil)
        if UIApplication.shared.applicationState == .background { away.insert(id) }
        d.delegate = self
        save()
        count()
    }

    private func count() {
        guard counting == nil else { return }
        counting = Task { [weak self] in
            while let self, !self.live.isEmpty {
                for (id, l) in self.live {
                    guard let i = self.list.items.firstIndex(where: { $0.id == id }) else { continue }
                    let p = l.download.progress
                    if self.list.items[i].got != p.completedUnitCount { self.list.items[i].got = p.completedUnitCount }
                    if p.totalUnitCount > 0, self.list.items[i].size != p.totalUnitCount { self.list.items[i].size = p.totalUnitCount }
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
            self?.counting = nil
        }
    }

    private func id(of d: WKDownload) -> UUID? { live.first { $0.value.download === d }?.key }

    func cancel(_ id: UUID) {
        waiting.remove(id)
        guard let l = live.removeValue(forKey: id) else { return }
        l.download.cancel { [weak self] data in
            guard let self else { return }
            if let data, let file = l.file, self.live[id] == nil, self.item(id)?.state == .failed { self.rest[id] = (data, file) } else { self.discard(l.file) }
        }
        change(id) { ($0.state, $0.problem) = (.failed, String(localized: "Stopped")) }
    }

    func retry(_ id: UUID) {
        guard live[id] == nil, let d = item(id), d.canRetry, let url = URL(string: d.url), let browser else { return }
        waiting.remove(id)
        change(id) { ($0.state, $0.problem, $0.got) = (.running, nil, 0) }
        let data = d.profile.map { browser.engine.store(profile: $0.isEmpty ? "Personal" : $0) } ?? browser.engine.privateDataStore()
        let web = WKWebView(frame: .zero, configuration: browser.engine.configuration(store: data, passkeys: browser.offersPasskeys)), rest = rest.removeValue(forKey: id)
        // Not `await`: a short rest can be there before that returns, and then nobody hears that it finished.
        let go: @MainActor @Sendable (WKDownload) -> Void = { [weak self] again in
            guard let self else { return }
            guard item(id)?.state == .running else {
                discard(rest?.file)
                return again.cancel { _ in }
            }
            Log.line("download", rest == nil ? "starts over" : "goes on")
            run(id, again, web, file: rest?.file)
        }
        if let rest { web.resumeDownload(fromResumeData: rest.data, completionHandler: go) } else { web.startDownload(using: URLRequest(url: url), completionHandler: go) }
    }

    private func cameBack() {
        waiting.forEach { retry($0) }
        waiting = []
        if asksLater { ask() }
    }

    private func discard(_ file: URL?) { if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) } }

    private func failed(_ id: UUID, _ why: String) {
        let file = live.removeValue(forKey: id)?.file
        if rest[id] == nil { discard(file) }
        away.remove(id)
        change(id) { ($0.state, $0.problem) = (.failed, why) }
        feel(.failed)
        browser?.say(item(id).map { "Couldn’t download \($0.name)" } ?? "Couldn’t download the file", action: ("Show", { [weak self] in self?.browser?.sheet = .downloads }))
    }

    private func feel(_ f: Feel) { if UIApplication.shared.applicationState == .active { browser?.feel(f) } }

    // MARK: there

    private func arrived(_ id: UUID, _ file: URL) async {
        guard let name = item(id)?.name else { return }
        var folder = usesOwn ? nil : list.folder, put: DownloadFolder.Placed?
        do {
            do { put = try await Self.place(file, name, folder) } catch where folder != nil {
                // The folder may be gone, or in an iCloud Drive that's off. The file matters more than where it is.
                Log.line("download", "couldn't save to the chosen folder: \((error as NSError).domain) \((error as NSError).code)")
                if case DownloadFolder.Problem.gone = error { (list.folder, list.folderName, list.asked) = (nil, nil, false) }
                folder = nil
                put = try await Self.place(file, name, nil)
            }
        } catch {
            Log.line("download", "couldn't save: \((error as NSError).domain) \((error as NSError).code)")
            return failed(id, (error as NSError).code == NSFileWriteOutOfSpaceError ? String(localized: "This \(UIDevice.current.localizedModel) is full") : String(localized: "Couldn’t save the file"))
        }
        guard let put else { return }
        discard(file)
        away.remove(id)
        if let fresh = put.folder, folder != nil { list.folder = fresh }
        change(id) {
            ($0.name, $0.place, $0.state, $0.problem) = (put.name, put.place, .done, nil)
            $0.size = put.size
        }
        feel(.done)
        browser?.say(folder == nil ? "Saved \(put.name) to Valerie’s folder" : "Saved \(put.name) to \(folderName)", action: ("Open", { [weak self] in self?.preview(id) }))
        if folder == nil, list.folder == nil, !list.asked, browser?.config.mobile.downloadsFolder == true { ask() }
    }

    private static func place(_ file: URL, _ name: String, _ folder: Data?) async throws -> DownloadFolder.Placed {
        try await Task.detached { try DownloadFolder.put(file, as: name, in: folder) }.value
    }

    private func preview(_ id: UUID) {
        Task { if let file = await file(id) { browser?.preview = file } }
    }

    /// The file itself, wherever it is now; nil when it's gone.
    func file(_ id: UUID) async -> URL? {
        guard let d = item(id), d.state == .done else { return nil }
        let found = await Task.detached { DownloadFolder.find(d.name, d.place) }.value
        if found == nil { change(id) { ($0.state, $0.problem, $0.place) = (.failed, String(localized: "The file isn’t there any more"), nil) } }
        return found
    }

    func showInFiles(_ id: UUID) {
        Task {
            guard let path = await file(id)?.path(percentEncoded: true), let url = URL(string: "shareddocuments://" + path) else { return }
            if await !UIApplication.shared.open(url) { Log.line("download", "Files didn't open") }
        }
    }

    func share(_ id: UUID) {
        Task {
            guard let file = await file(id), let top = Self.top else { return }
            top.present(Page.shareSheet([file], from: top.view, browser), animated: true)
        }
    }

    /// Takes it off the list. The file stays, unless you say so.
    func remove(_ id: UUID, withFile: Bool = false) {
        guard let d = item(id) else { return }
        cancel(id)
        if !withFile || d.state != .done { return drop { $0.id == id } }
        Task {
            guard let file = await file(id) else { return drop { $0.id == id } }
            do {
                try await Task.detached { try DownloadFolder.delete(file) }.value
                drop { $0.id == id }
            } catch {
                Log.line("download", "couldn't delete: \((error as NSError).domain) \((error as NSError).code)")
                feel(.failed)
            }
        }
    }

    func clearList() { drop { $0.state != .running } }
    func forgetPrivate() { drop { $0.state != .running && $0.profile == nil } }

    private func drop(_ which: (Download) -> Bool) {
        for d in list.items where which(d) {
            discard(rest.removeValue(forKey: d.id)?.file)
            tries[d.id] = nil
        }
        list.items.removeAll(where: which)
        save()
    }

    // MARK: the folder

    static var top: UIViewController? {
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }?.keyWindow
        guard var top = window?.rootViewController else { return nil }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    /// After the first download, and never again.
    private func ask() {
        guard list.folder == nil, !list.asked else { return asksLater = false }
        guard UIApplication.shared.applicationState == .active, let top = Self.top else { return asksLater = true }
        asksLater = false
        list.asked = true
        save()
        let a = UIAlertController(title: String(localized: "Save to your Downloads folder?"),
                                  message: String(localized: "Choose it once, and Valerie saves everything there. On the next screen, tap Browse (the folder) if you see it, then open Downloads and tap Open. Until then, files are in Valerie’s own folder in the Files app."),
                                  preferredStyle: .alert)
        a.addAction(UIAlertAction(title: String(localized: "Not Now"), style: .cancel))
        let yes = UIAlertAction(title: String(localized: "Choose Folder"), style: .default) { [weak self] _ in self?.chooseFolder() }
        a.addAction(yes)
        a.preferredAction = yes
        top.present(a, animated: true)
    }

    func chooseFolder() {
        let p = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        p.delegate = self
        Self.top?.present(p, animated: true)
    }

    /// Saves there from now on, and brings what's in Valerie's own folder along.
    func use(_ url: URL) async {
        do {
            guard let found = try await Task.detached(operation: { try DownloadFolder.permission(for: url) }).value else { return useOwn() }
            (list.folder, list.folderName, list.asked) = (found.bookmark, found.name, true)
            save()
        } catch {
            Log.line("download", "couldn't keep the chosen folder: \((error as NSError).domain) \((error as NSError).code)")
            feel(.failed)
            browser?.say("Valerie can’t save to that folder")
            return
        }
        for d in list.items.reversed() where d.state == .done && d.place == nil {
            let own = DownloadFolder.own.appending(path: d.name)
            guard FileManager.default.fileExists(atPath: own.path) else { continue }
            do {
                let put = try await Self.place(own, d.name, list.folder)
                change(d.id) { ($0.name, $0.place) = (put.name, put.place) }
            } catch { Log.line("download", "couldn't move a file to the chosen folder: \((error as NSError).domain) \((error as NSError).code)") }
        }
        feel(.done)
        browser?.say("Downloads go to \(folderName) now")
    }

    func useOwn() {
        (list.folder, list.folderName, list.asked) = (nil, nil, true)
        save()
    }

    /// For as long as something is on its way.
    func finish() async { while !live.isEmpty { try? await Task.sleep(for: .milliseconds(300)) } }
}

extension Downloads: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if let url = urls.first { Task { await use(url) } }
    }
}

extension Downloads: WKDownloadDelegate {
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        guard let id = id(of: download) else { return nil }
        if let l = live[id], l.resumed { return l.file }
        let name = DownloadList.fileName(suggestedFilename)
        change(id) { ($0.name, $0.size) = (name, max(0, response.expectedContentLength)) }
        // Otherwise the site's error page would be saved under the file's name.
        if let code = (response as? HTTPURLResponse)?.statusCode, code >= 400 {
            failed(id, code == 401 || code == 403 ? String(localized: "The site didn’t allow it") : code == 404 || code == 410 ? String(localized: "The site doesn’t have it any more") : String(localized: "The site answered with error \(code)"))
            return nil
        }
        let folder = arriving.appending(path: UUID().uuidString)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
            Log.line("download", "no room to download to: \((error as NSError).domain) \((error as NSError).code)")
            failed(id, String(localized: "Couldn’t save the file"))
            return nil
        }
        let file = folder.appending(path: name)
        live[id]?.file = file
        browser?.say("Downloading \(name)", action: ("Show", { [weak self] in self?.browser?.sheet = .downloads }))
        return file
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let id = id(of: download), let l = live[id] else { return }
        // Still among the running ones until it has its place, so that the app gets the time for it.
        Task {
            if let file = l.file, FileManager.default.fileExists(atPath: file.path) { await arrived(id, file) } else { failed(id, String(localized: "Couldn’t save the file")) }
            live[id] = nil
        }
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        guard let id = id(of: download), let l = live[id] else { return }
        let e = error as NSError
        let place = switch UIApplication.shared.applicationState { case .active: "in the app"; case .inactive: "at the edge of the app"; default: "in the background" }
        Log.line("download", "failed \(place)\(away.contains(id) ? ", was away" : ""): \(e.domain) \(e.code)\(resumeData == nil ? "" : ", can go on from there")")
        if let resumeData, let file = l.file { rest[id] = (resumeData, file) }
        // A lost connection, anything while the app was away, or a rest that the site no longer gives: not the person's to fix.
        // An iPhone Duo doesn't always say that the app is away.
        let cut = e.domain == NSURLErrorDomain && (e.code == NSURLErrorNetworkConnectionLost || away.contains(id) && e.code != NSURLErrorCancelled)
        if cut || l.resumed, tries[id, default: 0] < 3, let d = item(id), d.asksAgain, d.url.hasPrefix("http") {
            tries[id, default: 0] += 1
            live[id] = nil
            if rest[id] == nil { discard(l.file) }
            away.remove(id)
            change(id) { ($0.state, $0.problem) = (.failed, String(localized: "Goes on when you’re back in Valerie")) }
            if UIApplication.shared.applicationState == .background { waiting.insert(id) } else { retry(id) }
            return
        }
        failed(id, e.domain == NSURLErrorDomain && [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut].contains(e.code) ? String(localized: "The connection was lost") : String(localized: "It didn’t arrive"))
    }
}

/// Everything that touches the files, away from the main thread: a folder in iCloud Drive can take its time.
nonisolated enum DownloadFolder {
    enum Problem: Error { case gone }
    /// `folder`: a newer bookmark, when the system asks for one. `place`: nil in Valerie's own folder.
    struct Placed: Sendable { var name: String; var place: Data?; var folder: Data?; var size: Int64 }

    /// Valerie's own folder in Files.
    static let own = URL.documentsDirectory

    static func put(_ file: URL, as name: String, in folder: Data?) throws -> Placed {
        guard let folder else {
            let at = try move(file, name, own)
            return Placed(name: at.lastPathComponent, size: size(at))
        }
        var stale = false
        let url: URL
        do { url = try URL(resolvingBookmarkData: folder, bookmarkDataIsStale: &stale) } catch { throw Problem.gone }
        let open = url.startAccessingSecurityScopedResource()
        defer { if open { url.stopAccessingSecurityScopedResource() } }
        var isFolder: ObjCBool = false
        // A deleted folder is found in the bin for a month.
        guard !url.path.contains("/.Trash/"), FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue else { throw Problem.gone }
        let at = try move(file, name, url)
        return Placed(name: at.lastPathComponent, place: try? at.bookmarkData(), folder: stale ? try? url.bookmarkData() : nil, size: size(at))
    }

    private static func size(_ file: URL) -> Int64 { Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }

    private static func move(_ file: URL, _ name: String, _ folder: URL) throws -> URL {
        for _ in 0..<20 {
            let to = folder.appending(path: DownloadList.free(name) { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) })
            var refused: NSError?, problem: (any Error)?
            NSFileCoordinator().coordinate(writingItemAt: to, options: [], error: &refused) { at in
                do { try FileManager.default.moveItem(at: file, to: at) } catch { problem = error }
            }
            guard let e = refused ?? problem else { return to }
            // Another download took the name meanwhile.
            if (e as? CocoaError)?.code != .fileWriteFileExists { throw e }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// Ready to read for as long as the app runs.
    static func find(_ name: String, _ place: Data?) -> URL? {
        var stale = false, url = own.appending(path: name)
        if let place {
            guard let u = try? URL(resolvingBookmarkData: place, bookmarkDataIsStale: &stale) else { return nil }
            url = u
            _ = url.startAccessingSecurityScopedResource()
        }
        guard !url.path.contains("/.Trash/"), FileManager.default.fileExists(atPath: url.path) else { return nil }
        // iCloud Drive may have to fetch it first.
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: nil) { _ in }
        return url
    }

    static func delete(_ file: URL) throws {
        var refused: NSError?, problem: (any Error)?
        NSFileCoordinator().coordinate(writingItemAt: file, options: .forDeleting, error: &refused) { at in
            do { try FileManager.default.removeItem(at: at) } catch { problem = error }
        }
        if let e = refused ?? problem { throw e }
    }

    /// nil when it's Valerie's own folder, which needs none.
    static func permission(for url: URL) throws -> (bookmark: Data, name: String)? {
        if url.resolvingSymlinksInPath().path == own.resolvingSymlinksInPath().path { return nil }
        let open = url.startAccessingSecurityScopedResource()
        defer { if open { url.stopAccessingSecurityScopedResource() } }
        let name = (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName ?? url.lastPathComponent
        return (try url.bookmarkData(), name)
    }
}
#endif

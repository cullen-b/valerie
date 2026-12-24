#if canImport(UIKit)
import SafariServices
import SwiftUI
import UniformTypeIdentifiers
import ValerieCore

/// Takes along what you had in another browser: you pick the file it made, see what's in it, and choose what comes in.
struct ImportView: View {
    private enum Part: CaseIterable { case bookmarks, readingList, history, passwords }
    private struct Done { var added: [(part: Part, count: Int)] = [], logins = Logins.Added(), left = 0 }

    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var picking = false
    @State private var reading = false
    @State private var trouble: String?
    @State private var found: BrowserExport?
    @State private var wanted = Set(Part.allCases)
    @State private var space = ""
    @State private var vault = ""
    @State private var done: Done?

    var body: some View {
        Form {
            if let done { result(done) } else if let found { choices(found) } else { start }
        }
        .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
        .navigationTitle("Import").navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.zip, .html, .commaSeparatedText, .json, .plainText]) { if let file = try? $0.get() { read(file) } }
    }

    // MARK: picking the file

    @ViewBuilder private var start: some View {
        if #available(iOS 26, *) {
            Section {
                Button("Export from Safari…") {
                    SFSafariSettings.openExportBrowsingDataSettings { problem in
                        if problem != nil { trouble = String(localized: "Safari’s export didn’t open. In the Settings app, tap Apps, Safari, Export.") }
                    }
                }
            } footer: { Text("Opens Settings, where Safari puts your bookmarks, history and passwords in one .zip file. Then come back and choose it here.") }
            .listRowBackground(look.tile)
        }
        Section {
            Button(action: choose) { HStack { Text("Choose File…"); Spacer(); if reading { ProgressView() } } }.disabled(reading).accessibilityIdentifier("import-choose")
        } footer: {
            if let trouble { Text(verbatim: trouble).foregroundStyle(.red) } else {
                Text("The .zip file from Safari, or bookmarks (.html) and passwords (.csv) that another browser saved, here or on a computer.")
            }
        }
        .listRowBackground(look.tile)
    }

    private func choose() {
        #if DEBUG
        // Tests can't work the system's file list.
        if let f = ProcessInfo.processInfo.environment["VALERIE_IMPORT"] { return read(URL(filePath: f)) }
        #endif
        picking = true
    }

    private func read(_ file: URL) {
        (reading, trouble) = (true, nil)
        Task {
            defer { reading = false }
            do {
                found = try await Task.detached(priority: .userInitiated) {
                    let opened = file.startAccessingSecurityScopedResource()
                    defer { if opened { file.stopAccessingSecurityScopedResource() } }
                    guard ((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) <= 100 << 20 else { throw ImportProblem.tooBig }
                    return try BrowserExport(Data(contentsOf: file))
                }.value
                wanted = Set(Part.allCases)
                space = (browser.space.kind == .private ? spaces.first : browser.space.name) ?? ""
                vault = browser.config.logins.vaults(of: browser.profile(of: browser.space))[0]
            } catch {
                trouble = (error as? ImportProblem)?.errorDescription ?? String(localized: "The file can’t be opened.")
                browser.feel(.failed)
            }
        }
    }

    // MARK: what's in it

    private var spaces: [String] { browser.state.spaces.filter { $0.kind != .private }.map(\.name) }

    private func count(_ p: Part, _ e: BrowserExport) -> Int {
        switch p {
        case .bookmarks: spaces.isEmpty ? 0 : e.bookmarkCount
        case .readingList: browser.config.mobile.readingList ? e.readingList.count : 0
        case .history: e.history.count
        case .passwords: browser.config.logins.enabled ? e.passwords.count : 0
        }
    }

    private func name(_ p: Part) -> LocalizedStringKey {
        switch p { case .bookmarks: "Bookmarks"; case .readingList: "Reading List"; case .history: "History"; case .passwords: "Passwords" }
    }

    @ViewBuilder private func choices(_ e: BrowserExport) -> some View {
        let there = Part.allCases.filter { count($0, e) > 0 }, chosen = there.filter(wanted.contains)
        Section {
            if there.isEmpty { Text("Nothing in this file fits Valerie on this \(UIDevice.current.localizedModel).").foregroundStyle(look.dim) }
            ForEach(there, id: \.self) { p in
                Toggle(isOn: Binding(get: { wanted.contains(p) }, set: { if $0 { wanted.insert(p) } else { wanted.remove(p) } })) {
                    HStack {
                        Text(name(p)).foregroundStyle(look.text)
                        Spacer(minLength: 8)
                        Text(count(p, e), format: .number).monospacedDigit().foregroundStyle(look.dim)
                    }
                }
            }
        } header: { Text("In This File").textCase(nil) } footer: {
            if !e.unread.isEmpty { Text("These couldn’t be read: \(e.unread.formatted(.list(type: .and)))") }
        }
        .listRowBackground(look.tile)

        if chosen.contains(.bookmarks) {
            Section {
                Picker("Space", selection: $space) { ForEach(spaces, id: \.self) { Text(verbatim: $0).tag($0) } }
            } footer: {
                if browser.sync.isOn, browser.state.spaces.first(where: { $0.name == space })?.kind == .shared {
                    Text("Your bookmarks go in a folder there, on your other devices too.")
                } else {
                    Text("Your bookmarks go in a folder there.")
                }
            }
            .listRowBackground(look.tile)
        }
        if chosen.contains(.passwords) {
            Section {
                if browser.config.logins.vaults.count > 1 { Picker("Vault", selection: $vault) { ForEach(browser.config.logins.vaults, id: \.self) { Text(verbatim: $0).tag($0) } } }
            } footer: { Text("Passwords that you already saved in Valerie, here or on a device that you sync with, stay as they are.") }
            .listRowBackground(look.tile)
        }
        Section {
            Button("Import") { bring(e, chosen) }.fontWeight(.semibold).disabled(chosen.isEmpty).accessibilityIdentifier("import-go")
            Button("Choose Another File…") { found = nil }
        }
        .listRowBackground(look.tile)
    }

    private func bring(_ e: BrowserExport, _ parts: [Part]) {
        var out = Done()
        // First what can fail: then nothing else has come in yet when you try again.
        if parts.contains(.passwords) {
            guard let logins = browser.logins.change({ try browser.logins.logins.add(e.passwords, vault: vault) }) else { return }
            out.logins = logins
            out.added.append((.passwords, logins.new))
        }
        if parts.contains(.bookmarks), let i = browser.state.spaces.firstIndex(where: { $0.kind != .private && $0.name == space }) {
            var bookmarks = (added: 0, left: 0)
            browser.edit { bookmarks = $0.addBookmarks(e.bookmarks, named: String(localized: "Imported Bookmarks"), in: i) }
            out.added.append((.bookmarks, bookmarks.added))
            out.left = bookmarks.left
        }
        if parts.contains(.readingList) { out.added.append((.readingList, browser.readingList.add(e.readingList))) }
        if parts.contains(.history) { out.added.append((.history, browser.addHistory(e.history))) }
        out.added = Part.allCases.compactMap { p in out.added.first { $0.part == p } }
        browser.feel(.done)
        withAnimation(Motion.move) { done = out }
    }

    // MARK: what came of it

    @ViewBuilder private func result(_ d: Done) -> some View {
        Section {
            ForEach(d.added, id: \.part) { a in
                LabeledContent { Text(a.count, format: .number).monospacedDigit() } label: { Text(name(a.part)).foregroundStyle(look.text) }
            }
        } header: { Text("Added").textCase(nil) } footer: {
            if d.added.contains(where: { $0.part == .bookmarks && $0.count > 0 }) { Text("Your bookmarks are in the folder Imported Bookmarks in \(space).") }
        }
        .listRowBackground(look.tile).accessibilityIdentifier("import-result")

        let notes = notes(d)
        if !notes.isEmpty {
            Section { ForEach(notes, id: \.self) { Text(verbatim: $0).foregroundStyle(look.text) } } header: { Text("Good to Know").textCase(nil) }.listRowBackground(look.tile)
        }
        Section { Button("Import Another File") { (found, done) = (nil, nil) } }.listRowBackground(look.tile)
    }

    private func notes(_ d: Done) -> [String] {
        guard let e = found else { return [] }
        var out: [String] = []
        if d.left > 0 { out.append(String(localized: "Valerie takes \(BrowserState.mostBookmarks) bookmarks at a time, so \(d.left) stayed out. Import the same file again for the rest.")) }
        if !e.unread.isEmpty { out.append(String(localized: "Files that couldn’t be read: \(e.unread.formatted(.list(type: .and)))")) }
        guard d.added.contains(where: { $0.part == .passwords }) else { return out }
        if d.logins.different > 0 { out.append(String(localized: "Passwords that differ from the ones you have here, which stayed as they are: \(d.logins.different)")) }
        if e.withoutSite > 0 { out.append(String(localized: "Passwords without a website, which stayed out: \(e.withoutSite)")) }
        if e.codes > 0 { out.append(String(localized: "Logins that also make one-time codes: \(e.codes). The codes didn’t come along, so keep them where they are.")) }
        if e.skipped > 0 { out.append(String(localized: "Lines with something wrong in them, which stayed out: \(e.skipped)")) }
        if e.notes > 0 { out.append(String(localized: "Notes kept with a password, which stayed in the file: \(e.notes)")) }
        out.append(String(localized: "Anybody who opens the file can read your passwords. Delete it once you have everything you need from it."))
        return out
    }
}
#endif
#if canImport(UIKit)
import SafariServices
import SwiftUI
import UniformTypeIdentifiers
import ValerieCore

/// Takes along what you had in another browser: you pick the file it made, see what's in it, and choose what comes in.
struct ImportView: View {
    private enum Part: CaseIterable { case bookmarks, readingList, history, passwords }
    private struct Done { var added: [(part: Part, count: Int)] = [], logins = Logins.Added(), left = 0 }

    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var picking = false
    @State private var reading = false
    @State private var trouble: String?
    @State private var found: BrowserExport?
    @State private var wanted = Set(Part.allCases)
    @State private var space = ""
    @State private var vault = ""
    @State private var done: Done?

    var body: some View {
        Form {
            if let done { result(done) } else if let found { choices(found) } else { start }
        }
        .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
        .navigationTitle("Import").navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.zip, .html, .commaSeparatedText, .json, .plainText]) { if let file = try? $0.get() { read(file) } }
    }

    // MARK: picking the file

    @ViewBuilder private var start: some View {
        if #available(iOS 26, *) {
            Section {
                Button("Export from Safari…") {
                    SFSafariSettings.openExportBrowsingDataSettings { problem in
                        if problem != nil { trouble = String(localized: "Safari’s export didn’t open. In the Settings app, tap Apps, Safari, Export.") }
                    }
                }
            } footer: { Text("Opens Settings, where Safari puts your bookmarks, history and passwords in one .zip file. Then come back and choose it here.") }
            .listRowBackground(look.tile)
        }
        Section {
            Button(action: choose) { HStack { Text("Choose File…"); Spacer(); if reading { ProgressView() } } }.disabled(reading).accessibilityIdentifier("import-choose")
        } footer: {
            if let trouble { Text(verbatim: trouble).foregroundStyle(.red) } else {
                Text("The .zip file from Safari, or bookmarks (.html) and passwords (.csv) that another browser saved, here or on a computer.")
            }
        }
        .listRowBackground(look.tile)
    }

    private func choose() {
        #if DEBUG
        // Tests can't work the system's file list.
        if let f = ProcessInfo.processInfo.environment["VALERIE_IMPORT"] { return read(URL(filePath: f)) }
        #endif
        picking = true
    }

    private func read(_ file: URL) {
        (reading, trouble) = (true, nil)
        Task {
            defer { reading = false }
            do {
                found = try await Task.detached(priority: .userInitiated) {
                    let opened = file.startAccessingSecurityScopedResource()
                    defer { if opened { file.stopAccessingSecurityScopedResource() } }
                    guard ((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) <= 100 << 20 else { throw ImportProblem.tooBig }
                    return try BrowserExport(Data(contentsOf: file))
                }.value
                wanted = Set(Part.allCases)
                space = (browser.space.kind == .private ? spaces.first : browser.space.name) ?? ""
                vault = browser.config.logins.vaults(of: browser.profile(of: browser.space))[0]
            } catch {
                trouble = (error as? ImportProblem)?.errorDescription ?? String(localized: "The file can’t be opened.")
                browser.feel(.failed)
            }
        }
    }

    // MARK: what's in it

    private var spaces: [String] { browser.state.spaces.filter { $0.kind != .private }.map(\.name) }

    private func count(_ p: Part, _ e: BrowserExport) -> Int {
        switch p {
        case .bookmarks: spaces.isEmpty ? 0 : e.bookmarkCount
        case .readingList: browser.config.mobile.readingList ? e.readingList.count : 0
        case .history: e.history.count
        case .passwords: browser.config.logins.enabled ? e.passwords.count : 0
        }
    }

    private func name(_ p: Part) -> LocalizedStringKey {
        switch p { case .bookmarks: "Bookmarks"; case .readingList: "Reading List"; case .history: "History"; case .passwords: "Passwords" }
    }

    @ViewBuilder private func choices(_ e: BrowserExport) -> some View {
        let there = Part.allCases.filter { count($0, e) > 0 }, chosen = there.filter(wanted.contains)
        Section {
            if there.isEmpty { Text("Nothing in this file fits Valerie on this \(UIDevice.current.localizedModel).").foregroundStyle(look.dim) }
            ForEach(there, id: \.self) { p in
                Toggle(isOn: Binding(get: { wanted.contains(p) }, set: { if $0 { wanted.insert(p) } else { wanted.remove(p) } })) {
                    HStack {
                        Text(name(p)).foregroundStyle(look.text)
                        Spacer(minLength: 8)
                        Text(count(p, e), format: .number).monospacedDigit().foregroundStyle(look.dim)
                    }
                }
            }
        } header: { Text("In This File").textCase(nil) } footer: {
            if !e.unread.isEmpty { Text("These couldn’t be read: \(e.unread.formatted(.list(type: .and)))") }
        }
        .listRowBackground(look.tile)

        if chosen.contains(.bookmarks) {
            Section {
                Picker("Space", selection: $space) { ForEach(spaces, id: \.self) { Text(verbatim: $0).tag($0) } }
            } footer: {
                if browser.sync.isOn, browser.state.spaces.first(where: { $0.name == space })?.kind == .shared {
                    Text("Your bookmarks go in a folder there, on your other devices too.")
                } else {
                    Text("Your bookmarks go in a folder there.")
                }
            }
            .listRowBackground(look.tile)
        }
        if chosen.contains(.passwords) {
            Section {
                if browser.config.logins.vaults.count > 1 { Picker("Vault", selection: $vault) { ForEach(browser.config.logins.vaults, id: \.self) { Text(verbatim: $0).tag($0) } } }
            } footer: { Text("Passwords that you already saved in Valerie, here or on a device that you sync with, stay as they are.") }
            .listRowBackground(look.tile)
        }
        Section {
            Button("Import") { bring(e, chosen) }.fontWeight(.semibold).disabled(chosen.isEmpty).accessibilityIdentifier("import-go")
            Button("Choose Another File…") { found = nil }
        }
        .listRowBackground(look.tile)
    }

    private func bring(_ e: BrowserExport, _ parts: [Part]) {
        var out = Done()
        // First what can fail: then nothing else has come in yet when you try again.
        if parts.contains(.passwords) {
            guard let logins = browser.logins.change({ try browser.logins.logins.add(e.passwords, vault: vault) }) else { return }
            out.logins = logins
            out.added.append((.passwords, logins.new))
        }
        if parts.contains(.bookmarks), let i = browser.state.spaces.firstIndex(where: { $0.kind != .private && $0.name == space }) {
            var bookmarks = (added: 0, left: 0)
            browser.edit { bookmarks = $0.addBookmarks(e.bookmarks, named: String(localized: "Imported Bookmarks"), in: i) }
            out.added.append((.bookmarks, bookmarks.added))
            out.left = bookmarks.left
        }
        if parts.contains(.readingList) { out.added.append((.readingList, browser.readingList.add(e.readingList))) }
        if parts.contains(.history) { out.added.append((.history, browser.addHistory(e.history))) }
        out.added = Part.allCases.compactMap { p in out.added.first { $0.part == p } }
        browser.feel(.done)
        withAnimation(Motion.move) { done = out }
    }

    // MARK: what came of it

    @ViewBuilder private func result(_ d: Done) -> some View {
        Section {
            ForEach(d.added, id: \.part) { a in
                LabeledContent { Text(a.count, format: .number).monospacedDigit() } label: { Text(name(a.part)).foregroundStyle(look.text) }
            }
        } header: { Text("Added").textCase(nil) } footer: {
            if d.added.contains(where: { $0.part == .bookmarks && $0.count > 0 }) { Text("Your bookmarks are in the folder Imported Bookmarks in \(space).") }
        }
        .listRowBackground(look.tile).accessibilityIdentifier("import-result")

        let notes = notes(d)
        if !notes.isEmpty {
            Section { ForEach(notes, id: \.self) { Text(verbatim: $0).foregroundStyle(look.text) } } header: { Text("Good to Know").textCase(nil) }.listRowBackground(look.tile)
        }
        Section { Button("Import Another File") { (found, done) = (nil, nil) } }.listRowBackground(look.tile)
    }

    private func notes(_ d: Done) -> [String] {
        guard let e = found else { return [] }
        var out: [String] = []
        if d.left > 0 { out.append(String(localized: "Valerie takes \(BrowserState.mostBookmarks) bookmarks at a time, so \(d.left) stayed out. Import the same file again for the rest.")) }
        if !e.unread.isEmpty { out.append(String(localized: "Files that couldn’t be read: \(e.unread.formatted(.list(type: .and)))")) }
        guard d.added.contains(where: { $0.part == .passwords }) else { return out }
        if d.logins.different > 0 { out.append(String(localized: "Passwords that differ from the ones you have here, which stayed as they are: \(d.logins.different)")) }
        if e.withoutSite > 0 { out.append(String(localized: "Passwords without a website, which stayed out: \(e.withoutSite)")) }
        if e.codes > 0 { out.append(String(localized: "Logins that also make one-time codes: \(e.codes). The codes didn’t come along, so keep them where they are.")) }
        if e.skipped > 0 { out.append(String(localized: "Lines with something wrong in them, which stayed out: \(e.skipped)")) }
        if e.notes > 0 { out.append(String(localized: "Notes kept with a password, which stayed in the file: \(e.notes)")) }
        out.append(String(localized: "Anybody who opens the file can read your passwords. Delete it once you have everything you need from it."))
        return out
    }
}
#endif

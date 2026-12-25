#if canImport(UIKit)
import QuickLook
import SwiftUI
import UniformTypeIdentifiers
import ValerieCore

/// The files you downloaded and the ones on their way, by itself or inside Settings.
struct DownloadsView: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var preview: URL?

    var body: some View {
        let downloads = browser.downloads
        Form {
            Section {
                if browser.config.mobile.downloadsFolder {
                    Button { downloads.chooseFolder() } label: {
                        LabeledContent("Save To") { Text(verbatim: downloads.folderName) }.foregroundStyle(look.text)
                    }
                    .accessibilityHint("Chooses another folder")
                    if downloads.list.folder != nil { Button("Use Valerie’s Folder") { downloads.useOwn() } }
                } else {
                    LabeledContent("Save To") { Text(verbatim: downloads.folderName) }
                }
            } footer: {
                if downloads.list.folder == nil, browser.config.mobile.downloadsFolder {
                    Text("To save to your Downloads folder, tap Save To, then Browse (the folder) if you see it, open Downloads and tap Open. iOS needs you to choose it once.")
                }
            }
            .listRowBackground(look.tile)

            Section {
                if downloads.list.items.isEmpty { Text("Files you download show up here.").foregroundStyle(look.dim) }
                ForEach(downloads.list.items) { d in DownloadRow(download: d, preview: $preview) }
            }
            .listRowBackground(look.tile)

            if downloads.list.items.contains(where: { $0.state != .running }) {
                Section {
                    Button("Clear List") { withAnimation(Motion.move) { downloads.clearList() } }
                } footer: { Text("The files stay where they are.") }
                .listRowBackground(look.tile)
            }
        }
        .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
        .navigationTitle("Downloads").navigationBarTitleDisplayMode(.inline)
        .quickLookPreview($preview)
    }
}

/// The list on its own, from a page's menu or a message.
struct DownloadsSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            DownloadsView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .presentationBackground { Backdrop().ignoresSafeArea() }
    }
}

private struct DownloadRow: View {
    var download: Download
    @Binding var preview: URL?
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let d = download, downloads = browser.downloads
        HStack(spacing: 12) {
            Button { if d.state == .done { Task { preview = await downloads.file(d.id) } } } label: {
                HStack(spacing: 12) {
                    Image(systemName: symbol).font(.title3).foregroundStyle(d.state == .failed ? look.dim : look.accentText).frame(width: 28).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: d.name).lineLimit(1).truncationMode(.middle).foregroundStyle(look.text)
                        if d.state == .running, d.size > 0 { ProgressView(value: min(1, Double(d.got) / Double(d.size))) }
                        Text(verbatim: detail).font(.footnote).monospacedDigit().foregroundStyle(look.dim)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .disabled(d.state != .done)
            .accessibilityIdentifier("download-\(d.name)")
            switch d.state {
            case .running: action("Stop", "xmark") { downloads.cancel(d.id) }
            case .failed where d.canRetry: action("Try Again", "arrow.clockwise") { downloads.retry(d.id) }
            default: EmptyView()
            }
        }
        .buttonStyle(.borderless)
        .contextMenu {
            if d.state == .done {
                Button("Share…", systemImage: "square.and.arrow.up") { downloads.share(d.id) }
                Button("Show in Files", systemImage: "folder") { downloads.showInFiles(d.id) }
            }
            if d.url.hasPrefix("http") { Button("Copy Link", systemImage: "doc.on.doc") { browser.copy(d.url) } }
            Button("Remove from List", systemImage: "minus.circle") { downloads.remove(d.id) }
            if d.state == .done { Button("Delete File", systemImage: "trash", role: .destructive) { downloads.remove(d.id, withFile: true) } }
        }
        .swipeActions(allowsFullSwipe: false) {
            if d.state == .done { Button("Delete File", role: .destructive) { downloads.remove(d.id, withFile: true) } }
            Button("Remove") { downloads.remove(d.id) }.tint(.gray)
        }
    }

    private func action(_ name: LocalizedStringKey, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).target() }.foregroundStyle(look.accentText).accessibilityLabel(name)
    }

    private var detail: String {
        let d = download
        func bytes(_ n: Int64) -> String { n.formatted(.byteCount(style: .file)) }
        return switch d.state {
        case .running: d.size > 0 ? String(localized: "\(bytes(d.got)) of \(bytes(d.size))") : d.got > 0 ? bytes(d.got) : String(localized: "Starting")
        case .failed: d.problem ?? String(localized: "It didn’t arrive")
        case .done: Routing.site(d.url).isEmpty ? bytes(d.size) : String(localized: "\(bytes(d.size)) from \(Routing.site(d.url))")
        }
    }

    private var symbol: String {
        if download.state == .failed { return "exclamationmark.circle" }
        guard let t = UTType(filenameExtension: (download.name as NSString).pathExtension) else { return "doc" }
        if t.conforms(to: .image) { return "photo" }
        if t.conforms(to: .audio) { return "music.note" }
        if t.conforms(to: .audiovisualContent) { return "film" }
        if t.conforms(to: .archive) { return "doc.zipper" }
        return t.conforms(to: .text) || t.conforms(to: .pdf) ? "doc.text" : "doc"
    }
}
#endif

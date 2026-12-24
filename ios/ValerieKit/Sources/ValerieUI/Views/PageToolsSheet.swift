#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// What you can do with the page and its site, in the order of `mobile.page_tools`.
struct PageToolsSheet: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if let page = browser.activePage, let id = browser.activeTab {
                    Section { ForEach(browser.pageTools.filter { !Self.switches.contains($0) }, id: \.self) { row($0, page) } }.listRowBackground(look.tile)
                    let switches = browser.pageTools.filter(Self.switches.contains)
                    if !switches.isEmpty, let site = page.site {
                        Section { ForEach(switches, id: \.self) { toggle($0, page, site, id) } } header: { Text(verbatim: site).textCase(nil) } footer: { Text("Kept for this site on this \(UIDevice.current.localizedModel).") }
                            .listRowBackground(look.tile)
                    }
                }
            }
            .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
            .navigationTitle("Page Tools").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .presentationBackground { Backdrop().ignoresSafeArea() }
    }

    private static let switches: [MobileConfig.PageTool] = [.textSize, .darkPage, .adBlocking, .desktopSite]

    @ViewBuilder private func row(_ t: MobileConfig.PageTool, _ page: Page) -> some View {
        switch t {
        case .reader: button("Reader", "text.page") { browser.openReader() }
        case .readLater: button("Read Later", "eyeglasses") { browser.readLater() }
        case .translate: button(page.translated ? "Show Original" : "Translate", "translate") { browser.translatePage() }
        case .askPage: button("Ask About This Page", "bubble.left.and.text.bubble.right") { browser.askPage() }
        case .sendTab: button("Send to Another Device", "iphone.and.arrow.forward") { browser.sendTab() }
        case .extensions: button("Extensions", "puzzlepiece.extension") { browser.run(.extensions) }
        case .print: button("Print", "printer") { browser.printPage() }
        case .savePDF: button("Save as PDF", "doc.richtext") { browser.savePDF() }
        case .textSize, .darkPage, .adBlocking, .desktopSite: EmptyView()
        }
    }

    @ViewBuilder private func toggle(_ t: MobileConfig.PageTool, _ page: Page, _ site: String, _ id: TabID) -> some View {
        switch t {
        case .textSize:
            let size = Int(browser.textSize(on: site))
            HStack {
                Text("Text Size")
                Spacer()
                step("textformat.size.smaller", "Smaller text", -1).disabled(size <= 50)
                Button { browser.resizeText(0) } label: { Text(verbatim: "\(size)%").monospacedDigit().frame(minWidth: 52, minHeight: 44) }
                    .accessibilityLabel("Text size \(size) percent").accessibilityHint("Back to the usual size").accessibilityIdentifier("text-size")
                step("textformat.size.larger", "Bigger text", 1).disabled(size >= 300)
            }
            .buttonStyle(.borderless)
        case .darkPage: Toggle("Dark Page", isOn: Binding(get: { browser.wantsDark(site) }, set: { browser.setDark($0) }))
        case .adBlocking: Toggle("Block Ads and Trackers", isOn: Binding(get: { browser.blocksAds(on: page.web.url?.host()) }, set: { browser.setBlocking($0) }))
        case .desktopSite: Toggle("Desktop Site", isOn: Binding(get: { browser.state.tabs[id]?.desktopSite == true }, set: { browser.setDesktopSite($0, for: id) }))
        default: EmptyView()
        }
    }

    private func step(_ symbol: String, _ name: LocalizedStringKey, _ by: Int) -> some View {
        Button { browser.resizeText(by) } label: { Image(systemName: symbol).font(.system(size: 17, weight: .medium)).target() }.accessibilityLabel(name)
    }

    /// What it starts may bring a sheet of its own, which has to wait until this one is gone.
    private func button(_ title: LocalizedStringKey, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button {
            dismiss()
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                run()
            }
        } label: { Label { Text(title).foregroundStyle(look.text) } icon: { Image(systemName: symbol).foregroundStyle(look.accentText) } }
    }
}
#endif
#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// What you can do with the page and its site, in the order of `mobile.page_tools`.
struct PageToolsSheet: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if let page = browser.activePage, let id = browser.activeTab {
                    Section { ForEach(browser.pageTools.filter { !Self.switches.contains($0) }, id: \.self) { row($0, page) } }.listRowBackground(look.tile)
                    let switches = browser.pageTools.filter(Self.switches.contains)
                    if !switches.isEmpty, let site = page.site {
                        Section { ForEach(switches, id: \.self) { toggle($0, page, site, id) } } header: { Text(verbatim: site).textCase(nil) } footer: { Text("Kept for this site on this \(UIDevice.current.localizedModel).") }
                            .listRowBackground(look.tile)
                    }
                }
            }
            .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
            .navigationTitle("Page Tools").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .presentationBackground { Backdrop().ignoresSafeArea() }
    }

    private static let switches: [MobileConfig.PageTool] = [.textSize, .darkPage, .adBlocking, .desktopSite]

    @ViewBuilder private func row(_ t: MobileConfig.PageTool, _ page: Page) -> some View {
        switch t {
        case .reader: button("Reader", "text.page") { browser.openReader() }
        case .readLater: button("Read Later", "eyeglasses") { browser.readLater() }
        case .translate: button(page.translated ? "Show Original" : "Translate", "translate") { browser.translatePage() }
        case .askPage: button("Ask About This Page", "bubble.left.and.text.bubble.right") { browser.askPage() }
        case .sendTab: button("Send to Another Device", "iphone.and.arrow.forward") { browser.sendTab() }
        case .print: button("Print", "printer") { browser.printPage() }
        case .savePDF: button("Save as PDF", "doc.richtext") { browser.savePDF() }
        case .textSize, .darkPage, .adBlocking, .desktopSite: EmptyView()
        }
    }

    @ViewBuilder private func toggle(_ t: MobileConfig.PageTool, _ page: Page, _ site: String, _ id: TabID) -> some View {
        switch t {
        case .textSize:
            let size = Int(browser.textSize(on: site))
            HStack {
                Text("Text Size")
                Spacer()
                step("textformat.size.smaller", "Smaller text", -1).disabled(size <= 50)
                Button { browser.resizeText(0) } label: { Text(verbatim: "\(size)%").monospacedDigit().frame(minWidth: 52, minHeight: 44) }
                    .accessibilityLabel("Text size \(size) percent").accessibilityHint("Back to the usual size").accessibilityIdentifier("text-size")
                step("textformat.size.larger", "Bigger text", 1).disabled(size >= 300)
            }
            .buttonStyle(.borderless)
        case .darkPage: Toggle("Dark Page", isOn: Binding(get: { browser.wantsDark(site) }, set: { browser.setDark($0) }))
        case .adBlocking: Toggle("Block Ads and Trackers", isOn: Binding(get: { browser.blocksAds(on: page.web.url?.host()) }, set: { browser.setBlocking($0) }))
        case .desktopSite: Toggle("Desktop Site", isOn: Binding(get: { browser.state.tabs[id]?.desktopSite == true }, set: { browser.setDesktopSite($0, for: id) }))
        default: EmptyView()
        }
    }

    private func step(_ symbol: String, _ name: LocalizedStringKey, _ by: Int) -> some View {
        Button { browser.resizeText(by) } label: { Image(systemName: symbol).font(.system(size: 17, weight: .medium)).target() }.accessibilityLabel(name)
    }

    /// What it starts may bring a sheet of its own, which has to wait until this one is gone.
    private func button(_ title: LocalizedStringKey, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button {
            dismiss()
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                run()
            }
        } label: { Label { Text(title).foregroundStyle(look.text) } icon: { Image(systemName: symbol).foregroundStyle(look.accentText) } }
    }
}
#endif

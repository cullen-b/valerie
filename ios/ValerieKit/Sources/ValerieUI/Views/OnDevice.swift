#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// What the filter hides on the page you're on, above the bar and gone with it.
struct FilterPill: View {
    var bottom: CGFloat
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let page = browser.activePage
        VStack {
            Spacer()
            if let f = page?.filter, page?.problem == nil {
                HStack(spacing: 0) {
                    Button { browser.filterPage() } label: {
                        HStack(spacing: 10) {
                            Group {
                                if f.state == .working { ProgressView().controlSize(.small) } else { Image(systemName: "line.3.horizontal.decrease").font(.system(size: 15, weight: .semibold)) }
                            }
                            .frame(width: 20).foregroundStyle(look.accentText)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(verbatim: f.typed).font(.subheadline.weight(.medium)).lineLimit(1)
                                words(f).font(.caption).monospacedDigit().foregroundStyle(look.dim).lineLimit(1).contentTransition(.numericText())
                            }
                        }
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.press).accessibilityElement(children: .combine).accessibilityHint("Changes the filter").accessibilityIdentifier("filter-pill")
                    Spacer(minLength: 8)
                    if f.state == .paused || f.state == .stuck {
                        button(f.state == .paused ? "Go On" : "Try Again") { f.goOn() }
                    } else if f.hidden > 0 {
                        button(f.showing ? "Hide" : "Show") { f.show(!f.showing) }
                    }
                    Button { f.end() } label: { Image(systemName: "xmark").font(.system(size: 14, weight: .medium)).foregroundStyle(look.dim).target() }
                        .buttonStyle(.press).accessibilityLabel("Stop filtering").accessibilityIdentifier("filter-end")
                }
                .foregroundStyle(look.text)
                .padding(.leading, 16).padding(.trailing, 4)
                .glass(Capsule(), look: look)
                .frame(maxWidth: 420).padding(.horizontal, 20).padding(.bottom, bottom)
                .offset(y: page?.barHidden == true ? bottom + 80 : 0)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .animation(Motion.fade, value: f.hidden).animation(Motion.fade, value: f.state)
            }
        }
        .frame(maxWidth: .infinity)
        .animation(Motion.move, value: page?.filter?.typed).animation(Motion.move, value: page?.barHidden)
    }

    private func button(_ title: LocalizedStringKey, _ run: @escaping () -> Void) -> some View {
        Button(title, action: run).font(.subheadline.weight(.semibold)).foregroundStyle(look.accentText).buttonStyle(.press).fixedSize().target()
    }

    private func words(_ f: PageFilter) -> Text {
        switch f.state {
        case .paused: Text("\(f.hidden) hidden. Paused after 300 items")
        case .stuck: Text("The model isn’t answering right now")
        case .working where f.hidden == 0: Text("Reading the list…")
        default: f.hidden == 0 ? Text("Nothing to hide so far") : Text("\(f.hidden) hidden")
        }
    }
}

/// Says what to do when the model can't answer yet.
struct ModelNote: View {
    var state: DeviceModel.State

    var body: some View {
        switch state {
        case .ready: EmptyView()
        case .off: Text("Turn on Apple Intelligence in the Settings app first. Valerie uses its model here, without sending anything away.")
        case .downloading: Text("The system is still downloading Apple’s model. Try again in a while.")
        case .never: Text("This \(UIDevice.current.localizedModel) doesn’t have Apple’s model.")
        }
    }
}

struct FilterSheet: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var model: DeviceModel.State?
    @State private var list: (count: Int, priced: Bool)?
    @FocusState private var typing: Bool

    /// Things that a page's own filters rarely have.
    private var ideas: [String] {
        list?.priced == true ? [String(localized: "Only with free shipping"), String(localized: "Only on sale"), String(localized: "Hide sponsored")] : [String(localized: "Hide politics"), String(localized: "Hide AI news"), String(localized: "Hide sponsored")]
    }

    private var ready: Bool { model == .ready && (list?.count ?? 0) > 0 }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(list?.priced == true ? "Only with a washer, under $2,000" : "Hide news about football", text: $text)
                        .focused($typing).submitLabel(.go).onSubmit { start(text) }.accessibilityIdentifier("filter-text")
                    if ready {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) { chips }
                            VStack(alignment: .leading, spacing: 0) { chips }
                        }
                        .listRowSeparator(.hidden)
                    }
                } footer: {
                    if let model, model != .ready {
                        ModelNote(state: model)
                    } else if let list, list.count == 0 {
                        Text("There’s no list on this page that Valerie can filter. It works on feeds, search results and listings.")
                    } else {
                        Text("Say what to keep or what to hide. Items fade out as you scroll, and you can always show them again. Nothing leaves this \(UIDevice.current.localizedModel).")
                    }
                }
                .listRowBackground(look.tile)
            }
            .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
            .navigationTitle("Filter This Page").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Filter") { start(text) }.disabled(!ready || text.trimmingCharacters(in: .whitespaces).isEmpty).accessibilityIdentifier("filter-go")
                }
            }
        }
        .presentationDetents([.medium]).presentationDragIndicator(.visible)
        .presentationBackground { Backdrop().ignoresSafeArea() }
        .task {
            text = browser.filterText
            typing = true
            let m = await browser.modelState()
            if m == .ready { DeviceModel.warmUp() }
            // Looking again leaves alone what a filter already hides.
            if let page = browser.activePage { list = await PageFilter.look(at: page) }
            withAnimation(Motion.fade) { model = m }
        }
    }

    private var chips: some View {
        ForEach(ideas, id: \.self) { idea in
            Button { start(idea) } label: {
                Text(verbatim: idea).font(.footnote.weight(.medium)).lineLimit(1).fixedSize().padding(.horizontal, 12).frame(minHeight: 34).background(look.active, in: Capsule())
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.press).foregroundStyle(look.text)
        }
    }

    private func start(_ wish: String) {
        guard ready, let list, let page = browser.activePage, !wish.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        browser.startFilter(wish.trimmingCharacters(in: .whitespaces), priced: list.priced, on: page)
        dismiss()
    }
}

struct CompareSheet: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    @State private var picked: [TabID] = []
    @State private var wanted = ""
    @State private var model: DeviceModel.State?

    var body: some View {
        NavigationStack {
            Form { if let c = browser.comparison { results(c) } else { choice } }
                .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
                .navigationTitle("Compare Tabs").navigationBarTitleDisplayMode(.inline)
                .toolbar { bar }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .presentationBackground { Backdrop().ignoresSafeArea() }
        .task {
            if picked.isEmpty, let id = browser.activeTab, browser.comparable.contains(id) { picked = [id] }
            model = await browser.modelState()
            if model == .ready { DeviceModel.warmUp() }
        }
    }

    @ToolbarContentBuilder private var bar: some ToolbarContent {
        if let c = browser.comparison {
            ToolbarItem(placement: .cancellationAction) {
                Button("Start Over") {
                    c.stop()
                    withAnimation(Motion.move) { (picked, wanted, browser.comparison) = (c.tabs.filter { browser.state.tabs[$0] != nil }, c.names.joined(separator: ", "), nil) }
                }
            }
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        } else {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Compare") {
                    withAnimation(Motion.move) { browser.comparison = Comparison(picked, names: PageFacts.names(wanted), in: browser) }
                }
                .disabled(model != .ready || picked.count < 2).accessibilityIdentifier("compare-go")
            }
        }
    }

    @ViewBuilder private var choice: some View {
        Section {
            ForEach(browser.comparable, id: \.self) { id in
                if let tab = browser.state.tabs[id] {
                    let on = picked.contains(id)
                    Button { if on { picked.removeAll { $0 == id } } else { picked.append(id) } } label: {
                        HStack(spacing: 12) {
                            TabName(tab: tab)
                            Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 20)).foregroundStyle(on ? look.accentText : look.dim)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.press).disabled(!on && picked.count >= Comparison.most)
                    .accessibilityElement(children: .combine).accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier("compare-tab")
                }
            }
        } header: { Text("Pick two to five tabs") } footer: { if let model { ModelNote(state: model) } }
        .listRowBackground(look.tile)
        Section {
            TextField("Price, weight, warranty", text: $wanted).accessibilityIdentifier("compare-facts")
        } header: { Text("What to compare") } footer: {
            Text("Leave it empty and Valerie picks what suits the pages. Nothing leaves this \(UIDevice.current.localizedModel).")
        }
        .listRowBackground(look.tile)
    }

    @ViewBuilder private func results(_ c: Comparison) -> some View {
        if let id = c.reading {
            Section {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Reading \(browser.state.tabs[id]?.displayTitle ?? "")").foregroundStyle(look.dim).lineLimit(1)
                }
            }
            .listRowBackground(look.tile)
        }
        ForEach(c.rows, id: \.self) { i in
            Section {
                ForEach(c.tabs, id: \.self) { id in
                    if let tab = browser.state.tabs[id] {
                        let fact = c.fact(i, of: id)
                        Button { if let fact { browser.showFact(fact, in: id) } } label: {
                            HStack(spacing: 12) {
                                SiteIcon(url: tab.url, title: tab.displayTitle, size: 22)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(verbatim: fact ?? "–").font(.body.weight(.medium)).monospacedDigit().foregroundStyle(fact == nil ? look.dim : look.text)
                                        .accessibilityLabel(fact.map { Text(verbatim: $0) } ?? (c.reading == nil || c.facts[id] != nil ? Text("Not on the page") : Text("Not read yet")))
                                    Text(verbatim: tab.displayTitle).font(.caption).foregroundStyle(look.dim).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.press).disabled(fact == nil).accessibilityElement(children: .combine).accessibilityIdentifier("fact")
                    }
                }
            } header: { Text(verbatim: c.names[i]) }
            .listRowBackground(look.tile)
        }
        if c.reading == nil {
            Section {
                if !c.rows.isEmpty { Button("Copy as a Table") { browser.copy(c.copied(in: browser.state)); dismiss() } }
            } footer: {
                if c.failed {
                    Text("The model stopped answering. Start over to try again.")
                } else if c.rows.isEmpty {
                    Text("These pages don’t state \(c.names.joined(separator: ", ")). Start over and type what to look for.")
                } else {
                    Text("Tap a fact to see where its page says so. A dash means that Valerie didn’t find it there.")
                }
            }
            .listRowBackground(look.tile)
        }
    }
}

private struct TabName: View {
    var tab: ValerieCore.Tab
    @Environment(\.look) private var look

    var body: some View {
        SiteIcon(url: tab.url, title: tab.displayTitle, size: 24)
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: tab.displayTitle).foregroundStyle(look.text).lineLimit(1)
            Text(verbatim: Routing.site(tab.url)).font(.caption).foregroundStyle(look.dim).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif

#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// A chat about the page on screen, gone with the sheet.
struct PageChatSheet: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var chat = PageChat()
    @State private var model: DeviceModel.State?
    @State private var text = ""
    @State private var copied: UUID?
    @FocusState private var typing: Bool

    private var ready: Bool { model == .ready && chat.parts?.isEmpty == false }

    var body: some View {
        let page = browser.activePage
        NavigationStack {
            ScrollViewReader { scroll in
                Form {
                    Section {
                        HStack(spacing: 12) {
                            let url = page?.web.url?.absoluteString ?? "", title = page?.web.title.flatMap { $0.isEmpty ? nil : $0 } ?? Routing.site(url)
                            SiteIcon(url: url, title: title, size: 24)
                            Text(verbatim: title).font(.body.weight(.medium)).foregroundStyle(look.text).lineLimit(2)
                            Spacer(minLength: 0)
                            if model == nil || model == .ready && chat.parts == nil { ProgressView().accessibilityLabel("Reading the page") }
                        }
                        .accessibilityElement(children: .combine).accessibilityIdentifier("chat-page")
                    } footer: { note }
                    .listRowBackground(look.tile)
                    ForEach(chat.turns) { turn in Section { row(turn) }.listRowBackground(look.tile).id(turn.id) }
                }
                .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
                .scrollDismissesKeyboard(.interactively)
                // When a question is there, when its answer begins and when it ends: the row grows, and the keyboard goes.
                .task(id: chat.turns.last.map { [$0.id.uuidString, "\($0.answer.isEmpty)", "\(chat.busy)"] }) {
                    guard let id = chat.turns.last?.id, (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
                    withAnimation(Motion.move) { scroll.scrollTo(id, anchor: .top) }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { if ready { asking } }
            .navigationTitle("Ask About This Page").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .overlay {
            // The cover for private tabs lies under a sheet.
            if phase != .active, browser.space.kind == .private, browser.config.mobile.coversPrivate { Backdrop().ignoresSafeArea() }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .presentationBackground { Backdrop().ignoresSafeArea() }
        .task {
            let m = await browser.modelState()
            withAnimation(Motion.fade) { model = m }
            guard m == .ready, let page else { return }
            DeviceModel.warmUp()
            await chat.read(page)
        }
        .onDisappear { chat.stop() }
    }

    @ViewBuilder private var note: some View {
        if let model, model != .ready {
            ModelNote(state: model)
        } else if chat.parts?.isEmpty == true {
            Text("There’s no text on this page that Valerie can read.")
        } else {
            Text("Apple’s model on this \(UIDevice.current.localizedModel) answers from the page’s text, and can be wrong. Nothing leaves this \(UIDevice.current.localizedModel), and nothing is kept.")
        }
    }

    // MARK: answers

    private func row(_ t: PageChat.Turn) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: t.label).font(.subheadline.weight(.semibold)).foregroundStyle(look.accentText).accessibilityAddTraits(.isHeader).accessibilityIdentifier("question")
            if !t.answer.isEmpty {
                Text(PagePrompt.styled(t.answer)).foregroundStyle(look.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("answer")
            }
            status(t)
            if !t.answer.isEmpty, t.state == .done || t.state == .stopped {
                Button { copy(t) } label: {
                    Label(copied == t.id ? "Copied" : "Copy", systemImage: copied == t.id ? "checkmark" : "doc.on.doc").font(.footnote.weight(.medium)).contentTransition(.opacity).frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.press).foregroundStyle(look.accentText).padding(.bottom, -8).accessibilityIdentifier("copy-answer")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func status(_ t: PageChat.Turn) -> some View {
        Group {
            switch t.state {
            case .reading(let part, let all): waiting("Reading part \(part) of \(all)…")
            case .writing: if t.answer.isEmpty { waiting("Reading the page…") }
            case .stopped: Text("Stopped")
            case .failed(let why): Text(words(why))
            case .done: EmptyView()
            }
            if t.state == .done || t.state == .stopped, !t.answer.isEmpty {
                switch t.missed {
                case .parts: Text("This page is long. Valerie read only the parts that fit your question best.").accessibilityIdentifier("missed")
                case .rest(let percent): Text("Valerie read only about \(percent)% of this long page.").accessibilityIdentifier("missed")
                case nil: EmptyView()
                }
            }
        }
        .font(.footnote).monospacedDigit().foregroundStyle(look.dim)
    }

    private func waiting(_ words: LocalizedStringKey) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(words)
        }
    }

    private func words(_ why: DeviceModel.Trouble) -> LocalizedStringKey {
        switch why {
        case .refused: "Apple’s model won’t answer this one."
        case .language: "Apple’s model doesn’t know this language."
        case .tooLong: "That’s too much text for the model. Ask something shorter."
        case .other: "The model stopped answering. Try again in a moment."
        }
    }

    private func copy(_ t: PageChat.Turn) {
        UIPasteboard.general.string = String(PagePrompt.styled(t.answer).characters)
        browser.feel(.snap)
        withAnimation(Motion.fade) { copied = t.id }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            if copied == t.id { withAnimation(Motion.fade) { copied = nil } }
        }
    }

    // MARK: the question

    private var asking: some View {
        VStack(spacing: 4) {
            let used = Set(chat.turns.map(\.label))
            if !chat.busy, text.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        if !used.contains("Summarize") { chip("Summarize") { chat.ask(PagePrompt.summary, label: "Summarize", wholePage: true) } }
                        if !used.contains("Key Points") { chip("Key Points") { chat.ask(PagePrompt.keyPoints, label: "Key Points", wholePage: true) } }
                        ForEach(chat.ideas.filter { !used.contains($0) }, id: \.self) { idea in chip(idea) { chat.ask(idea) } }
                    }
                    .padding(.horizontal, 16)
                }
                .scrollIndicators(.hidden)
            }
            HStack(spacing: 4) {
                TextField("Ask about this page", text: $text).focused($typing).submitLabel(.send).onSubmit(send).foregroundStyle(look.text)
                    .padding(.leading, 16).frame(minHeight: 48).accessibilityIdentifier("chat-text")
                if chat.busy {
                    Button { chat.stop() } label: { Image(systemName: "stop.circle.fill").font(.system(size: 28)).foregroundStyle(look.accentText).target() }
                        .accessibilityLabel("Stop").accessibilityIdentifier("chat-stop")
                } else {
                    let nothing = text.trimmingCharacters(in: .whitespaces).isEmpty
                    Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.system(size: 28)).foregroundStyle(nothing ? look.dim : look.accentText).target() }
                        .disabled(nothing).accessibilityLabel("Ask").accessibilityIdentifier("chat-ask")
                }
            }
            .buttonStyle(.press).padding(.trailing, 2)
            .background(look.active, in: Capsule()).padding(.horizontal, 16)
        }
        .padding(.vertical, 8)
        .background { Backdrop().ignoresSafeArea() }
    }

    private func chip(_ words: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(verbatim: words).font(.footnote.weight(.medium)).lineLimit(1).fixedSize().padding(.horizontal, 12).frame(minHeight: 34).background(look.active, in: Capsule())
                .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.press).foregroundStyle(look.text)
    }

    private func send() {
        // One at a time: what you typed meanwhile stays.
        guard !chat.busy, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        chat.ask(text)
        (text, typing) = ("", false)
    }
}
#endif
#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// A chat about the page on screen, gone with the sheet.
struct PageChatSheet: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var chat = PageChat()
    @State private var model: DeviceModel.State?
    @State private var text = ""
    @State private var copied: UUID?
    @FocusState private var typing: Bool

    private var ready: Bool { model == .ready && chat.parts?.isEmpty == false }

    var body: some View {
        let page = browser.activePage
        NavigationStack {
            ScrollViewReader { scroll in
                Form {
                    Section {
                        HStack(spacing: 12) {
                            let url = page?.web.url?.absoluteString ?? "", title = page?.web.title.flatMap { $0.isEmpty ? nil : $0 } ?? Routing.site(url)
                            SiteIcon(url: url, title: title, size: 24)
                            Text(verbatim: title).font(.body.weight(.medium)).foregroundStyle(look.text).lineLimit(2)
                            Spacer(minLength: 0)
                            if model == nil || model == .ready && chat.parts == nil { ProgressView().accessibilityLabel("Reading the page") }
                        }
                        .accessibilityElement(children: .combine).accessibilityIdentifier("chat-page")
                    } footer: { note }
                    .listRowBackground(look.tile)
                    ForEach(chat.turns) { turn in Section { row(turn) }.listRowBackground(look.tile).id(turn.id) }
                }
                .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: chat.turns.count) { if let id = chat.turns.last?.id { withAnimation(Motion.move) { scroll.scrollTo(id, anchor: .top) } } }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { if ready { asking } }
            .navigationTitle("Ask About This Page").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .overlay {
            // The cover for private tabs lies under a sheet.
            if phase != .active, browser.space.kind == .private, browser.config.mobile.coversPrivate { Backdrop().ignoresSafeArea() }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .presentationBackground { Backdrop().ignoresSafeArea() }
        .task {
            let m = await browser.modelState()
            withAnimation(Motion.fade) { model = m }
            guard m == .ready, let page else { return }
            DeviceModel.warmUp()
            await chat.read(page)
        }
        .onDisappear { chat.stop() }
    }

    @ViewBuilder private var note: some View {
        if let model, model != .ready {
            ModelNote(state: model)
        } else if chat.parts?.isEmpty == true {
            Text("There’s no text on this page that Valerie can read.")
        } else {
            Text("Apple’s model on this \(UIDevice.current.localizedModel) answers from the page’s text, and can be wrong. Nothing leaves this \(UIDevice.current.localizedModel), and nothing is kept.")
        }
    }

    // MARK: answers

    private func row(_ t: PageChat.Turn) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: t.label).font(.subheadline.weight(.semibold)).foregroundStyle(look.accentText).accessibilityAddTraits(.isHeader).accessibilityIdentifier("question")
            if !t.answer.isEmpty {
                Text(PagePrompt.styled(t.answer)).foregroundStyle(look.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("answer")
            }
            status(t)
            if !t.answer.isEmpty, t.state == .done || t.state == .stopped {
                Button { copy(t) } label: {
                    Label(copied == t.id ? "Copied" : "Copy", systemImage: copied == t.id ? "checkmark" : "doc.on.doc").font(.footnote.weight(.medium)).contentTransition(.opacity).frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.press).foregroundStyle(look.accentText).padding(.bottom, -8).accessibilityIdentifier("copy-answer")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func status(_ t: PageChat.Turn) -> some View {
        Group {
            switch t.state {
            case .reading(let part, let all): waiting("Reading part \(part) of \(all)…")
            case .writing: if t.answer.isEmpty { waiting("Reading the page…") }
            case .stopped: Text("Stopped")
            case .failed(let why): Text(words(why))
            case .done: EmptyView()
            }
            if t.state == .done || t.state == .stopped, !t.answer.isEmpty {
                switch t.missed {
                case .parts: Text("This page is long. Valerie read only the parts that fit your question best.").accessibilityIdentifier("missed")
                case .rest(let percent): Text("Valerie read only about \(percent)% of this long page.").accessibilityIdentifier("missed")
                case nil: EmptyView()
                }
            }
        }
        .font(.footnote).monospacedDigit().foregroundStyle(look.dim)
    }

    private func waiting(_ words: LocalizedStringKey) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(words)
        }
    }

    private func words(_ why: DeviceModel.Trouble) -> LocalizedStringKey {
        switch why {
        case .refused: "Apple’s model won’t answer this one."
        case .language: "Apple’s model doesn’t know this language."
        case .tooLong: "That’s too much text for the model. Ask something shorter."
        case .other: "The model stopped answering. Try again in a moment."
        }
    }

    private func copy(_ t: PageChat.Turn) {
        UIPasteboard.general.string = String(PagePrompt.styled(t.answer).characters)
        browser.feel(.snap)
        withAnimation(Motion.fade) { copied = t.id }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            if copied == t.id { withAnimation(Motion.fade) { copied = nil } }
        }
    }

    // MARK: the question

    private var asking: some View {
        VStack(spacing: 4) {
            let used = Set(chat.turns.map(\.label))
            if !chat.busy, text.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        if !used.contains("Summarize") { chip("Summarize") { chat.ask(PagePrompt.summary, label: "Summarize", wholePage: true) } }
                        if !used.contains("Key Points") { chip("Key Points") { chat.ask(PagePrompt.keyPoints, label: "Key Points", wholePage: true) } }
                        ForEach(chat.ideas.filter { !used.contains($0) }, id: \.self) { idea in chip(idea) { chat.ask(idea) } }
                    }
                    .padding(.horizontal, 16)
                }
                .scrollIndicators(.hidden)
            }
            HStack(spacing: 4) {
                TextField("Ask about this page", text: $text).focused($typing).submitLabel(.send).onSubmit(send).foregroundStyle(look.text)
                    .padding(.leading, 16).frame(minHeight: 48).accessibilityIdentifier("chat-text")
                if chat.busy {
                    Button { chat.stop() } label: { Image(systemName: "stop.circle.fill").font(.system(size: 28)).foregroundStyle(look.accentText).target() }
                        .accessibilityLabel("Stop").accessibilityIdentifier("chat-stop")
                } else {
                    let nothing = text.trimmingCharacters(in: .whitespaces).isEmpty
                    Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.system(size: 28)).foregroundStyle(nothing ? look.dim : look.accentText).target() }
                        .disabled(nothing).accessibilityLabel("Ask").accessibilityIdentifier("chat-ask")
                }
            }
            .buttonStyle(.press).padding(.trailing, 2)
            .background(look.active, in: Capsule()).padding(.horizontal, 16)
        }
        .padding(.vertical, 8)
        .background { Backdrop().ignoresSafeArea() }
    }

    private func chip(_ words: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(verbatim: words).font(.footnote.weight(.medium)).lineLimit(1).fixedSize().padding(.horizontal, 12).frame(minHeight: 34).background(look.active, in: Capsule())
                .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.press).foregroundStyle(look.text)
    }

    private func send() {
        // One at a time: what you typed meanwhile stays.
        guard !chat.busy, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        chat.ask(text)
        (text, typing) = ("", false)
    }
}
#endif

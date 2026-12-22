#if canImport(UIKit)
import SwiftUI
import UserNotifications
import ValerieCore

/// What an agent needs you for, over the page: all of it at first, one line while you're on its page.
struct AgentCard: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var opened: String?

    var body: some View {
        let desk: AgentDesk = browser.agents
        VStack(spacing: 0) {
            if let a = desk.current, browser.device.welcomed, browser.tour == nil {
                let onPage = desk.tabs[a.id] != nil && desk.tabs[a.id] == browser.activeTab && opened != a.id
                Group { if onPage { line(a) } else { whole(a) } }
                    .foregroundStyle(look.text)
                    .glass(RoundedRectangle(cornerRadius: 26, style: .continuous), look: look)
                    .frame(maxWidth: 440).padding(.horizontal, 12).padding(.top, 6)
                    .disabled(desk.sending)
                    .transition(.move(edge: .top).combined(with: .opacity)).id(a.id)
                    .accessibilityElement(children: .contain).accessibilityIdentifier("agent-card")
            }
            Spacer(minLength: 0)
        }
        .animation(Motion.move, value: desk.current?.id).animation(Motion.move, value: opened)
    }

    private func whole(_ a: AgentAsk) -> some View {
        let desk: AgentDesk = browser.agents, onPage = desk.tabs[a.id] != nil && desk.tabs[a.id] == browser.activeTab
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(a.who) needs you").font(.headline).accessibilityAddTraits(.isHeader)
                    if !a.from.isEmpty { Text("On \(a.from)").font(.footnote).foregroundStyle(look.dim) }
                }
                .padding(.top, 12)
                Spacer(minLength: 0)
                Button { if onPage { opened = nil } else { desk.hide(a) } } label: {
                    Image(systemName: onPage ? "chevron.up" : "xmark").font(.footnote.weight(.semibold)).foregroundStyle(look.dim).target()
                }
                .buttonStyle(.press).accessibilityLabel(onPage ? "Show less" : "Later")
            }
            Text(verbatim: a.note).font(.subheadline).fixedSize(horizontal: false, vertical: true).padding(.top, 6).padding(.trailing, 14)
            VStack(spacing: 8) {
                ForEach(Array(a.choices.enumerated()), id: \.offset) { i, c in button(Text(verbatim: c), prominent: i == 0, lines: 3) { desk.answer(a, done: true, choice: c) } }
                if a.choices.isEmpty, onPage || a.site == nil { button(Text("Done"), prominent: true) { desk.answer(a, done: true) }.accessibilityIdentifier("agent-done") }
                HStack(spacing: 8) {
                    if let site = a.site, !onPage {
                        button(a.choices.isEmpty ? Text("Open \(site)") : Text("Open Page"), prominent: a.choices.isEmpty) { opened = nil; desk.openPage(a) }.accessibilityIdentifier("agent-open")
                    }
                    button(Text("I Can’t"), prominent: false) { desk.answer(a, done: false) }.accessibilityIdentifier("agent-cant")
                }
            }
            .padding(.top, 14).padding(.trailing, 14)
            if a.choices.isEmpty, let site = a.site {
                Text("Done sends your \(site) sign-in to your computer, encrypted.").font(.caption).foregroundStyle(look.dim)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 10).padding(.trailing, 14)
            }
        }
        .padding(.leading, 18).padding(.trailing, 4).padding(.bottom, 16)
    }

    private func line(_ a: AgentAsk) -> some View {
        HStack(spacing: 10) {
            Button { opened = a.id } label: {
                Text(verbatim: a.note).font(.subheadline).lineLimit(1).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.press).accessibilityHint("Shows all of it")
            if a.choices.isEmpty {
                Button { browser.agents.answer(a, done: true) } label: {
                    Text("Done").font(.subheadline.weight(.semibold)).foregroundStyle(look.onAccent).padding(.horizontal, 16).frame(minHeight: 36).background(look.tint, in: Capsule()).target()
                }
                .buttonStyle(.press).accessibilityIdentifier("agent-done")
            }
        }
        .padding(.leading, 18).padding(.trailing, 6).padding(.vertical, 4)
    }

    private func button(_ title: Text, prominent: Bool, lines: Int = 1, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            title.font(.subheadline.weight(.semibold)).lineLimit(lines).minimumScaleFactor(0.75).foregroundStyle(prominent ? look.onAccent : look.text)
                .padding(.horizontal, 14).padding(.vertical, 6).frame(maxWidth: .infinity, minHeight: 44)
                .background(prominent ? look.tint : look.active, in: Capsule())
        }
        .buttonStyle(.press)
    }
}

/// In Settings: whether agents' requests reach you while the app is closed.
struct AgentRow: View {
    @Environment(Browser.self) private var browser
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let desk: AgentDesk = browser.agents
        Section {
            switch desk.notifies {
            case .authorized, .provisional, .ephemeral: LabeledContent("Agents’ requests") { Text("Notify you") }
            case .denied:
                Button("Allow Notifications in Settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                }
            default: Button("Notify Me When an Agent Needs Me") { Task { await desk.askToNotify() } }
            }
        } footer: {
            Text("When an agent on your computer needs you to sign in or pick something and you’re away, you can do it here. Both need the same Apple Account.")
        }
        .onChange(of: phase, initial: true) { _, now in if now == .active { Task { await desk.readNotifies() } } }
    }
}
#endif

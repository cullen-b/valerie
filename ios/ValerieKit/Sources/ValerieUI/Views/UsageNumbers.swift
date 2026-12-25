#if canImport(UIKit)
import SwiftUI
import ValerieCore

extension Browser {
    /// Sends today's message if you opted in and it hasn't gone out, or asks the counter to forget an ID you no longer share.
    /// `Usage.next` decides which, and `Usage.send` is the only way out.
    func countUse() {
        guard !counting, let to = Self.counter, let now = device.usage.next(others: devices.compactMap(\.usage_id), day: Usage.today()) else { return }
        counting = true
        Task {
            let arrived = await Usage.send(now.text, to: to)
            counting = false
            guard arrived else { return }
            let chosen = device.usage.share
            device.usage = Usage(share: chosen, id: now.id, last: now.last)
            // You changed your mind while it was on its way.
            countUse()
        }
    }

    func shareUsage(_ share: Usage.Share) {
        guard share != device.usage.share else { return }
        device.usage.share = share
        feel(.snap)
    }

    #if DEBUG
    /// Only released copies are counted, so others don't ask either, unless a test names a counter.
    private static let counter = ProcessInfo.processInfo.environment["VALERIE_USAGE_COUNTER"].flatMap(URL.init(string:))
    #else
    private static let counter: URL? = Usage.counter
    #endif

    var countsUse: Bool { Self.counter != nil }
    var asksUsageAtSetup: Bool { config.asksUsageAtSetup && countsUse }
}

/// The three choices, and what we think of them.
struct UsageChoices: View {
    /// Only the choices, without what they mean.
    var brief = false
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var explained: Usage.Share?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            choice(.withoutID, "Opt in, without a user ID", "At most once on a day you use Valerie, it sends “ios” and how many days it’s been since the last time.")
            choice(.withID, "Opt in, with a random user ID", "The same message plus a random number. Your Mac shares it if you sync, so we count one person instead of two.")
            choice(.nothing, "Don’t opt in", "Valerie sends nothing. It stays this way until you choose something else.")
            if !brief { UsagePreference().padding(.top, 8) }
        }
        .font(.subheadline).foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true)
        .sheet(item: $explained) { UsageDetails(share: $0) }
    }

    private func choice(_ share: Usage.Share, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        let on = browser.device.usage.share == share
        return HStack(spacing: 0) {
            Button { browser.shareUsage(share) } label: {
                HStack(spacing: 14) {
                    Image(systemName: on ? "largecircle.fill.circle" : "circle").font(.title3).foregroundStyle(on ? look.accentText : look.dim)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.body.weight(.semibold)).foregroundStyle(look.text)
                        if !brief { Text(detail).font(.subheadline).foregroundStyle(look.dim) }
                    }
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 16).padding(.vertical, 14).padding(.trailing, share == .nothing || brief ? 16 : 4).contentShape(Rectangle())
            }
            .buttonStyle(.press).accessibilityElement(children: .combine).accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier("usage-\(share.rawValue)")
            if share != .nothing, !brief {
                Button { explained = share } label: { Image(systemName: "info.circle").font(.title3).foregroundStyle(look.accentText).frame(width: 52, height: 52).contentShape(Rectangle()) }
                    .buttonStyle(.press).accessibilityLabel("Exactly what is sent").accessibilityIdentifier("usage-info-\(share.rawValue)")
            }
        }
        .background(look.tile, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay { if on { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(look.accentText, lineWidth: 2) } }
    }
}

private struct UsagePreference: View {
    var body: some View {
        Text("**Which one do we prefer?** The ID, a little, because it can tell that your Mac and \(UIDevice.current.localizedModel) are one person. But we really don’t care which you pick, and not opting in is just as fine.")
    }
}

/// What is never sent, and how to check that.
struct UsageTrust: View {
    @Environment(\.look) private var look

    private static let audit = """
    Check what the Valerie browser sends its makers as usage numbers, and tell me plainly whether its claims are true.
    The code is at https://github.com/cullen-b/valerie. Read ios/ValerieKit/Sources/ValerieCore/Usage.swift and ios/ValerieKit/Sources/ValerieUI/Views/UsageNumbers.swift (iPhone and iPad), src/usage.rs and where src/app.rs calls it (Mac), and the usage folder (the counter that gets the messages).
    The claims:
    1. Nothing is sent unless I opted in on that device.
    2. It's at most one message on a day that I use Valerie, with only: "mac" or "ios", how many days since the last one, and, only if I chose it, a random ID.
    3. The ID is random. It isn't made from my name, my accounts or my hardware, and it only goes to my other devices in the encrypted sync file.
    4. The counter keeps daily totals, and for an ID only the last day it was used, deleted after 31 days without use. It doesn't read or save internet addresses.
    5. Opting out deletes the ID here and asks the counter to delete it.
    Then look for anything else in the repository that sends data to Valerie's makers without me asking for it.
    """

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("**Never sent:** sites, searches, tabs, settings, your name or your location.")
            Text("**Don’t take our word for it.** Valerie’s code is public, so have your own agent check it.")
            CopyAudit(prompt: Self.audit)
        }
        .font(.subheadline).foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true)
    }
}

private struct CopyAudit: View {
    var prompt: String
    @Environment(\.look) private var look
    @State private var copied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = prompt
            copied = true
        } label: {
            Label(copied ? "Copied" : "Copy a Prompt for Your Agent", systemImage: copied ? "checkmark" : "doc.on.doc").font(.body.weight(.medium)).foregroundStyle(look.accentText)
                .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.press).accessibilityIdentifier("usage-audit")
        .task(id: copied) { if copied { try? await Task.sleep(for: .seconds(2)); copied = false } }
    }
}

/// Behind the info button: the messages word for word, and what becomes of them.
struct UsageDetails: View {
    var share: Usage.Share
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let shown = browser.device.usage.examples(), withID = share == .withID, device = UIDevice.current.localizedModel
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text("This is the whole message, as an example:")
                    code("POST \(Usage.counter.absoluteString)\n\(withID ? shown.withID : shown.withoutID)", "usage-message")
                    Text("“days” is how many days ago this \(device) last sent it: 0 the first time, and 30 for 30 or more.")
                    if withID {
                        part("The ID", browser.device.usage.id != nil
                            ? "The one above is yours. It’s 32 random characters, not made from your name, accounts or hardware. If you sync with a passphrase, your devices share it through your encrypted sync file, and count as one person."
                            : "The one above is an example: yours is made once you opt in. It’s 32 random characters, not made from your name, accounts or hardware. If you sync with a passphrase, your devices share it through your encrypted sync file, and count as one person.")
                    }
                    part("When", "At most once on a day that you use Valerie. A day starts at midnight UTC. If the message doesn’t get through, Valerie tries again later.")
                    part("What we keep", withID
                        ? "Totals for each day, such as “12 iPhones and iPads whose last use was 3 days before”. For your ID, only the last day it was used, deleted after 31 days without use."
                        : "Totals for each day, such as “12 iPhones and iPads whose last use was 3 days before”. Nothing in them can be traced to you.")
                    if withID {
                        part("When you opt out", "Valerie deletes the ID here and sends one last message, so the counter deletes it too:")
                        code(shown.forget, "usage-forget")
                    }
                    part("What we can’t avoid", "As with any website, your internet address reaches the company that hosts the counter (Cloudflare). Our counter doesn’t read it or save it, and its request logs are off.")
                    Link("Read the Code", destination: URL(string: "https://github.com/cullen-b/valerie/tree/main/usage")!).font(.body.weight(.medium)).foregroundStyle(look.accentText).frame(minHeight: 44)
                }
                .font(.subheadline).foregroundStyle(look.dim).padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Backdrop().ignoresSafeArea())
            .navigationTitle(withID ? "With a User ID" : "Without a User ID").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.large]).presentationDragIndicator(.visible)
    }

    @ViewBuilder private func part(_ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        Text(title).font(.headline).foregroundStyle(look.text).padding(.top, 10).accessibilityAddTraits(.isHeader)
        Text(text).fixedSize(horizontal: false, vertical: true)
    }

    private func code(_ text: String, _ id: String) -> some View {
        // Wrapped, iOS would put in hyphens that aren't sent.
        ScrollView(.horizontal) { Text(verbatim: text).font(.footnote.monospaced()).foregroundStyle(look.text).textSelection(.enabled).fixedSize().padding(14).accessibilityIdentifier(id) }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(look.tile, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// The choices with everything there is to know about them.
private struct UsageExplained: View {
    var body: some View {
        ScrollView { VStack(alignment: .leading, spacing: 10) { UsageChoices(); UsageTrust() }.padding(20) }
            .background(Backdrop().ignoresSafeArea())
            .navigationTitle("Usage Numbers").navigationBarTitleDisplayMode(.inline)
    }
}

/// "Usage Numbers" in Settings.
struct UsageNumbersView: View {
    @Environment(Browser.self) private var browser
    var body: some View { UsageExplained().onDisappear { browser.countUse() } }
}

/// The last question of the setup.
struct UsageAsk: View {
    var done: () -> Void
    @Environment(\.look) private var look
    @State private var reading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("May we count you?").font(.title.weight(.bold)).accessibilityAddTraits(.isHeader)
            Text("It tells us how many people use Valerie, never what you browse.")
                .font(.body).foregroundStyle(look.dim).padding(.top, 8).padding(.bottom, 24).fixedSize(horizontal: false, vertical: true)
            UsageChoices(brief: true).padding(.bottom, 24)
            WideButton("Finish Setup", prominent: true, action: done)
            Button("Read More") { reading = true }.font(.body.weight(.medium)).foregroundStyle(look.dim).frame(maxWidth: .infinity, minHeight: 48)
                .buttonStyle(.press).padding(.top, 6).accessibilityIdentifier("usage-more")
        }
        .foregroundStyle(look.text)
        .sheet(isPresented: $reading) {
            NavigationStack {
                UsageExplained().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { reading = false } } }
            }
        }
    }
}
#endif

#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// A site's icon with a line going around it: an agent is at work there. The sidebar on the computer has a ring too.
struct WorkingIcon: View {
    var url: String
    var title: String
    var size: CGFloat = 18
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var turns = false

    var body: some View {
        SiteIcon(url: url, title: title, size: size)
            .overlay {
                Circle().stroke(look.accentText.opacity(0.25), lineWidth: 2)
                    .overlay {
                        Circle().trim(from: 0, to: still ? 1 : 0.3).stroke(look.accentText, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(turns ? 360 : 0))
                            .animation(still ? nil : .linear(duration: 1.3).repeatForever(autoreverses: false), value: turns)
                    }
                    .padding(-size * 0.4)
            }
            .padding(size * 0.4 + 1)
            .onAppear { if !still { turns = true } }
            .accessibilityHidden(true)
    }
}

/// Above the bar after you've helped an agent: what it does now. Tap it to watch.
struct GoesOn: View {
    var job: AgentWork.Job
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: 0) {
            Button { browser.agents.watch(job) } label: {
                HStack(spacing: 10) {
                    WorkingIcon(url: job.url, title: job.title, size: 16)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("\(job.who) is working").font(.subheadline.weight(.medium)).lineLimit(1)
                        if !job.url.isEmpty { Text(verbatim: Routing.site(job.url)).font(.caption).foregroundStyle(look.dim).lineLimit(1) }
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.press).accessibilityElement(children: .combine).accessibilityHint("Shows the tab on your computer").accessibilityIdentifier("agent-goes-on")
            Button { browser.agents.putAwayHelped() } label: { Image(systemName: "xmark").font(.system(size: 14, weight: .medium)).foregroundStyle(look.dim).target() }
                .buttonStyle(.press).accessibilityLabel("Hide")
        }
        .foregroundStyle(look.text).padding(.leading, 10).padding(.trailing, 4).padding(.vertical, 2)
        .glass(Capsule(), look: look).frame(maxWidth: 440)
    }
}

/// On the start page, like the cards of your computer's other tabs.
struct WorkCard: View {
    var job: AgentWork.Job
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        Button { browser.agents.watch(job) } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    WorkingIcon(url: job.url, title: job.title, size: 16)
                    Text(verbatim: job.who).font(.caption).foregroundStyle(look.dim).lineLimit(1)
                }
                .padding(.leading, -3)
                Text(verbatim: job.title.isEmpty ? Routing.site(job.url) : job.title).font(.subheadline.weight(.medium)).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
            }
            .padding(13).frame(width: 176, alignment: .leading)
            .background(look.tile, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .accessibilityElement(children: .combine).accessibilityHint("Shows the tab on your computer").accessibilityIdentifier("agent-job")
    }
}

/// The tab on your computer, as pictures that follow each other every few seconds. You only look: nothing you do here reaches it.
struct WatchSheet: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let desk: AgentDesk = browser.agents, job = desk.watched, url = desk.picture?.shown.url ?? job?.url ?? "", works = desk.stillWorks
        ListSheet {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        if works { WorkingIcon(url: url, title: job?.title ?? "", size: 20) } else { SiteIcon(url: url, title: job?.title ?? "", size: 24) }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: desk.picture?.shown.title ?? job?.title ?? "").font(.subheadline.weight(.medium)).lineLimit(1)
                            Text(verbatim: Routing.site(url)).font(.caption).foregroundStyle(look.dim).lineLimit(1)
                        }
                    }
                    Group {
                        if let p = desk.picture {
                            Image(uiImage: p.image).resizable().aspectRatio(contentMode: .fit).opacity(works ? 1 : 0.6).accessibilityLabel("Picture of the tab")
                        } else {
                            VStack(spacing: 10) {
                                if works { ProgressView() }
                                Text(works ? "Waiting for a picture from \(job?.from ?? "")…" : "The agent isn’t on this tab any more.").font(.footnote).foregroundStyle(look.dim).multilineTextAlignment(.center)
                            }
                            .padding(20).frame(maxWidth: .infinity, minHeight: 200).background(look.tile)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    WideButton("Open This Page Here", prominent: false) {
                        browser.sheet = nil
                        if url.hasPrefix("http") { browser.open(url, title: job?.title ?? "") }
                    }
                }
                .padding(20)
            }
            .foregroundStyle(look.text)
            .navigationTitle(works ? "\(job?.who ?? "") is working" : "Finished").navigationBarTitleDisplayMode(.inline)
        }
        .task { await desk.keepWatching() }
        .accessibilityIdentifier("agent-watch")
    }
}
#endif

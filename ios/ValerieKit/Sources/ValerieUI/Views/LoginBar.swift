#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// Over the page: the logins for the field you're in, right above the keyboard, or the offer to save one.
struct LoginLayer: View {
    /// The page of a window of its own; nil for the window with your tabs.
    var window: TabID?
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let desk: LoginDesk = browser.logins
        GeometryReader { g in
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                if let o = desk.offer, isHere(o.page) {
                    LoginBar(offer: o).transition(.move(edge: .bottom).combined(with: .opacity)).id(o.key)
                } else if let s = desk.saving, isHere(s.page) {
                    SaveLogin(saving: s).transition(.move(edge: .bottom).combined(with: .opacity)).id(s.id)
                }
            }
            // Above the keyboard, or above the bar when there's none.
            .padding(.horizontal, 10).padding(.bottom, g.safeAreaInsets.bottom > 120 ? 8 : 76)
            .frame(maxWidth: .infinity)
        }
        .sheet(item: Binding(get: { desk.picking.flatMap { isHere($0.page) ? $0 : nil } }, set: { if $0 == nil { desk.picking = nil } })) {
            PickPassword(offer: $0).environment(browser).environment(\.look, look).tint(look.accentText)
        }
        // Gone to another tab: it doesn't come back with this one.
        .onChange(of: desk.picking.map { isHere($0.page) }) { was, here in if was == true, here == false { desk.picking = nil } }
        .animation(Motion.move, value: desk.offer?.key).animation(Motion.move, value: desk.saving?.id)
    }

    private func isHere(_ page: Page?) -> Bool {
        guard let page else { return false }
        return window.map { $0 == page.id } ?? (page.id >= 0 && browser.visible.contains(page.id) && browser.commandBar == nil && !browser.drawerOpen)
    }
}

private struct LoginBar: View {
    var offer: LoginDesk.Offer
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "key.fill").font(.footnote).foregroundStyle(look.dim).padding(.leading, 16).accessibilityHidden(true)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(offer.logins) { l in
                        Button { browser.logins.fill(l) } label: {
                            HStack(spacing: 6) {
                                (l.username.isEmpty ? Text("No name") : Text(verbatim: l.username)).fontWeight(.semibold)
                                if offer.framed { Text(verbatim: l.site).foregroundStyle(look.dim) }
                                // Only where the name alone doesn't say which.
                                if l.vault != offer.logins[0].vault { Text(verbatim: l.vault).foregroundStyle(look.dim) }
                            }
                            .font(.subheadline).lineLimit(1).foregroundStyle(look.text)
                            .padding(.horizontal, 14).frame(minHeight: 36).background(look.active, in: Capsule()).target()
                        }
                        .buttonStyle(.press).accessibilityLabel(Text("Fill in \((l.username.isEmpty ? l.site : l.username) + (offer.framed ? ", \(l.site)" : ""))")).accessibilityIdentifier("login-choice")
                    }
                    if browser.logins.picksApples {
                        Button { browser.logins.picking = offer } label: {
                            Text("Apple Passwords…").font(.subheadline).lineLimit(1).foregroundStyle(look.text).padding(.horizontal, 14).frame(minHeight: 36).background(look.active, in: Capsule()).target()
                        }
                        .buttonStyle(.press).accessibilityIdentifier("pick-apples")
                    }
                }
                .padding(.horizontal, 10)
            }
            .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            Button { browser.logins.dismissOffer() } label: { Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(look.dim).target() }
                .buttonStyle(.press).accessibilityLabel("Hide saved logins")
        }
        .padding(.trailing, 4).glass(Capsule(), look: look).frame(maxWidth: 520)
        .accessibilityElement(children: .contain).accessibilityIdentifier("login-bar")
    }
}

private struct SaveLogin: View {
    var saving: LoginDesk.Saving
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let desk: LoginDesk = browser.logins, l = saving.login
        HStack(spacing: 2) {
            VStack(alignment: .leading, spacing: 1) {
                Text(saving.isNew ? "Save password?" : "Update password?").font(.subheadline.weight(.semibold)).foregroundStyle(look.text)
                Text(verbatim: l.username.isEmpty ? l.site : "\(l.username) · \(l.site)").font(.caption).foregroundStyle(look.dim).lineLimit(1).truncationMode(.middle)
            }
            .padding(.leading, 20).padding(.vertical, 8)
            Spacer(minLength: 8)
            Button { desk.answer(.save(vault: l.vault)) } label: {
                Text(saving.isNew ? "Save" : "Update").font(.subheadline.weight(.semibold)).foregroundStyle(look.onAccent)
                    .padding(.horizontal, 16).frame(minHeight: 36).background(look.tint, in: Capsule()).target()
            }
            .accessibilityIdentifier("save-login")
            Menu {
                if saving.isNew { ForEach(saving.vaults.dropFirst(), id: \.self) { v in Button("Save to \(v)") { desk.answer(.save(vault: v)) } } }
                Button("Never for This Site", systemImage: "nosign") { desk.answer(.never) }
            } label: { Image(systemName: "ellipsis").font(.footnote.weight(.semibold)).foregroundStyle(look.dim).target(40) }
                .accessibilityLabel("More choices").accessibilityIdentifier("save-login-more")
            Button { desk.answer(.notNow) } label: { Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(look.dim).target(40) }
                .accessibilityLabel("Not Now")
        }
        .buttonStyle(.press).padding(.trailing, 6).glass(Capsule(), look: look).frame(maxWidth: 460)
        .accessibilityElement(children: .contain).accessibilityIdentifier("save-login-offer")
    }
}
#endif

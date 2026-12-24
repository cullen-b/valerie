#if canImport(UIKit)
import StoreKit
import SwiftUI
import ValerieCore

/// "Support Valerie" in Settings: a tip, an amount of your own, or a little every month or year.
struct TipsView: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.purchase) private var purchase
    @Environment(\.accessibilityReduceMotion) private var still
    @ScaledMetric(relativeTo: .title2) private var tile = 104.0
    @AppStorage("tipMessage") private var last = -1
    @State private var message: String?
    @State private var beats = 0
    @State private var amount = 0.0
    @State private var managing = false

    private var jar: TipJar { browser.tips }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                top
                once
                again
                icons
                small
            }
            .padding(20).frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .background(Backdrop().ignoresSafeArea()).foregroundStyle(look.text)
        .navigationTitle("Support Valerie").navigationBarTitleDisplayMode(.inline)
        .task { await jar.look() }
        .onAppear(perform: pickMessage)
        .onDisappear { jar.news = nil }
        .onChange(of: jar.news) { _, now in if now == .thanks { beats += 1 } }
        .manageSubscriptionsSheet(isPresented: $managing)
    }

    /// Never the one you saw last.
    private func pickMessage() {
        let all = browser.config.mobile.tipMessages
        guard message == nil, let i = all.indices.filter({ $0 != last || all.count == 1 }).randomElement() else { return }
        (message, last) = (all[i], i)
    }

    private var top: some View {
        VStack(spacing: 12) {
            Image(systemName: "heart.fill").font(.system(size: 44)).foregroundStyle(look.tint)
                .symbolEffect(.bounce, options: .speed(0.8), value: still ? 0 : beats).accessibilityHidden(true)
            Text(headline).font(.title2.weight(.bold)).multilineTextAlignment(.center).contentTransition(.opacity).accessibilityAddTraits(.isHeader).accessibilityIdentifier("tips-title")
            if let text { text.font(.body).foregroundStyle(look.dim).multilineTextAlignment(.center) }
        }
        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity).padding(.top, 8)
        .animation(Motion.fade, value: jar.news)
    }

    private var headline: LocalizedStringKey {
        switch jar.news {
        case .thanks: "Thank you!"
        case .waiting: "Waiting for a yes"
        case .failed: "That didn’t work"
        case .nothingToRestore: "Nothing to restore"
        case nil: browser.device.supporter ? "You’re a supporter" : "Chip in, if you like"
        }
    }

    private var text: Text? {
        switch jar.news {
        case .thanks: Text("You just made my day. The supporter icons are yours to keep.")
        case .waiting: Text("Somebody in your family has to approve it. The rest happens by itself.")
        case .failed: Text("Try again in a moment. If Apple did charge you, Restore Purchases finds it.")
        case .nothingToRestore: Text("Apple knows of no tip from this account.")
        case nil: message.map { Text(verbatim: $0) }
        }
    }

    private func header(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.headline).foregroundStyle(look.dim).padding(.leading, 4).accessibilityAddTraits(.isHeader)
    }

    // MARK: once

    @ViewBuilder private var once: some View {
        let names: [String: (LocalizedStringKey, String)] = [Tip.small: ("A Cookie", "birthday.cake"), Tip.medium: ("A Coffee", "cup.and.saucer"), Tip.large: ("A Pile of AI", "sparkles")]
        VStack(alignment: .leading, spacing: 12) {
            header("Once")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: min(tile, 220)), spacing: 10)], spacing: 10) {
                ForEach(Tip.once, id: \.self) { id in
                    if let p = jar.products[id], let (name, symbol) = names[id] {
                        Button { Task { await jar.buy(id, with: purchase) } } label: {
                            VStack(spacing: 6) {
                                Image(systemName: symbol).font(.title2.weight(.medium)).foregroundStyle(look.accentText).frame(height: 32).accessibilityHidden(true)
                                Text(verbatim: p.displayPrice).font(.title3.weight(.bold)).monospacedDigit()
                                Text(name).font(.footnote).foregroundStyle(look.dim)
                            }
                            .opacity(jar.busy == id ? 0.3 : 1).overlay { if jar.busy == id { ProgressView() } }
                            .frame(maxWidth: .infinity).padding(.vertical, 18)
                            .background(look.tile, in: RoundedRectangle(cornerRadius: 22, style: .continuous)).contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        }
                        .buttonStyle(.press).accessibilityElement(children: .combine).accessibilityIdentifier("tip-" + (id.split(separator: ".").last ?? ""))
                    }
                }
            }
            own
        }
        .disabled(jar.busy != nil)
    }

    /// Apple has no free-form prices, so this goes through every amount that one purchase can make.
    @ViewBuilder private var own: some View {
        let all = jar.amounts()
        if all.count > 1 {
            let i = min(max(0, Int(amount.rounded())), all.count - 1), a = all[i]
            let price = jar.products[a.tip].map { a.total.formatted($0.priceFormatStyle) } ?? ""
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Your own amount").font(.body.weight(.semibold))
                    Spacer()
                    Text(verbatim: price).font(.title3.weight(.bold)).monospacedDigit().contentTransition(.numericText()).animation(still ? nil : Motion.fade, value: i)
                }
                HStack(spacing: 4) {
                    step("minus", "Less", to: i - 1, of: all.count)
                    Slider(value: $amount, in: 0...Double(all.count - 1), step: 1) { Text("Your own amount") }
                        .tint(look.tint).accessibilityValue(price).accessibilityIdentifier("tip-amount")
                    step("plus", "More", to: i + 1, of: all.count)
                }
                Button { Task { await jar.buy(a.tip, times: a.times, with: purchase) } } label: {
                    Text("Give \(price)").font(.body.weight(.semibold)).monospacedDigit().foregroundStyle(look.onAccent).frame(maxWidth: .infinity, minHeight: 48).background(look.tint, in: Capsule())
                }
                .buttonStyle(.press).accessibilityIdentifier("tip-own")
            }
            .padding(16).background(look.tile, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .onAppear { if amount == 0, let start = all.firstIndex(where: { $0.times == 3 && $0.tip == Tip.small }) { amount = Double(start) } }
        }
    }

    private func step(_ symbol: String, _ label: LocalizedStringKey, to i: Int, of count: Int) -> some View {
        Button { amount = Double(i) } label: { Image(systemName: symbol).font(.body.weight(.semibold)).target() }
            .buttonStyle(.press).disabled(!(0..<count).contains(i)).accessibilityLabel(label)
    }

    // MARK: again and again

    @ViewBuilder private var again: some View {
        if Tip.again.contains(where: { jar.products[$0] != nil }) {
            VStack(alignment: .leading, spacing: 12) {
                header("Keep Valerie Going")
                VStack(spacing: 0) {
                    ForEach(Tip.again, id: \.self) { id in
                        if let p = jar.products[id] {
                            if id != Tip.again[0] { Divider().overlay(look.line).padding(.leading, 54) }
                            supporter(p, monthly: id == Tip.monthly)
                        }
                    }
                }
                .background(look.tile, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                Text("Renews by itself until you cancel, any time, in your Apple account. You get every supporter icon, new ones too.")
                    .font(.footnote).foregroundStyle(look.dim).padding(.horizontal, 4).fixedSize(horizontal: false, vertical: true)
            }
            .disabled(jar.busy != nil)
        }
    }

    private func supporter(_ p: Product, monthly: Bool) -> some View {
        let on = jar.running.contains(p.id)
        return Button { if on { managing = true } else { Task { await jar.buy(p.id, with: purchase) } } } label: {
            HStack(spacing: 14) {
                Image(systemName: monthly ? "moon" : "sun.max").font(.title3.weight(.medium)).foregroundStyle(look.accentText).frame(width: 26).accessibilityHidden(true)
                Text(monthly ? "Monthly Supporter" : "Yearly Supporter").font(.body.weight(.medium)).multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                if jar.busy == p.id { ProgressView() } else if on {
                    Label("Active", systemImage: "checkmark").font(.subheadline.weight(.semibold)).foregroundStyle(look.accentText)
                } else {
                    Text(monthly ? "\(p.displayPrice) a month" : "\(p.displayPrice) a year").font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1).fixedSize()
                        .padding(.horizontal, 12).padding(.vertical, 7).background(look.active, in: Capsule())
                }
            }
            .padding(.horizontal, 14).frame(minHeight: 60).contentShape(Rectangle())
        }
        .buttonStyle(.press).accessibilityElement(children: .combine).accessibilityIdentifier(monthly ? "tip-monthly" : "tip-yearly")
    }

    // MARK: what you get, and the small print

    @ViewBuilder private var icons: some View {
        if UIApplication.shared.supportsAlternateIcons, browser.config.mobile.iconChoice {
            VStack(alignment: .leading, spacing: 12) {
                header("Icons for Supporters")
                HStack(spacing: 14) {
                    ForEach(IconView.supporters, id: \.self) { n in
                        Image("Icon-\(n)", bundle: .main).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(look.text.opacity(0.1)) }.frame(maxWidth: 64)
                    }
                }
                .accessibilityHidden(true)
                Text(browser.device.supporter ? "They’re yours. Pick one in Settings, App Icon." : "Any amount unlocks them for good. Everything else in Valerie is free for everyone.")
                    .font(.footnote).foregroundStyle(look.dim).padding(.horizontal, 4).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 4) {
            if jar.isTest { Text("This is a test build, so Apple doesn’t charge you for any of this.").font(.footnote).foregroundStyle(look.dim).padding(.bottom, 6).fixedSize(horizontal: false, vertical: true) }
            Button("Restore Purchases") { Task { await jar.restore() } }.frame(minHeight: 44).disabled(jar.busy != nil)
            if !jar.running.isEmpty { Button("Manage or Cancel") { managing = true }.frame(minHeight: 44) }
            Link("Privacy", destination: URL(string: "https://cullen-b.github.io/valerie/privacy.html")!).frame(minHeight: 44)
            Link("Terms of Use", destination: URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!).frame(minHeight: 44)
        }
        .font(.subheadline.weight(.medium)).foregroundStyle(look.accentText).padding(.horizontal, 4)
    }
}

/// The row in Settings, there only when Apple has something to sell.
struct TipsRow: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        Section {
            if browser.tips.isOpen {
                NavigationLink { TipsView() } label: {
                    Label { Text(browser.device.supporter ? "Thank You for Your Support" : "Support Valerie") } icon: { Image(systemName: "heart.fill").foregroundStyle(look.tint) }
                }
                .accessibilityIdentifier("tips")
            }
        }
        .listRowBackground(look.tile)
    }
}
#endif

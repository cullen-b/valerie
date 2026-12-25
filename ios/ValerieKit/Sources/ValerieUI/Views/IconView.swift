#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// The app's icon on the Home Screen: Valerie's own drawing in other colors, and a few just for fun. `ios/scripts/make-icons.py` makes them, each
/// also dark, clear and tinted, which the person picks for the whole Home Screen.
struct IconView: View {
    static let colors = ["Night", "Paper", "Ink", "Coral", "Moss", "Sky", "Butter", "Grape", "Cherry", "Bubblegum"]
    static let fun = ["Compass", "Wheel", "Swoop", "Space", "Pixel", "Groovy"]
    /// For people who gave something (TipsView.swift). The others stay free.
    static let supporters = ["Heart", "Gold", "Aurora", "Neon"]

    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .footnote) private var width = 76.0
    @State private var now = UIApplication.shared.alternateIconName

    var body: some View {
        Form {
            Section("Colors") { grid(Self.colors) }.listRowBackground(look.tile)
            Section("Just for Fun") { grid(Self.fun) }.listRowBackground(look.tile)
            if browser.device.supporter {
                Section("For Supporters") { grid(Self.supporters) }.listRowBackground(look.tile)
            } else if browser.config.mobile.tips, browser.tips.isOpen {
                Section { grid(Self.supporters).disabled(true).opacity(0.55) } header: { Text("For Supporters") } footer: { Text("Any tip unlocks these for good: Settings, Support Valerie.") }.listRowBackground(look.tile)
            }
        }
        .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
        .navigationTitle("App Icon").navigationBarTitleDisplayMode(.inline)
    }

    private func grid(_ names: [String]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: width), spacing: 12, alignment: .top)], spacing: 16) {
            ForEach(names, id: \.self) { tile($0) }
        }
        .padding(.vertical, 8)
    }

    private func tile(_ n: String) -> some View {
        let id = n == "Night" ? nil : "AppIcon-\(n)", chosen = now == id
        return Button { pick(id) } label: {
            VStack(spacing: 8) {
                Image("Icon-\(n)", bundle: .main).resizable().scaledToFit().frame(width: 60, height: 60)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(look.text.opacity(0.1)) }
                    .padding(5)
                    .overlay { if chosen { RoundedRectangle(cornerRadius: 19, style: .continuous).strokeBorder(look.accentText, lineWidth: 2.5) } }
                    .accessibilityHidden(true)
                Text(Self.name(n)).font(.footnote).fontWeight(chosen ? .semibold : .regular).foregroundStyle(look.text).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : []).accessibilityIdentifier("icon-\(n)")
    }

    private static func name(_ n: String) -> LocalizedStringResource {
        switch n {
        case "Night": LocalizedStringResource("icon.night", defaultValue: "Night", comment: "Name of an app icon")
        case "Paper": LocalizedStringResource("icon.paper", defaultValue: "Paper", comment: "Name of an app icon")
        case "Ink": LocalizedStringResource("icon.ink", defaultValue: "Ink", comment: "Name of an app icon")
        case "Coral": LocalizedStringResource("icon.coral", defaultValue: "Coral", comment: "Name of an app icon")
        case "Moss": LocalizedStringResource("icon.moss", defaultValue: "Moss", comment: "Name of an app icon")
        case "Sky": LocalizedStringResource("icon.sky", defaultValue: "Sky", comment: "Name of an app icon")
        case "Butter": LocalizedStringResource("icon.butter", defaultValue: "Butter", comment: "Name of an app icon")
        case "Grape": LocalizedStringResource("icon.grape", defaultValue: "Grape", comment: "Name of an app icon")
        case "Cherry": LocalizedStringResource("icon.cherry", defaultValue: "Cherry", comment: "Name of an app icon")
        case "Bubblegum": LocalizedStringResource("icon.bubblegum", defaultValue: "Bubblegum", comment: "Name of an app icon")
        case "Compass": LocalizedStringResource("icon.compass", defaultValue: "Compass", comment: "Name of an app icon")
        case "Wheel": LocalizedStringResource("icon.wheel", defaultValue: "Wheel", comment: "Name of an app icon")
        case "Swoop": LocalizedStringResource("icon.swoop", defaultValue: "Swoop", comment: "Name of an app icon")
        case "Space": LocalizedStringResource("icon.space", defaultValue: "Space", comment: "Name of an app icon")
        case "Pixel": LocalizedStringResource("icon.pixel", defaultValue: "Pixel", comment: "Name of an app icon")
        case "Groovy": LocalizedStringResource("icon.groovy", defaultValue: "Groovy", comment: "Name of an app icon")
        case "Heart": LocalizedStringResource("icon.heart", defaultValue: "Heart", comment: "Name of an app icon")
        case "Gold": LocalizedStringResource("icon.gold", defaultValue: "Gold", comment: "Name of an app icon")
        case "Aurora": LocalizedStringResource("icon.aurora", defaultValue: "Aurora", comment: "Name of an app icon")
        case "Neon": LocalizedStringResource("icon.neon", defaultValue: "Neon", comment: "Name of an app icon")
        default: "\(n)"
        }
    }

    private func pick(_ id: String?) {
        guard id != now else { return }
        Task {
            do {
                try await UIApplication.shared.setAlternateIconName(id)
                now = id
                browser.feel(.snap)
            } catch {
                Log.line("icon", "changing it failed: \(error)")
                browser.feel(.failed)
            }
        }
    }
}
#endif

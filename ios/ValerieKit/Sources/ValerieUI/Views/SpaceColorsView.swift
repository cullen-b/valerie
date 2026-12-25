#if canImport(UIKit)
import SwiftUI
import ValerieCore

extension Browser {
    /// The space's color as you pick it: here at once, and in the settings all your devices share at a computer's next sync.
    func color(space i: Int, _ to: ThemeValue) { pick(to, "theme", for: i) }

    func setIcon(_ icon: String, for i: Int) { pick(.named(icon), "icon", for: i) }

    private func pick(_ to: ThemeValue, _ key: String, for i: Int) {
        guard state.spaces.indices.contains(i), let set = SpaceColors.setting(state.spaces[i], key) else { return }
        withAnimation(Motion.fade) { colors.pick(to, for: set, in: config, now: BrowserState.now()) }
        sync.soon(after: 2)
    }

    /// The name of its theme; nil for colors of its own.
    func themeName(at i: Int) -> String? {
        let s = state.spaces[i]
        if let set = SpaceColors.setting(s), let picked = colors[set] { return if case .named(let n) = picked { n } else { nil } }
        if s.kind == .mobile { return if case .named(let n) = config.mobile.spaceTheme { n } else { nil } }
        return config.themeName(forSpace: s.name, at: config.spaces.firstIndex { $0.name == s.name } ?? i)
    }

    /// The one whose colors are being picked, or else the one you're in.
    var coloredSpace: Int? {
        state.spaces.firstIndex { $0.kind != .private && $0.name == (coloring ?? space.name) } ?? state.spaces.firstIndex { $0.kind != .private }
    }

    func pickColors(for space: Int) {
        coloring = state.spaces[space].name
        sheet = .spaceColors
    }
}

/// Your spaces in their colors, and under them the colors for the one you tapped.
struct SpaceColorPicker: View {
    @Binding var chosen: Int
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let i = min(chosen, browser.state.spaces.count - 1)
        VStack(alignment: .leading, spacing: 20) {
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(Array(browser.state.spaces.enumerated()), id: \.offset) { n, s in if s.kind != .private { space(n, s, n == i).id(n) } }
                    }
                }
                .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize).scrollClipDisabled()
                .onAppear { reader.scrollTo(i) }
            }
            SpaceSwatches(space: i)
        }
    }

    private func space(_ n: Int, _ s: Space, _ on: Bool) -> some View {
        Button { chosen = n; browser.feel(.snap) } label: {
            VStack(spacing: 7) {
                SpaceTile(space: n, size: 58).padding(5)
                    .overlay { if on { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(look.accentText, lineWidth: 2.5) } }
                Text(verbatim: s.name).font(.footnote).fontWeight(on ? .semibold : .regular).foregroundStyle(on ? look.text : look.dim).lineLimit(1)
            }
            .frame(width: 76).contentShape(Rectangle())
        }
        .buttonStyle(.press).accessibilityLabel(Text(verbatim: s.name)).accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier("color-space-\(s.name)")
    }
}

/// A space's icon on its own colors.
struct SpaceTile: View {
    var space: Int
    var size: CGFloat
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let t = browser.theme(at: space), shape = RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
        SpaceIcon(icon: browser.icon(at: space), name: browser.state.spaces.indices.contains(space) ? browser.state.spaces[space].name : "", size: size * 0.38)
            .foregroundStyle(t.accentText).frame(width: size, height: size)
            .background(LinearGradient(colors: [Color(t.bg1), Color(t.bg2)], startPoint: .top, endPoint: .bottom), in: shape)
            .overlay { shape.strokeBorder(look.text.opacity(0.16)) }
            .accessibilityHidden(true)
    }
}

/// The colors a space can have: every theme, and one of your own.
struct SpaceSwatches: View {
    var space: Int
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .footnote) private var width = 62.0

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: width), spacing: 6, alignment: .top)], spacing: 14) {
                ForEach(browser.config.themeNames, id: \.self) { swatch($0, space) }
            }
            own(space)
        }
    }

    private func swatch(_ name: String, _ i: Int) -> some View {
        let t = browser.config.theme(.named(name)), on = browser.themeName(at: i) == name
        return Button { browser.color(space: i, .named(name)); browser.feel(.snap) } label: {
            VStack(spacing: 6) {
                Circle().fill(LinearGradient(colors: [Color(t.bg1), Color(t.bg2)], startPoint: .top, endPoint: .bottom)).frame(width: 40, height: 40)
                    .overlay { Circle().fill(Color(t.accent)).frame(width: 15, height: 15) }
                    .overlay { Circle().strokeBorder(look.text.opacity(0.2)) }
                    .padding(4)
                    .overlay { if on { Circle().strokeBorder(look.accentText, lineWidth: 2.5) } }
                Text(LocalizedStringKey(name.prefix(1).uppercased() + name.dropFirst())).font(.footnote).fontWeight(on ? .semibold : .regular)
                    .foregroundStyle(on ? look.text : look.dim).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.press).accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier("color-\(name)")
    }

    @ViewBuilder private func own(_ i: Int) -> some View {
        let t = browser.theme(at: i), mine = browser.themeName(at: i) == nil
        VStack(spacing: 4) {
            ColorPicker(selection: Binding(get: { t.tint }, set: { if let c = $0.rgb { browser.color(space: i, ThemeValue(Theme(from: c, light: t.light))) } }), supportsOpacity: false) {
                Text("Your Own Color").fontWeight(mine ? .semibold : .regular)
            }
            .frame(minHeight: 44)
            if mine {
                Toggle("Light Background", isOn: Binding(get: { t.light }, set: { browser.color(space: i, ThemeValue(Theme(from: t.accent, light: $0))) })).frame(minHeight: 44).tint(look.tint)
            }
        }
        .foregroundStyle(look.text)
    }
}

private extension Color {
    var rgb: RGB? {
        var (r, g, b, a) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
        // Colors outside of sRGB come back below 0 or above 1.
        guard UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return RGB(r: min(1, max(0, r)), g: min(1, max(0, g)), b: min(1, max(0, b)))
    }
}

/// "Space Colors" in Settings: it wears the color of the space you tapped.
struct SpaceColorsView: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        let i = browser.coloredSpace ?? 0, look = browser.theme(at: i)
        Form {
            Section {
                SpaceColorPicker(chosen: Binding(get: { i }, set: { browser.coloring = browser.state.spaces[$0].name })).padding(.vertical, 10)
            } footer: {
                if browser.sync.isOn { Text("Your other devices get the color too, once a computer with Valerie has synced.").foregroundStyle(look.dim) }
            }
            .listRowBackground(look.tile)
        }
        .environment(\.look, look)
        .scrollContentBackground(.hidden).background(Backdrop().environment(\.look, look).ignoresSafeArea())
        .environment(\.colorScheme, look.scheme)
        .navigationTitle("Space Colors").navigationBarTitleDisplayMode(.inline)
        .onAppear { if browser.coloring == nil { browser.coloring = browser.state.spaces[i].name } }
        .onDisappear { browser.coloring = nil }
    }
}

/// The same from the menu of a space's icon.
struct SpaceColorsSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            SpaceColorsView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .presentationBackground { Backdrop().ignoresSafeArea() }
    }
}
#endif

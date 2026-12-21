#if canImport(UIKit)
import SwiftUI
import ValerieCore

extension Color {
    init(_ c: RGB) { self.init(.sRGB, red: c.r, green: c.g, blue: c.b) }
}

extension UIColor {
    convenience init(_ c: RGB) { self.init(red: c.r, green: c.g, blue: c.b, alpha: 1) }
}

/// The sidebar's colour tokens (ui/style.css), so a space looks the same on the phone as on the computer.
extension Theme {
    private var ink: Color { light ? .black : .white }
    var text: Color { Color(fg) }
    var dim: Color { Color(fg).opacity(light ? 0.62 : 0.6) }
    var pressed: Color { ink.opacity(light ? 0.05 : 0.07) }
    var active: Color { light ? .white.opacity(0.75) : .white.opacity(0.14) }
    var line: Color { ink.opacity(0.08) }
    var tile: Color { light ? .white.opacity(0.5) : .white.opacity(0.06) }
    var tint: Color { Color(accent) }
    /// The accent where it has to be read as text or a thin line on the space's own background.
    var accentText: Color {
        var c = accent
        for _ in 0..<12 where c.contrast(with: bg1) < 3.2 { c = c.mixed(with: fg, 0.15) }
        return Color(c)
    }
    var onAccent: Color { accent.luminance > 0.42 ? Color(RGB(r: 0.08, g: 0.07, b: 0.1)) : .white }
    var scheme: ColorScheme { light ? .light : .dark }

    static let privateTabs = Theme(light: false, bg1: RGB(hex: "#17161a")!, bg2: RGB(hex: "#050506")!, accent: RGB(hex: "#c9c4d6")!)
}

extension EnvironmentValues {
    @Entry var look = Theme.midnight
    /// `liquid_glass` in the space on screen.
    @Entry var liquid = false
}

extension Theme {
    /// What the window's background looks like along its top edge.
    var backdropTop: LinearGradient { LinearGradient(colors: [Color(bg1), Color(bg1.mixed(with: bg2, 0.12))], startPoint: .leading, endPoint: .trailing) }
}

/// The space's gradient with its accent glowing from the lower corner.
struct Backdrop: View {
    @Environment(\.look) private var look

    var body: some View {
        GeometryReader { g in
            LinearGradient(colors: [Color(look.bg1), Color(look.bg2)], startPoint: UnitPoint(x: 0.33, y: 0), endPoint: UnitPoint(x: 0.67, y: 1))
                .overlay {
                    RadialGradient(colors: [Color(look.accent).opacity(0.18), Color(look.accent).opacity(0)], center: UnitPoint(x: 0, y: 1),
                                   startRadius: 0, endRadius: max(g.size.width, g.size.height) * 0.7)
                }
        }
        .accessibilityHidden(true)
    }
}

/// Liquid Glass where the system has it, a thin material before that.
private struct Glass<S: Shape>: ViewModifier {
    var shape: S
    var look: Theme
    @Environment(\.liquid) private var liquid

    func body(content: Content) -> some View {
        let wash = look.light ? (liquid ? 0.34 : 0.5) : liquid ? 0.5 : 0.62
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.tint(Color(look.bg1).opacity(wash)).interactive(), in: shape)
        } else {
            content.background {
                shape.fill(.ultraThinMaterial).overlay(shape.fill(Color(look.bg1).opacity(wash)))
                    .overlay(shape.stroke(look.light ? Color.white.opacity(0.7) : .white.opacity(0.14), lineWidth: 0.75))
                    .shadow(color: .black.opacity(look.light ? 0.14 : 0.34), radius: 16, y: 6)
            }
        }
    }
}

/// Behind the tab list, the search field and the sidebar: the space's gradient, or with `liquid_glass` the page through tinted glass.
struct PanelBack<S: Shape>: View {
    var shape: S
    @Environment(\.look) private var look
    @Environment(\.liquid) private var liquid

    var body: some View {
        // More of the space's colour than in the small controls: there's text all over it.
        let wash = Color(look.bg1).opacity(0.5)
        if !liquid {
            Backdrop().clipShape(shape)
        } else if #available(iOS 26.0, *) {
            Color.clear.glassEffect(.regular.tint(wash), in: shape).accessibilityHidden(true)
        } else {
            shape.fill(.ultraThinMaterial).overlay(shape.fill(wash)).accessibilityHidden(true)
        }
    }
}

/// The sidebar's background from the edge of the screen to the page, and past it into the page's two corners, so the page looks rounded.
nonisolated struct SidebarShape: Shape {
    var radius: CGFloat
    /// The side of the screen, left or right, whatever way the language reads.
    var onRight: Bool
    /// How far the shape runs on past the screen on its other three sides, so that glass has no bright rim there.
    var past: CGFloat = 0

    /// How far it goes into the page: a continuous corner starts this much before the edge.
    static func reach(_ radius: CGFloat) -> CGFloat { (radius * 1.6).rounded(.up) }

    func path(in r: CGRect) -> Path {
        guard radius > 0 else { return Path(r) }
        let reach = min(Self.reach(radius), r.width), far = r.width + 4 * radius
        let page = CGRect(x: onRight ? r.minX + reach - far : r.maxX - reach, y: r.minY + past, width: far, height: max(0, r.height - 2 * past))
        return Path(r).subtracting(Path(roundedRect: page, cornerRadius: radius, style: .continuous))
    }

    var layoutDirectionBehavior: LayoutDirectionBehavior { .fixed }
}

extension View {
    func glass(_ shape: some Shape, look: Theme) -> some View { modifier(Glass(shape: shape, look: look)) }

    /// A 44-point target around a smaller mark.
    func target(_ w: CGFloat = 44, _ h: CGFloat = 44) -> some View { frame(minWidth: w, minHeight: h).contentShape(Rectangle()) }
}

struct PressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var still
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !still ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
            .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 12, style: .continuous))
            .hoverEffect(.highlight)
    }
}

extension ButtonStyle where Self == PressStyle { static var press: PressStyle { PressStyle() } }

enum Motion {
    /// The desktop's space switch: 180 ms, cubic-bezier(.2,.8,.2,1).
    static let space = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.18)
    static let move = Animation.spring(duration: 0.34, bounce: 0)
    static let fade = Animation.easeOut(duration: 0.16)

    /// The tab list or the sidebar on its way out or in, going on at the finger's own speed (points a second) over the points that are left.
    /// A finger still moving the other way carries it on a little before it turns, rather than stopping it dead.
    static func slide(over left: CGFloat = 0, speed: CGFloat = 0) -> Animation {
        .interpolatingSpring(duration: 0.22, bounce: 0, initialVelocity: abs(left) < 1 ? 0 : Double(min(25, max(-6, speed / left))))
    }
}

/// The V and its dot, on the same 1024-point grid as the app icon.
struct Mark: View {
    var size: CGFloat
    var ink: Color
    var dot: Color
    var draws = false
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var drawn: CGFloat = 0
    @State private var dotScale: CGFloat = 0

    private nonisolated struct Stroke: Shape {
        func path(in r: CGRect) -> Path {
            let k = r.width / 1024
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
            return Path { v in
                v.move(to: p(318, 340))
                v.addLine(to: p(462, 700))
                v.addQuadCurve(to: p(562, 700), control: p(512, 812))
                v.addLine(to: p(706, 340))
            }
        }
    }

    var body: some View {
        let animates = draws && !still
        ZStack {
            Stroke().trim(from: 0, to: animates ? drawn : 1).stroke(ink, style: StrokeStyle(lineWidth: 92 * size / 1024, lineCap: .round, lineJoin: .round))
            Circle().fill(dot).frame(width: 108 * size / 1024).scaleEffect(animates ? dotScale : 1)
                .position(x: 742 * size / 1024, y: 716 * size / 1024)
        }
        .frame(width: size, height: size)
        .environment(\.layoutDirection, .leftToRight)
        .onAppear {
            guard animates else { return }
            withAnimation(.timingCurve(0.25, 0.7, 0.3, 1, duration: 0.7)) { drawn = 1 }
            withAnimation(.spring(duration: 0.22, bounce: 0.35).delay(0.56)) { dotScale = 1 }
        }
        .accessibilityHidden(true)
    }
}

struct Wordmark: View {
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .largeTitle) private var size = 44
    var body: some View {
        (Text(verbatim: "valerie") + Text(verbatim: ".").foregroundColor(look.accentText))
            .font(.system(size: min(size, 64), weight: .bold)).tracking(-1.5).foregroundStyle(look.text)
            .accessibilityLabel(Text(verbatim: "Valerie"))
    }
}

/// Plays a `Feel`. Callers use `browser.feel(.snap)`, which follows `mobile.haptics`.
enum Haptic {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let soft = UIImpactFeedbackGenerator(style: .soft)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let heavy = UIImpactFeedbackGenerator(style: .heavy)
    private static let result = UINotificationFeedbackGenerator()

    private static func impact(_ f: Feel) -> UIImpactFeedbackGenerator? {
        switch f {
        case .snap, .threshold: light
        case .edge: soft
        case .lift, .drop: medium
        case .heavy: heavy
        case .done, .failed: nil
        }
    }

    private static var pace = OneAtATime()

    static func play(_ f: Feel, _ level: HapticLevel) {
        guard level.plays(f), pace.lets(f, at: ProcessInfo.processInfo.systemUptime) else { return }
        if let impact = impact(f) { impact.impactOccurred() } else { result.notificationOccurred(f == .done ? .success : .error) }
        #if DEBUG
        record(f)
        #endif
    }

    /// Wakes the motor for a second or two, so that a tick lands on its point and not after it.
    static func ready(_ f: Feel, _ level: HapticLevel) {
        if level.plays(f) { (impact(f) ?? result).prepare() }
    }

    #if DEBUG
    /// Nobody can feel a simulator, so tests read what was played from the file in VALERIE_HAPTICS, one per line.
    private static let log = ProcessInfo.processInfo.environment["VALERIE_HAPTICS"].map { URL(filePath: $0) }
    private static var played = ""
    private static func record(_ f: Feel) {
        guard let log else { return }
        played += f.rawValue + "\n"
        try? Data(played.utf8).write(to: log)
    }
    #endif
}

extension Browser {
    /// Only for what a finger just did, and once for each thing it did.
    func feel(_ f: Feel) { Haptic.play(f, config.mobile.haptics) }
    /// Before a swipe gets to its point.
    func feelSoon(_ f: Feel) { Haptic.ready(f, config.mobile.haptics) }
}

/// A space's icon from the settings: an emoji or symbol, or the first letter of its name.
struct SpaceIcon: View {
    var icon: String
    var name: String
    var size: CGFloat = 17
    var body: some View {
        Text(verbatim: icon.isEmpty ? String(name.prefix(1)) : String(icon.prefix(2))).font(.system(size: size, weight: .semibold)).lineLimit(1).fixedSize()
    }
}
#endif

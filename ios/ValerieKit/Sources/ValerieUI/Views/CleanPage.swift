#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// The first thing you see: a page full of ads, and one button that takes them off. The page is drawn here, so nothing is loaded.
struct CleanPage: View {
    var next: () -> Void
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var still
    /// How many pieces of junk have gone.
    @State private var gone = 0
    @State private var cleaning = false

    private var clean: Bool { gone == Junk.allCases.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Wordmark().padding(.bottom, 18)
            page.frame(maxWidth: .infinity).padding(.bottom, 26)
            Text(clean ? "That’s better." : "The web got loud.").font(.title.weight(.bold)).contentTransition(.opacity).accessibilityAddTraits(.isHeader).accessibilityIdentifier("clean-title")
            Text(clean ? "Valerie keeps ads, trackers and most cookie pop-ups away from the first page you open." : "Ads, pop-ups, and a video nobody asked for. Go on, clean it up.")
                .font(.body).foregroundStyle(look.dim).contentTransition(.opacity).padding(.top, 8).padding(.bottom, 24).fixedSize(horizontal: false, vertical: true)
            WideButton(clean ? "Continue" : "Clean It Up", prominent: true) { if clean { next() } else { sweep() } }
                .disabled(cleaning).accessibilityIdentifier(clean ? "setup-next" : "clean-up")
        }
        .animation(Motion.fade, value: clean)
    }

    private func sweep() {
        cleaning = true
        Task {
            for i in 1...Junk.allCases.count {
                withAnimation(still ? Motion.fade : .timingCurve(0.5, 0, 0.9, 0.6, duration: 0.42)) { gone = i }
                browser.feel(.snap)
                try? await Task.sleep(for: .milliseconds(still ? 60 : 150))
            }
            try? await Task.sleep(for: .milliseconds(still ? 100 : 380))
            browser.feel(.done)
            cleaning = false
        }
    }

    // MARK: the page

    /// In the order they go, the one on top first.
    private enum Junk: Int, CaseIterable { case cookies, video, bottom, middle, top }

    private func shows(_ j: Junk) -> Bool { gone <= j.rawValue }

    /// Off the page, each a little differently. With Reduce Motion they only fade.
    private func leaves(_ j: Junk) -> some ViewModifier { Leaves(away: !shows(j), still: still, turn: [-9, 16, 7, -13, 10][j.rawValue], aside: [-30, 90, -60, 50, -40][j.rawValue]) }

    private var page: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        return ZStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                ad("CONGRATULATIONS! You are visitor 1,000,000", "gift.fill", .orange, .top)
                Text("Chocolate Chip Cookies").font(.system(size: 21, weight: .bold, design: .serif)).foregroundStyle(ink).padding(.bottom, 10)
                cookies.frame(height: clean ? 128 : 74).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)).padding(.bottom, 12)
                lines([1, 0.94])
                ad("Doctors hate this one weird cookie", "exclamationmark.triangle.fill", .red, .middle)
                lines([0.97, 1, 0.62])
                ad("HOT DEALS near you. 97% OFF", "flame.fill", .purple, .bottom)
                if clean { lines([1, 0.9, 0.74]).transition(.opacity) }
                Spacer(minLength: 0)
            }
            .padding(16)
            video.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(.top, 128).padding(.trailing, 10).modifier(leaves(.video))
            banner.modifier(leaves(.cookies))
        }
        .frame(height: 372)
        .background(paper).clipShape(shape)
        .overlay(shape.strokeBorder(.black.opacity(0.08)))
        .shadow(color: .black.opacity(look.light ? 0.12 : 0.35), radius: 22, y: 10)
        .environment(\.colorScheme, .light).dynamicTypeSize(.large)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(clean ? "A cookie recipe, with nothing in the way" : "A cookie recipe, covered in ads, a video and a cookie pop-up")
    }

    private var ink: Color { Color(red: 0.16, green: 0.12, blue: 0.1) }
    private var paper: Color { Color(red: 0.995, green: 0.985, blue: 0.965) }

    private func lines(_ widths: [CGFloat]) -> some View {
        GeometryReader { g in
            VStack(alignment: .leading, spacing: 8) {
                ForEach(widths.indices, id: \.self) { Capsule().fill(ink.opacity(0.14)).frame(width: g.size.width * widths[$0], height: 7) }
            }
        }
        .frame(height: CGFloat(widths.count) * 15 - 8).padding(.bottom, 12)
    }

    /// The recipe's picture: three cookies on a table.
    private var cookies: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.98, green: 0.86, blue: 0.68), Color(red: 0.95, green: 0.72, blue: 0.55)], startPoint: .top, endPoint: .bottom)
            HStack(spacing: -10) { ForEach(0..<3, id: \.self) { Cookie(turn: Double($0) * 47).frame(width: 74, height: 74).offset(y: $0 == 1 ? 8 : -4) } }
        }
    }

    private func ad(_ words: LocalizedStringKey, _ symbol: String, _ color: Color, _ j: Junk) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 17, weight: .bold))
            Text(words).font(.system(size: 12, weight: .heavy)).lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            Text("Ad").font(.system(size: 9, weight: .bold)).padding(.horizontal, 5).padding(.vertical, 2).background(.white.opacity(0.28), in: RoundedRectangle(cornerRadius: 4))
        }
        .foregroundStyle(.white).padding(.horizontal, 10).frame(height: 38)
        .background(color.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        // The recipe closes up behind it while it's still falling.
        .modifier(leaves(j)).frame(height: shows(j) ? 50 : 0, alignment: .top).zIndex(1)
    }

    private var video: some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(red: 0.1, green: 0.1, blue: 0.14))
                .overlay { Image(systemName: "play.fill").font(.system(size: 18)).foregroundStyle(.white).offset(x: 1.5) }
            Image(systemName: "xmark").font(.system(size: 6, weight: .bold)).foregroundStyle(.white.opacity(0.6)).padding(6)
        }
        .frame(width: 108, height: 66).shadow(color: .black.opacity(0.3), radius: 8, y: 3)
    }

    private var banner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("We value your privacy").font(.system(size: 14, weight: .bold))
            Text("So we and our 1,437 partners would like all of it.").font(.system(size: 12)).opacity(0.7)
            HStack(spacing: 8) {
                Text("Accept All").font(.system(size: 12, weight: .bold)).foregroundStyle(.white).frame(maxWidth: .infinity).frame(height: 30).background(.blue, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text("Manage 1,437 Options").font(.system(size: 9)).opacity(0.5).lineLimit(1)
            }
        }
        .foregroundStyle(ink).padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 14, y: 2).padding(10)
    }
}

/// Falls off the page.
private struct Leaves: ViewModifier {
    var away: Bool, still: Bool
    var turn: Double, aside: CGFloat

    func body(content: Content) -> some View {
        content.rotationEffect(.degrees(away && !still ? turn : 0)).offset(x: away && !still ? aside : 0, y: away && !still ? 420 : 0).opacity(away ? 0 : 1)
    }
}

private struct Cookie: View {
    var turn: Double
    private static let chips: [(x: CGFloat, y: CGFloat, r: CGFloat)] = [(0.32, 0.3, 0.075), (0.62, 0.26, 0.06), (0.48, 0.52, 0.08), (0.74, 0.55, 0.07), (0.27, 0.62, 0.06), (0.55, 0.77, 0.07)]

    var body: some View {
        Canvas { c, s in
            let all = Path(ellipseIn: CGRect(origin: .zero, size: s).insetBy(dx: 2, dy: 2))
            c.fill(all, with: .linearGradient(Gradient(colors: [Color(red: 0.87, green: 0.62, blue: 0.36), Color(red: 0.72, green: 0.45, blue: 0.22)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: s.height)))
            for h in Self.chips {
                let r = h.r * s.width
                c.fill(Path(ellipseIn: CGRect(x: h.x * s.width - r, y: h.y * s.height - r, width: 2 * r, height: 2 * r)), with: .color(Color(red: 0.27, green: 0.15, blue: 0.09)))
            }
        }
        .rotationEffect(.degrees(turn)).shadow(color: .black.opacity(0.18), radius: 4, y: 3)
    }
}
#endif

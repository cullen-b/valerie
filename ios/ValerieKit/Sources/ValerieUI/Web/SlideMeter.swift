#if canImport(UIKit)
import UIKit

/// What is worked out and laid out while the sidebar slides, and where it is at each frame. Tests read it from the file in VALERIE_SLIDES,
/// one line for each, with milliseconds since the slide began.
enum SlideMeter {
    static func note(_ what: @autoclosure () -> String) {
        #if DEBUG
        if log != nil, let began { lines.append("\(Int((CACurrentMediaTime() - began) * 1000)) \(what())") }
        #endif
    }

    static func moves(_ spot: SidebarSpot) {
        #if DEBUG
        guard log != nil else { return }
        ends = .infinity
        guard began == nil else { return }
        (began, lines) = (CACurrentMediaTime(), [])
        ticker.spot = spot
        let l = CADisplayLink(target: ticker, selector: #selector(Ticker.tick))
        l.add(to: .main, forMode: .common)
        link = l
        #endif
    }

    static func rests() {
        #if DEBUG
        note("rests")
        ends = CACurrentMediaTime() + 0.6
        #endif
    }

    #if DEBUG
    private static let log = ProcessInfo.processInfo.environment["VALERIE_SLIDES"].map { URL(filePath: $0) }
    private static var lines: [String] = [], began: CFTimeInterval?, ends = CFTimeInterval.infinity, link: CADisplayLink?
    private static let ticker = Ticker()

    private final class Ticker: NSObject {
        var spot: SidebarSpot?
        @objc func tick() {
            note("frame \(String(format: "%.3f", spot?.at ?? -1))")
            guard CACurrentMediaTime() > ends, let log else { return }
            link?.invalidate()
            began = nil
            try? Data(lines.joined(separator: "\n").utf8).write(to: log)
        }
    }
    #endif
}
#endif

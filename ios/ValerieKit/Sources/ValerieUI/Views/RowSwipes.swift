#if canImport(UIKit)
import Observation
import SwiftUI
import ValerieCore

/// The row under a finger, and how far it has been pushed aside.
@Observable final class SwipedRow {
    fileprivate(set) var id: TabID?
    fileprivate(set) var offset: CGFloat = 0
    /// Letting go now does it.
    fileprivate(set) var armed = false
    @ObservationIgnored fileprivate var gone = false
    var run: (RowSwipe.Side) -> Void = { _ in }
}

extension Browser {
    func keep(_ id: TabID) {
        guard let place = state.place(of: id) else { return }
        let name = state.spaces[place.space].kind == .mobile ? String(localized: "Saved to \(state.spaces[place.space].name)") : String(localized: "Kept")
        var done: BrowserState.JustSaved?
        withAnimation(Motion.move) { edit { done = $0.keep(id) } }
        guard let done else { return }
        feel(.done)
        say(name, action: ("Undo", { [weak self] in withAnimation(Motion.move) { self?.edit { $0.undoSave(done) } } }))
    }
}

/// Moves one row at a time with your finger. The list asks it first, so a row never scrolls and slides at once.
final class RowSwiper: NSObject, UIGestureRecognizerDelegate {
    let pan = UIPanGestureRecognizer()
    let row = SwipedRow()
    private unowned let list: TabList
    private var rule = RowSwipe(width: 0, close: .none, keep: .none)
    private var tick = Crossing()
    /// On a tab. Sideways over anything else in the list does nothing, but it isn't a tap on it either.
    private var onTab = false
    /// Where the finger came down. The recognizer's own distance leaves out whatever happened before it was sure.
    private(set) var landed = CGPoint.zero

    init(_ l: TabList) {
        list = l
        super.init()
        pan.addTarget(self, action: #selector(moved))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        l.addGestureRecognizer(pan)
        l.panGestureRecognizer.require(toFail: pan)
        row.run = { [weak self] side in self?.act(side) }
    }

    private var sign: CGFloat { list.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1 }

    func rule(for id: TabID, from x: CGFloat = 0, start: CGFloat = 0) -> RowSwipe {
        let b = list.browser, m = b.config.mobile, wide = list.window?.bounds.width ?? list.bounds.width, at = list.convert(CGPoint(x: x, y: 0), to: nil).x
        // A finger gets almost to the edge of the screen, not onto it.
        let before = max(0, at - 6), after = max(0, wide - at - 6)
        return RowSwipe(width: max(1, list.bounds.width - list.sides.leading - list.sides.trailing), close: !b.canClose(id) ? .none : m.swipeCloses ? .full : .button,
                        keep: m.swipeKeeps && b.state.canKeep(id) ? .full : .none,
                        closeRoom: sign > 0 ? before : after, keepRoom: sign > 0 ? after : before, start: start)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if pan.state == .possible, pan.numberOfTouches == 0 { landed = touch.location(in: list) }
        return !list.changesSpace(at: touch.location(in: list))
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        let v = pan.velocity(in: list)
        return abs(v.x) > abs(v.y) * 1.2 && list.browser.dragging == nil
    }

    @objc private func moved() {
        func distance() -> CGFloat { rule.distance((pan.location(in: list).x - landed.x) * sign) }
        switch pan.state {
        case .began:
            let tab = list.tab(at: landed)
            onTab = tab != nil
            guard let id = tab else { return _ = putBack() }
            if row.id != id { putBack(animated: false) }
            rule = rule(for: id, from: landed.x, start: row.id == id ? row.offset : 0)
            (row.id, row.gone, tick) = (id, false, Crossing())
            if list.browser.closingTabs { list.browser.holdList(resting: false) }
            list.browser.feelSoon(.threshold)
        case .changed:
            guard onTab, row.id != nil else { return }
            let d = distance()
            row.offset = rule.offset(d)
            let armed = rule.armed(d) != nil
            if tick.moved(past: armed) { list.browser.feel(.threshold) }
            if armed != row.armed { withAnimation(Motion.space) { row.armed = armed } }
        case .ended:
            guard onTab, row.id != nil else { return }
            let d = distance(), speed = pan.velocity(in: list).x * sign, end = rule.end(d, speed: speed)
            #if DEBUG
            Log.line("swipe", "row let go at \(Int(d)) (recognized \(Int(pan.translation(in: list).x * sign))) of \(Int(rule.far(d < 0 ? .close : .keep))), \(Int(speed)) pt/s: \(end)")
            #endif
            if list.browser.closingTabs { list.browser.holdList() }
            // A flick never got to the point, so it ticks as the finger lifts.
            if case .does = end, tick.ended(acts: true) { list.browser.feel(.threshold) }
            switch end {
            case .back: putBack()
            case .shows(let side): withAnimation(Motion.move) { (row.offset, row.armed) = (side == .close ? -RowSwipe.button : RowSwipe.button, false) }
            case .does(let side): act(side, swiped: true)
            }
        case .cancelled, .failed:
            if list.browser.closingTabs { list.browser.holdList() }
            putBack()
        default: break
        }
    }

    /// `swiped`: the swipe already had its tick, so closing adds none.
    private func act(_ side: RowSwipe.Side, swiped: Bool = false) {
        guard let id = row.id, !row.gone else { return }
        let browser = list.browser
        // A Today tab leaves with the movement that closed it; a saved one stays in the list, only its page goes.
        guard side == .close, !browser.state.isSaved(id) else {
            putBack()
            return side == .close ? browser.close(id, quietly: swiped) : browser.keep(id)
        }
        row.gone = true
        withAnimation(.easeOut(duration: UIAccessibility.isReduceMotionEnabled ? 0.01 : 0.16)) { row.offset = -rule.width - 24 } completion: {
            browser.holdList()
            browser.close(id, quietly: swiped)
        }
    }

    /// Whether a row stood aside, so that a tap only puts it back.
    @discardableResult func putBack(animated: Bool = true) -> Bool {
        guard row.id != nil, !row.gone else { return false }
        let was = row.offset != 0
        withAnimation(animated ? Motion.move : nil) { (row.offset, row.armed) = (0, false) }
        return was
    }

    /// The list changed: a row that left it takes its place aside with it.
    func listChanged(_ ids: Set<TabID>) {
        guard let id = row.id, !ids.contains(id) else { return }
        (row.id, row.offset, row.armed, row.gone) = (nil, 0, false, false)
    }
}

/// A row with its two buttons behind it.
struct Swipable: ViewModifier {
    var id: TabID
    var saved: Bool
    @Environment(SwipedRow.self) private var swiped
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    func body(content: Content) -> some View {
        let x = swiped.id == id ? swiped.offset : 0
        content.offset(x: x).background(alignment: x < 0 ? .trailing : .leading) { if x != 0 { button(x < 0 ? .close : .keep, width: abs(x)) } }
    }

    private func button(_ side: RowSwipe.Side, width: CGFloat) -> some View {
        let closing = side == .close, mobile = browser.space.kind == .mobile, armed = swiped.armed
        let symbol = closing ? (saved ? "minus" : "xmark") : mobile ? "bookmark.fill" : "tray.full.fill", name = closing ? String(localized: "Close") : mobile ? String(localized: "Save") : String(localized: "Keep")
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return Button { swiped.run(side) } label: {
            VStack(spacing: 2) {
                Image(systemName: symbol).font(.system(size: 14, weight: .bold)).scaleEffect(armed ? 1.2 : 1)
                Text(verbatim: name).font(.caption2.weight(.semibold))
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(closing ? Color.white : look.onAccent).fixedSize()
            // The label goes to the row's side once letting go does it.
            .frame(width: RowSwipe.button - 6).opacity(armed ? 1 : min(1, max(0, (width - 20) / 36)))
            .frame(width: max(0, width - 6), alignment: closing == armed ? .leading : .trailing)
            .frame(maxHeight: .infinity)
            .background(closing ? Color(red: 0.84, green: 0.2, blue: 0.24).opacity(armed ? 1 : 0.86) : look.tint.opacity(armed ? 1 : 0.86), in: shape)
            .clipShape(shape).contentShape(Rectangle())
        }
        .buttonStyle(.press).padding(.vertical, 1)
        .accessibilityLabel(Text(verbatim: name)).accessibilityIdentifier(closing ? "swipe-close" : "swipe-keep")
    }
}
#endif

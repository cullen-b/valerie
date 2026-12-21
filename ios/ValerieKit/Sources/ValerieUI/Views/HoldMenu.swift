#if canImport(UIKit)
import UIKit
import ValerieCore

/// Opens a tab's menu when a finger holds the tab without moving, or lets go of it without having moved. Until then every
/// movement is a drag. The system's own menu comes sooner and then keeps a finger that goes towards it from dragging.
final class HoldMenu: NSObject, UIGestureRecognizerDelegate {
    typealias Found = (place: CGRect, entries: () -> [MenuEntry])
    private unowned let host: UIView
    private let browser: () -> Browser
    private let find: (CGPoint) -> Found?
    private let endLift: () -> Void
    private weak var finger: UITouch?
    private var landed = CGPoint.zero
    private var opens: Task<Void, Never>?
    private var opened = false

    init(on host: UIView, browser: @escaping () -> Browser, endLift: @escaping () -> Void, find: @escaping (CGPoint) -> Found?) {
        (self.host, self.browser, self.endLift, self.find) = (host, browser, endLift, find)
        super.init()
        let press = UILongPressGestureRecognizer(target: self, action: #selector(held))
        press.minimumPressDuration = 0.4
        press.delegate = self
        host.addGestureRecognizer(press)
    }

    /// A finger is down on something whose menu is ours to open. The system's stays for pointers and VoiceOver.
    var waits: Bool { finger.map { [.began, .moved, .stationary].contains($0.phase) } ?? false }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        opens?.cancel()
        (finger, opened) = (nil, false)
        MenuButton.closeOpen()
        // Before iOS 17.4 there's no way to open a menu without a finger on it.
        guard #available(iOS 17.4, *), touch.type == .direct else { return false }
        landed = touch.location(in: host)
        guard find(landed) != nil else { return false }
        finger = touch
        let after = browser().config.mobile.tabMenuAfter, since = touch.timestamp
        if after > 0 {
            opens = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0.5, after) - (ProcessInfo.processInfo.systemUptime - since)))
                if !Task.isCancelled { self?.stayed() }
            }
        }
        return true
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    private func still(_ p: CGPoint) -> Bool { browser().dragging == nil && hypot(p.x - landed.x, p.y - landed.y) < 10 }

    private func stayed() {
        let pans = (host.gestureRecognizers ?? []).contains { $0 is UIPanGestureRecognizer && [.began, .changed].contains($0.state) }
        guard waits, !pans, let finger, still(finger.location(in: host)) else { return }
        open()
    }

    @objc private func held(_ g: UILongPressGestureRecognizer) {
        guard [.ended, .cancelled, .failed].contains(g.state) else { return }
        if g.state == .ended {
            opens?.cancel()
            if !opened, still(g.location(in: host)) { open() }
        }
    }

    private func open() {
        guard let found = find(landed) else { return }
        opened = true
        endLift()
        MenuButton.open(found.entries(), at: found.place, in: host)
    }
}

/// A menu that opens without a finger on it. The button is only there while its menu is.
final class MenuButton: UIButton {
    private weak static var shown: MenuButton?

    /// On an iPad, fingers reach the list while a menu is open, and a second one could open beside it.
    static func closeOpen() { shown?.contextMenuInteraction?.dismissMenu() }

    static func open(_ entries: [MenuEntry], at place: CGRect, in host: UIView) {
        guard #available(iOS 17.4, *), !entries.isEmpty else { return }
        closeOpen()
        let b = MenuButton(frame: place)
        shown = b
        b.menu = UIMenu(children: entries.map(\.element))
        b.showsMenuAsPrimaryAction = true
        b.accessibilityElementsHidden = true
        host.addSubview(b)
        b.performPrimaryAction()
    }

    override func contextMenuInteraction(_ i: UIContextMenuInteraction, willEndFor c: UIContextMenuConfiguration, animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(i, willEndFor: c, animator: animator)
        guard let animator else { return removeFromSuperview() }
        animator.addCompletion { [weak self] in self?.removeFromSuperview() }
    }
}
#endif

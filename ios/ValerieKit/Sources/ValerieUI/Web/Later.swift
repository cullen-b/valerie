#if canImport(UIKit)
import ValerieCore

// Each of these moves to a file of its own once it's built.
extension Browser {
    var canAskPage: Bool { false }
    func askPage() {}
    var canSendTab: Bool { false }
    func sendTab() {}
}
#endif

import Foundation

/// The steps of the first setup, in order. Which of them this device gets is in `SetupPlace`.
public enum SetupStep: Int, Sendable, CaseIterable {
    /// A page full of ads that you clean with a tap.
    case cleanPage
    case bookmarks, colors, sync
    /// Your spaces, once sync brought them.
    case spaces
    case notify, defaultBrowser, usage

    /// The step after `now`, or the first one; nil when you're done.
    public static func after(_ now: SetupStep?, in p: SetupPlace) -> SetupStep? {
        allCases.first { $0.rawValue > now?.rawValue ?? -1 && p.has($0) }
    }

    /// How far along `self` is, for the marks at the top.
    public func progress(in p: SetupPlace) -> (at: Int, of: Int) {
        // What only comes with sync isn't counted before it's there, so the marks never promise more than there is.
        let all = Self.allCases.filter { p.has($0) || $0 == self }
        return (all.firstIndex(of: self) ?? 0, all.count)
    }
}

/// What the setup has to know about this device.
public struct SetupPlace: Sendable, Equatable {
    public var cleanPage = true, bookmarks = true, colors = true, sync = true
    public var synced = false
    public var notify = false, defaultBrowser = false, usage = false

    public init() {}

    public func has(_ s: SetupStep) -> Bool {
        switch s {
        case .cleanPage: cleanPage
        case .bookmarks: bookmarks
        case .colors: colors
        case .sync: sync
        case .spaces: synced
        case .notify: notify
        case .defaultBrowser: defaultBrowser
        case .usage: usage
        }
    }
}

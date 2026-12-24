#if canImport(UIKit)
import SwiftUI
import ValerieCore
import ValerieLinks

/// What comes from outside the app: links, Siri and Shortcuts, Control Center, widgets and the share sheet.
extension Browser {
    /// A web address that another app hands over, or one of Valerie's own links.
    func openFromOutside(_ url: URL) {
        guard !vpn.takes(url) else { return }
        guard let r = OutsideRequest.webAddress(url.absoluteString).map({ .open($0) }) ?? OutsideRequest(link: url) else { return Log.line("outside", "a link that does nothing here") }
        act(on: r)
    }

    /// A locked private space stays as it is: whatever isn't for it goes to another one.
    func act(on r: OutsideRequest) {
        if case .open = r {} else if !device.welcomed { return }
        guard r != .show else { return takeShared() }
        (sheet, commandBar) = (nil, nil)
        showTabs(false)
        if r != .privateTab, privateHidden, space.kind == .private { leavePrivate() }
        switch r {
        case .show: break
        case .open(let url, let name):
            if let i = name.flatMap(index(ofSpace:)) { open(url.absoluteString, in: i) } else { go(url.absoluteString, newTab: true) }
        case .search(let words?): open(Routing.search(words, searchEngine: searchEngine))
        case .search(nil): commandBar = .newTab
        case .newTab: home()
        case .privateTab:
            startPrivate()
            if !privateHidden { commandBar = .newTab }
        case .readingList: sheet = .readingList
        case .space(let name): if let i = index(ofSpace: name) { go(toSpace: i) }
        }
    }

    private func index(ofSpace name: String) -> Int? { state.spaces.firstIndex { $0.name == name && $0.kind != .private } }

    /// Pages from the share sheet. It can't open Valerie for certain, so they may have waited for this.
    func takeShared() {
        guard device.welcomed, !store.waitsForUnlock else { return }
        Task {
            for s in await Task.detached(operation: { SharedLinks.take() }).value {
                guard let url = OutsideRequest.webAddress(s.url) else { continue }
                if s.later, config.mobile.readingList { keepToRead(s.url, title: s.title.isEmpty ? Routing.site(s.url) : s.title) } else { act(on: .open(url)) }
            }
        }
    }

    // MARK: Siri and Shortcuts

    /// Why an action does nothing, in words for the person who runs it.
    public enum Refusal: Error, CustomLocalizedStringResourceConvertible {
        case off, pageOff, noPage, noReadingList, notWeb, locked, noSpace

        public var localizedStringResource: LocalizedStringResource {
            switch self {
            case .off: "Actions are turned off in Valerie’s settings."
            case .pageOff: "Valerie’s settings don’t let actions read the page you have open."
            case .noPage: "No page is open in Valerie."
            case .noReadingList: "The reading list is turned off in Valerie’s settings."
            case .notWeb: "Valerie opens only web addresses, which start with http or https."
            case .locked: "Unlock your device first."
            case .noSpace: "That space isn’t in Valerie any more."
            }
        }
    }

    private func allowed() throws {
        guard !store.waitsForUnlock else { throw Refusal.locked }
        guard config.mobile.shortcuts else { throw Refusal.off }
    }

    public func run(_ r: OutsideRequest) throws {
        try allowed()
        if case .open(_, let name?) = r, index(ofSpace: name) == nil { throw Refusal.noSpace }
        if case .space(let name) = r, index(ofSpace: name) == nil { throw Refusal.noSpace }
        act(on: r)
    }

    /// Every space but the private one, in your order.
    public var spaceNames: [String] { state.spaces.filter { $0.kind != .private }.map(\.name) }

    public func saveForLater(_ url: URL, title: String) throws {
        try allowed()
        guard config.mobile.readingList else { throw Refusal.noReadingList }
        keepToRead(url.absoluteString, title: title.isEmpty ? Routing.site(url.absoluteString) : title)
        // The system may stop the app as soon as the action is done.
        store.flush()
    }

    /// The page on screen. With private tabs there it's as if none were open: an action mustn't tell that they are.
    public func currentPage() throws -> (url: URL, title: String) {
        try allowed()
        guard config.mobile.shortcutsReadPage else { throw Refusal.pageOff }
        guard space.kind != .private, let t = activeTab.flatMap({ state.tabs[$0] }), let url = OutsideRequest.webAddress(t.url) else { throw Refusal.noPage }
        return (url, t.displayTitle)
    }
}
#endif
#if canImport(UIKit)
import SwiftUI
import ValerieCore
import ValerieLinks

/// What comes from outside the app: links, Siri and Shortcuts, Control Center, widgets and the share sheet.
extension Browser {
    /// A web address that another app hands over, or one of Valerie's own links.
    func openFromOutside(_ url: URL) {
        guard !vpn.takes(url) else { return }
        guard let r = OutsideRequest.webAddress(url.absoluteString).map({ .open($0) }) ?? OutsideRequest(link: url) else { return Log.line("outside", "a link that does nothing here") }
        act(on: r)
    }

    /// A locked private space stays as it is: whatever isn't for it goes to another one.
    func act(on r: OutsideRequest) {
        if case .open = r {} else if !device.welcomed { return }
        (sheet, commandBar) = (nil, nil)
        showTabs(false)
        if r != .privateTab, privateHidden, space.kind == .private { leavePrivate() }
        switch r {
        case .show: break
        case .open(let url, let name):
            if let i = name.flatMap(index(ofSpace:)) { open(url.absoluteString, in: i) } else { go(url.absoluteString, newTab: true) }
        case .search(let words?): open(Routing.search(words, searchEngine: searchEngine))
        case .search(nil): commandBar = .newTab
        case .newTab: home()
        case .privateTab:
            startPrivate()
            if !privateHidden { commandBar = .newTab }
        case .readingList: sheet = .readingList
        case .space(let name): if let i = index(ofSpace: name) { go(toSpace: i) }
        }
    }

    private func index(ofSpace name: String) -> Int? { state.spaces.firstIndex { $0.name == name && $0.kind != .private } }

    /// Pages from the share sheet. It can't open Valerie for certain, so they may have waited for this.
    func takeShared() {
        guard device.welcomed, !store.waitsForUnlock else { return }
        Task {
            for s in await Task.detached(operation: { SharedLinks.take() }).value {
                guard let url = OutsideRequest.webAddress(s.url) else { continue }
                if s.later, config.mobile.readingList { keepToRead(s.url, title: s.title.isEmpty ? Routing.site(s.url) : s.title) } else { act(on: .open(url)) }
            }
        }
    }

    // MARK: Siri and Shortcuts

    /// Why an action does nothing, in words for the person who runs it.
    public enum Refusal: Error, CustomLocalizedStringResourceConvertible {
        case off, pageOff, noPage, noReadingList, notWeb, locked, noSpace

        public var localizedStringResource: LocalizedStringResource {
            switch self {
            case .off: "Actions are turned off in Valerie’s settings."
            case .pageOff: "Valerie’s settings don’t let actions read the page you have open."
            case .noPage: "No page is open in Valerie."
            case .noReadingList: "The reading list is turned off in Valerie’s settings."
            case .notWeb: "Valerie opens only web addresses, which start with http or https."
            case .locked: "Unlock your device first."
            case .noSpace: "That space isn’t in Valerie any more."
            }
        }
    }

    private func allowed() throws {
        guard !store.waitsForUnlock else { throw Refusal.locked }
        guard config.mobile.shortcuts else { throw Refusal.off }
    }

    public func run(_ r: OutsideRequest) throws {
        try allowed()
        if case .open(_, let name?) = r, index(ofSpace: name) == nil { throw Refusal.noSpace }
        if case .space(let name) = r, index(ofSpace: name) == nil { throw Refusal.noSpace }
        act(on: r)
    }

    /// Every space but the private one, in your order.
    public var spaceNames: [String] { state.spaces.filter { $0.kind != .private }.map(\.name) }

    public func saveForLater(_ url: URL, title: String) throws {
        try allowed()
        guard config.mobile.readingList else { throw Refusal.noReadingList }
        keepToRead(url.absoluteString, title: title.isEmpty ? Routing.site(url.absoluteString) : title)
        // The system may stop the app as soon as the action is done.
        store.flush()
    }

    /// The page on screen. With private tabs there it's as if none were open: an action mustn't tell that they are.
    public func currentPage() throws -> (url: URL, title: String) {
        try allowed()
        guard config.mobile.shortcutsReadPage else { throw Refusal.pageOff }
        guard space.kind != .private, let t = activeTab.flatMap({ state.tabs[$0] }), let url = OutsideRequest.webAddress(t.url) else { throw Refusal.noPage }
        return (url, t.displayTitle)
    }
}
#endif

import Foundation

/// A space that you made, renamed or removed on this phone, in its file for computers (`SpaceEdit` in src/space_edits.rs).
public struct SpaceEdit: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case add, rename, remove }
    public var kind: Kind
    public var name: String
    /// Its new name.
    public var to: String?
    /// Whose sign-ins a new space shares.
    public var profile: String?
    public var at: Int
    /// A computer has it in the settings. The others still need to hear of it, or they'd bring the old space back.
    public var done: Bool?
}

/// What you did to the spaces on this phone. It shows here at once. A computer writes it into the settings that sync and says so in
/// its file; until then this phone puts it on top of the settings, and reads other devices' files as if they had heard of it.
/// Without sync it stays that way.
public struct SpaceEdits: Codable, Sendable, Equatable {
    struct Entry: Codable, Sendable, Equatable {
        var edit: SpaceEdit
        /// It was in this phone's file, so a computer may have seen it.
        var sent = false
    }
    var entries: [Entry] = []
    /// A space without a `profile` in the settings has one of its own name here. Renamed, it keeps the sign-ins it had.
    var profiles: [String: String] = [:]
    /// The newest edit that a computer has taken.
    var heard = 0
    /// Which repo or cloud they're for.
    var place: String?

    /// How long computers that sleep can still hear of one.
    static let patience = 30 * 86_400

    public init() {}

    var pending: [SpaceEdit] { entries.map(\.edit).filter { $0.done != true } }

    // MARK: what you do

    private var last: SpaceEdit? { entries.last.flatMap { $0.sent || $0.edit.done == true ? nil : $0.edit } }

    private mutating func append(_ kind: SpaceEdit.Kind, _ name: String, to: String? = nil, profile: String? = nil, now: Int) {
        let at = max(now, (entries.last?.edit.at ?? 0) + 1, heard + 1)
        entries.append(Entry(edit: SpaceEdit(kind: kind, name: name, to: to, profile: profile, at: at)))
    }

    public mutating func add(_ name: String, profile: String?, now: Int) {
        append(.add, name, profile: profile, now: now)
        // Also once it's in the settings, where a computer without that profile leaves it out.
        profiles[name] = profile
    }

    public mutating func rename(_ name: String, to new: String, in config: AppConfig, now: Int) {
        guard name != new else { return }
        if let c = config.spaces.first(where: { $0.name == name }), c.profile == nil { profiles[new] = name } else { profiles[new] = profiles[name] }
        profiles[name] = nil
        // What nobody saw yet becomes one edit.
        if let l = last, l.kind == .add, l.name == name {
            entries[entries.count - 1].edit.name = new
        } else if let l = last, l.kind == .rename, l.to == name {
            if l.name == new { entries.removeLast() } else { entries[entries.count - 1].edit.to = new }
        } else {
            append(.rename, name, to: new, now: now)
        }
    }

    public mutating func remove(_ name: String, now: Int) {
        profiles[name] = nil
        if let l = last, l.kind == .add, l.name == name {
            entries.removeLast()
        } else if let l = last, l.kind == .rename, l.to == name {
            entries.removeLast()
            append(.remove, l.name, now: now)
        } else {
            append(.remove, name, now: now)
        }
    }

    // MARK: sync

    /// The first look at another repo or cloud. What you renamed or removed before was about this phone alone, so nothing of it goes
    /// there; spaces that only this phone has join the ones that are there. `was` and `base` are the settings until now, with and without your edits.
    public mutating func meet(_ place: String, was: AppConfig, base: AppConfig, next: AppConfig, now: Int) {
        guard self.place != place else { return }
        let own = was.spaces.filter { !base.hasSpace($0.name) && !next.hasSpace($0.name) }
        entries = []
        self.place = place
        for s in own { add(s.name, profile: s.profile, now: now) }
    }

    public mutating func forgetSync() { place = nil }

    /// Computers say in their files which edits they took.
    public mutating func hear(_ devices: [DeviceTabs], me: String, now: Int) {
        heard = max(heard, devices.compactMap { $0.mobile == nil ? $0.took_space_edits?[me] : nil }.max() ?? 0)
        for i in entries.indices where entries[i].edit.at <= heard { entries[i].edit.done = true }
        entries.removeAll { $0.edit.done == true && now - $0.edit.at > Self.patience }
    }

    /// Somebody who synced before this phone could change spaces has met the place already.
    public mutating func syncs(with place: String?) { if self.place == nil { self.place = place } }

    /// The other devices' files as they will be once those devices have heard of your edits. `base` is the settings that sync.
    public func follow(_ devices: [DeviceTabs], me: String, base: AppConfig) -> [DeviceTabs] {
        var all = devices
        for e in entries.map(\.edit) {
            let new = e.to ?? "", since = since(e)
            let there = all.compactMap { d in called(e, by: d.took_space_edits?[me] ?? 0).flatMap(d.space)?.pages }.reduce(into: Set<String>()) { $0.formUnion($1) }
            for i in all.indices where e.at > all[i].took_space_edits?[me] ?? 0 {
                guard let old = all[i].space(e.name) else { continue }
                // A Valerie that can't follow takes a new space with the name for the old one.
                let another = e.done == true && base.hasSpace(e.name) && old.modified > since
                switch e.kind {
                case .add: break
                case .remove: if !another { all[i].drop(e.name) }
                case .rename:
                    if e.done != true {
                        // One with your new name is another space. The first computer to hear of this makes them one.
                        if !BrowserState.sameName(e.name, new) { all[i].drop(new) }
                    } else if let own = all[i].space(new), !BrowserState.sameName(e.name, new) {
                        // A space of its own by that name joins this one once the computer has heard. A Valerie from before this
                        // has the old one next to the new one.
                        if own.modified == 0 || !another && own.isOther(than: old, there) { all[i].drop(new) } else if !another { all[i].drop(e.name) }
                    }
                    all[i].rename(e.name, to: new)
                }
            }
        }
        return all
    }

    /// What a computer that has heard of your edits until `took` calls the space of a rename: it can have had more names since.
    private func called(_ e: SpaceEdit, by took: Int) -> String? { SpaceEdit.name(after: e, then: entries.map(\.edit).filter { $0.at <= took }, heard: e.at <= took) }

    /// Since when a list with the old name can be another space's: when you made one with that name, or else the edit itself.
    private func since(_ e: SpaceEdit) -> Int {
        entries.map(\.edit).first { $0.at > e.at && ($0.kind == .add ? BrowserState.sameName($0.name, e.name) : $0.to.map { BrowserState.sameName($0, e.name) } ?? false) }?.at ?? e.at
    }

    /// This phone's own file, as it was found, with the names that the spaces have by now.
    public func follow(own: DeviceTabs, in state: BrowserState) -> DeviceTabs {
        var d = own
        for e in entries.map(\.edit) {
            // It has the old names of what was still on its way then, and heard of nothing after that.
            let then = own.space_edits.map { list in list.first { $0.at == e.at && $0.kind == e.kind }.map { $0.done != true && e.kind == .rename } ?? true }
            guard then ?? (e.done != true || state.sharedSpace(named: e.name) == nil) else { continue }
            switch e.kind {
            case .add: break
            case .rename: d.rename(e.name, to: e.to ?? e.name)
            case .remove: d.drop(e.name)
            }
        }
        return d
    }

    /// This phone's file as computers know the spaces: under their old names until one of them has renamed them. One that can't do
    /// that would take the new name for another space.
    public func asComputersKnow(_ d: DeviceTabs) -> DeviceTabs {
        var d = d
        for e in pending.reversed() where e.kind == .rename {
            // A new space that got the old name goes along once the computers know that it's another one.
            if let to = e.to, !BrowserState.sameName(to, e.name), d.space(to) != nil { d.drop(e.name) }
            d.rename(e.to ?? "", to: e.name)
        }
        d.space_edits = entries.isEmpty ? nil : entries.map(\.edit)
        return d
    }

    public var outgoing: [SpaceEdit] { entries.map(\.edit) }

    public mutating func sending(_ edits: [SpaceEdit]) {
        for i in entries.indices where edits.contains(entries[i].edit) { entries[i].sent = true }
    }
}

extension SpaceEdit {
    static func name(after e: SpaceEdit, then later: [SpaceEdit], heard: Bool) -> String? {
        guard heard, var name = e.to else { return nil }
        for l in later where l.at > e.at && BrowserState.sameName(l.name, name) {
            if l.kind == .remove { return nil }
            if l.kind == .rename { name = l.to ?? name }
        }
        return name
    }
}

extension SyncedSpace {
    var pages: Set<String> {
        func walk(_ nodes: [SyncNode]) -> [String] { nodes.flatMap { n in switch n { case .tab(_, let url, _): [url]; case .folder(_, let c): walk(c) } } }
        return Set(walk(tree + kept))
    }

    /// Whether a list by a space's new name is another space than the renamed one: they have nothing in common.
    func isOther(than old: SyncedSpace, _ there: Set<String>) -> Bool {
        !pages.isEmpty && !(old.pages.isEmpty && there.isEmpty) && pages.isDisjoint(with: old.pages) && pages.isDisjoint(with: there)
    }
}

extension DeviceTabs {
    func space(_ name: String) -> SyncedSpace? { spaces.first { BrowserState.sameName($0.name, name) } }

    mutating func drop(_ name: String) { spaces.removeAll { BrowserState.sameName($0.name, name) } }

    mutating func rename(_ name: String, to new: String) {
        guard let i = spaces.firstIndex(where: { BrowserState.sameName($0.name, name) }),
              !spaces.indices.contains(where: { $0 != i && BrowserState.sameName(spaces[$0].name, new) }) else { return }
        spaces[i].name = new
    }
}

extension AppConfig {
    public func hasSpace(_ name: String) -> Bool { spaces.contains { BrowserState.sameName($0.name, name) } }

    /// These settings with what you changed on this phone on top. `mobileName`: what you called the Mobile space.
    public func with(_ edits: SpaceEdits, mobileName: String? = nil) -> AppConfig {
        func name(_ y: YAMLValue) -> String { y["name"].string ?? "" }
        func setting(_ y: YAMLValue, _ key: String, _ to: String) -> YAMLValue {
            var m = y.map ?? [:]
            m[key] = .scalar(to, quoted: true)
            return .map(m)
        }
        let had = raw["spaces"].list.flatMap { $0.isEmpty ? nil : $0 } ?? AppConfig.standard.raw["spaces"].list ?? []
        var list = had
        for e in edits.pending {
            let there = list.firstIndex { BrowserState.sameName(name($0), e.name) }
            switch e.kind {
            case .add:
                guard there == nil else { continue }
                let new = setting(.map([:]), "name", e.name)
                list.append(e.profile.map { setting(new, "profile", $0) } ?? new)
            case .rename:
                guard let there, let to = e.to else { continue }
                // A computer has made one by that name since: they become one.
                if list.indices.contains(where: { $0 != there && BrowserState.sameName(name(list[$0]), to) }) { list.remove(at: there) } else { list[there] = setting(list[there], "name", to) }
            case .remove:
                // The settings without any spaces would mean the standard ones.
                if list.count > 1 { list.removeAll { BrowserState.sameName(name($0), e.name) } }
            }
        }
        for i in list.indices where list[i]["profile"].string == nil {
            if let own = edits.profiles[name(list[i])] { list[i] = setting(list[i], "profile", own) }
        }
        let named = mobileName.flatMap { $0.isEmpty || $0 == mobile.spaceName ? nil : $0 }
        guard list != had || named != nil else { return self }
        var own: [String: YAMLValue] = ["spaces": .list(list)]
        if let named { own["mobile"] = .map(["space": .map(["name": .scalar(named, quoted: true)])]) }
        return AppConfig(raw: raw.merging(.map(own)))
    }
}

extension BrowserState {
    /// A name as it's saved: one line, without space around it, and short enough for a row.
    public static func cleanName(_ text: String) -> String {
        let line = String(String.UnicodeScalarView(text.split(whereSeparator: \.isNewline).joined(separator: " ").unicodeScalars.filter { $0.properties.generalCategory != .control }))
        var name = String(line.trimmingCharacters(in: .whitespaces).prefix(40))
        // Computers count what an emoji is made of (`name_ok` in src/space_edits.rs).
        while name.unicodeScalars.count > 60 { name.removeLast() }
        return name.trimmingCharacters(in: .whitespaces)
    }

    /// Whether another space than the one at `i` has the name.
    public func hasSpace(_ name: String, besides i: Int? = nil) -> Bool {
        spaces.indices.contains { $0 != i && spaces[$0].kind != .private && Self.sameName(spaces[$0].name, name) } || hiddenMobile.map { Self.sameName($0.name, name) } ?? false
    }

    /// The last one stays: settings without spaces would bring back the standard ones.
    public func canRemoveSpace(_ i: Int) -> Bool { spaces.indices.contains(i) && spaces[i].kind == .shared && spaces.count { $0.kind == .shared } > 1 }

    /// What goes by the name of a space, when that gets another one.
    mutating func followName(_ old: String, to new: String) {
        order = Self.once(order.filter { !Self.sameName($0, new) || Self.sameName($0, old) }.map { Self.sameName($0, old) ? new : $0 })
        for id in tabs.keys where tabs[id]?.leaving.map({ Self.sameList($0.to, old) }) == true { tabs[id]?.leaving?.to = new }
        for m in moved.indices {
            if Self.sameList(moved[m].from, old) { moved[m].from = new }
            if Self.sameList(moved[m].to, old) { moved[m].to = new }
        }
    }

    /// The Mobile space's name is in the settings, which have to say the same.
    public mutating func renameSpace(_ i: Int, to new: String) {
        guard spaces.indices.contains(i), spaces[i].kind != .private, !new.isEmpty, !hasSpace(new, besides: i) else { return }
        let old = spaces[i].name
        followName(old, to: new)
        for c in closed.indices where closed[c].space == old { closed[c].space = new }
        spaces[i].name = new
    }

    /// Its tabs, saved ones too, go to the closed ones.
    public mutating func removeSpace(_ i: Int) {
        guard canRemoveSpace(i) else { return }
        let s = spaces[i], onScreen = spaces[activeSpace]
        for id in s.today.reversed() { if let t = tabs[id] { remember(t, space: s.name) } }
        for id in Self.ids(in: s.pinned + s.kept).reversed() { if let t = tabs[id], t.leaving == nil { rememberSaved(t, space: s.name) } }
        (spaces[i].pinned, spaces[i].kept, spaces[i].today, spaces[i].active, spaces[i].splits) = ([], [], [], nil, [])
        // What was on its way here from another list is gone from there too.
        dropRemovedMoves()
        moved.removeAll { Self.sameList($0.from, s.name) || Self.sameList($0.to, s.name) }
        spaces.remove(at: i)
        order.removeAll { Self.sameName($0, s.name) }
        activeSpace = spaces.firstIndex { $0.kind == onScreen.kind && $0.name == onScreen.name } ?? (i < spaces.count && spaces[i].kind != .private ? i : max(0, i - 1))
        dropUnusedTabs()
    }
}

#if canImport(UIKit)
import SwiftUI
import ValerieCore

nonisolated enum ListSection: Hashable, Sendable { case title, favorites, pinned, saved, today }

nonisolated enum ListItem: Hashable, Sendable {
    case title
    case tile(TabID)
    case row(TabRow)
    case divider
    case newTab
}

/// One space's tabs: tiles, saved tabs in folders, and today's. A collection view, so long lists scroll at full speed and
/// rows can be dragged, swiped away and held for a menu.
final class TabList: UICollectionView {
    let browser: Browser
    private(set) var space = 0
    private var look = Theme.midnight
    private var source: UICollectionViewDiffableDataSource<ListSection, ListItem>!
    private var watching: NSKeyValueObservation?
    var heightChanged: (CGFloat) -> Void = { _ in }
    var opened: () -> Void = {}

    init(browser: Browser) {
        self.browser = browser
        super.init(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
        backgroundColor = .clear
        alwaysBounceVertical = true
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        delegate = self
        dragDelegate = self
        dropDelegate = self
        dragInteractionEnabled = true
        source = makeSource()
        setCollectionViewLayout(makeLayout(), animated: false)
        let pull = UIRefreshControl()
        pull.addAction(UIAction { [weak self, weak pull] _ in
            Task {
                await self?.browser.sync.run()
                pull?.endRefreshing()
            }
        }, for: .valueChanged)
        refreshControl = browser.sync.isOn ? pull : nil
        watching = observe(\.contentSize) { [weak self] _, _ in
            MainActor.assumeIsolated { if let self { self.heightChanged(self.contentSize.height) } }
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: what's in it

    func show(space: Int, look: Theme) {
        guard browser.state.spaces.indices.contains(space) else { return }
        let moved = space != self.space || look != self.look
        (self.space, self.look) = (space, look)
        refreshControl?.tintColor = UIColor(look.fg).withAlphaComponent(0.6)
        let s = browser.state, kind = s.spaces[space].kind
        var snap = NSDiffableDataSourceSnapshot<ListSection, ListItem>()
        snap.appendSections([.title])
        snap.appendItems([.title])
        if kind == .shared, !s.favorites.isEmpty {
            snap.appendSections([.favorites])
            snap.appendItems(s.favorites.map(ListItem.tile))
        }
        let tiles = s.tiles(in: space), saved = s.savedRows(in: space)
        if !tiles.isEmpty {
            snap.appendSections([.pinned])
            snap.appendItems(tiles.map(ListItem.tile))
        }
        if !saved.isEmpty {
            snap.appendSections([.saved])
            snap.appendItems(saved.map(ListItem.row))
        }
        snap.appendSections([.today])
        snap.appendItems([.divider, .newTab] + s.spaces[space].today.map { .row(TabRow(id: $0, depth: 0, section: .today, folderOpen: nil)) })
        if moved { snap.reconfigureItems(snap.itemIdentifiers.filter { source.indexPath(for: $0) != nil }) }
        guard moved || snap.itemIdentifiers != source.snapshot().itemIdentifiers || snap.sectionIdentifiers != source.snapshot().sectionIdentifiers else { return }
        source.apply(snap, animatingDifferences: window != nil && !moved && !UIAccessibility.isReduceMotionEnabled)
    }

    private func makeSource() -> UICollectionViewDiffableDataSource<ListSection, ListItem> {
        let cell = UICollectionView.CellRegistration<UICollectionViewListCell, ListItem> { [weak self] cell, _, item in
            guard let self else { return }
            let browser = browser, look = look, space = space, opened = { [weak self] in self?.opened() ?? () }
            cell.backgroundConfiguration = .clear()
            cell.configurationUpdateHandler = { cell, state in
                cell.contentConfiguration = UIHostingConfiguration {
                    ListCell(item: item, space: space, pressed: state.isHighlighted, opened: opened)
                        .environment(browser).environment(\.look, look)
                }
                .margins(.all, 0).minSize(width: 0, height: 0)
            }
        }
        return UICollectionViewDiffableDataSource(collectionView: self) { view, path, item in
            view.dequeueConfiguredReusableCell(using: cell, for: path, item: item)
        }
    }

    private func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { [weak self] i, env in
            guard let self, let section = source.sectionIdentifier(for: i) else { return nil }
            if section == .favorites || section == .pinned {
                let gap: CGFloat = 8, columns = 4
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1 / CGFloat(columns)), heightDimension: .fractionalHeight(1)))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(54)), repeatingSubitem: item, count: columns)
                group.interItemSpacing = .fixed(gap)
                let s = NSCollectionLayoutSection(group: group)
                s.interGroupSpacing = gap
                s.contentInsets = .init(top: 0, leading: 12, bottom: 8, trailing: 12)
                return s
            }
            var list = UICollectionLayoutListConfiguration(appearance: .plain)
            list.backgroundColor = .clear
            list.showsSeparators = false
            list.trailingSwipeActionsConfigurationProvider = { [weak self] path in self?.swipe(path) }
            let s = NSCollectionLayoutSection.list(using: list, layoutEnvironment: env)
            s.contentInsets = .init(top: 0, leading: 12, bottom: section == .today ? 10 : 0, trailing: 12)
            return s
        }
    }

    private func row(at path: IndexPath) -> TabRow? {
        if case .row(let r) = source.itemIdentifier(for: path) { r } else { nil }
    }

    private func id(at path: IndexPath) -> TabID? {
        switch source.itemIdentifier(for: path) { case .row(let r): r.id; case .tile(let id): id; default: nil }
    }

    private func swipe(_ path: IndexPath) -> UISwipeActionsConfiguration? {
        guard let row = row(at: path), row.folderOpen == nil else { return nil }
        let close = UIContextualAction(style: .destructive, title: "Close") { [weak self] _, _, done in
            done(true)
            self?.browser.close(row.id)
        }
        close.image = UIImage(systemName: "xmark")
        close.backgroundColor = UIColor(look.accent)
        return UISwipeActionsConfiguration(actions: [close])
    }

    /// Whether a sideways swipe starting here belongs to a row (to close it) rather than to the space pager.
    func rowTakesSwipe(at point: CGPoint) -> Bool {
        indexPathForItem(at: point).flatMap { row(at: $0) }.map { $0.folderOpen == nil } ?? false
    }
}

extension TabList: UICollectionViewDelegate {
    func collectionView(_ view: UICollectionView, shouldSelectItemAt path: IndexPath) -> Bool { id(at: path) != nil || source.itemIdentifier(for: path) == .newTab }
    func collectionView(_ view: UICollectionView, shouldHighlightItemAt path: IndexPath) -> Bool { self.collectionView(view, shouldSelectItemAt: path) }

    func collectionView(_ view: UICollectionView, didSelectItemAt path: IndexPath) {
        deselectItem(at: path, animated: true)
        if source.itemIdentifier(for: path) == .newTab {
            if browser.state.activeSpace != space { browser.go(toSpace: space) }
            browser.home()
            browser.commandBar = .newTab
            return opened()
        }
        guard let id = id(at: path) else { return }
        if let open = row(at: path)?.folderOpen { return browser.edit { $0.setFolder(id, open: !open) } }
        if browser.state.favorites.contains(id), browser.state.activeSpace != space { browser.go(toSpace: space) }
        browser.go(to: id)
        opened()
    }

    func collectionView(_ view: UICollectionView, contextMenuConfigurationForItemsAt paths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
        guard let path = paths.first, let id = id(at: path) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: self?.browser.menu(for: id).map(\.element) ?? [])
        }
    }
}

extension TabList: UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    func collectionView(_ view: UICollectionView, itemsForBeginning session: UIDragSession, at path: IndexPath) -> [UIDragItem] {
        guard browser.state.spaces[space].kind != .private, let id = id(at: path) else { return [] }
        let url = browser.state.tabs[id].flatMap { URL(string: $0.url) }
        let item = UIDragItem(itemProvider: url.map { NSItemProvider(object: $0 as NSURL) } ?? NSItemProvider())
        item.localObject = id
        return [item]
    }

    func collectionView(_ view: UICollectionView, dragPreviewParametersForItemAt path: IndexPath) -> UIDragPreviewParameters? {
        guard let cell = cellForItem(at: path) else { return nil }
        let p = UIDragPreviewParameters()
        p.backgroundColor = .clear
        p.visiblePath = UIBezierPath(roundedRect: cell.bounds, cornerRadius: 12)
        return p
    }

    func collectionView(_ view: UICollectionView, dropSessionDidUpdate session: UIDropSession, withDestinationIndexPath path: IndexPath?) -> UICollectionViewDropProposal {
        guard let id = session.localDragSession?.items.first?.localObject as? TabID else { return UICollectionViewDropProposal(operation: .forbidden) }
        if let path, let r = row(at: path), r.folderOpen != nil, r.id != id, let cell = cellForItem(at: path) {
            let y = session.location(in: cell).y / max(1, cell.bounds.height)
            if y > 0.25, y < 0.75 { return UICollectionViewDropProposal(operation: .move, intent: .insertIntoDestinationIndexPath) }
        }
        return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    func collectionView(_ view: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        guard let item = coordinator.items.first?.dragItem, let id = item.localObject as? TabID else { return }
        let path = coordinator.destinationIndexPath ?? IndexPath(item: numberOfItems(inSection: numberOfSections - 1), section: numberOfSections - 1)
        let target = source.itemIdentifier(for: path), section = source.sectionIdentifier(for: path.section) ?? .today, space = space
        if coordinator.proposal.intent == .insertIntoDestinationIndexPath, case .row(let folder)? = target {
            browser.edit { $0.move(id, to: folder.section, in: space, folder: folder.id) }
            return
        }
        let from = source.indexPath(for: .tile(id)) ?? source.snapshot().itemIdentifiers.first { if case .row(let r) = $0 { r.id == id } else { false } }.flatMap { source.indexPath(for: $0) }
        // Dropping further down its own section means "after the row that moved up to make room".
        var before = path
        if let from, from.section == path.section, from.item < path.item { before.item += 1 }
        let other = self.id(at: before)
        browser.edit { s in
            switch section {
            case .title: s.move(id, before: s.tiles(in: space).first, in: .pinned, space: space)
            case .favorites: s.move(id, before: other, in: .favorites, space: space)
            case .pinned: s.move(id, before: other, in: .pinned, space: space)
            case .saved: s.move(id, before: other, in: row(at: before)?.section ?? .kept, space: space)
            case .today: s.move(id, before: other ?? (path.item <= 2 ? s.spaces[space].today.first { $0 != id } : nil), in: .today, space: space)
            }
        }
        Haptic.tap(browser.config.mobile.haptics)
    }
}

// MARK: - Cells

private struct ListCell: View {
    var item: ListItem
    var space: Int
    var pressed: Bool
    var opened: () -> Void
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        switch item {
        case .title: title
        case .tile(let id): Tile(id: id, pressed: pressed)
        case .row(let r): Row(row: r, pressed: pressed)
        case .divider: divider
        case .newTab:
            HStack(spacing: 10) {
                Image(systemName: "plus").font(.system(size: 14, weight: .semibold)).frame(width: 20)
                Text("New Tab").font(.subheadline.weight(.medium))
                Spacer(minLength: 0)
            }
            .foregroundStyle(look.dim).padding(.horizontal, 10).frame(minHeight: 44)
            .background(pressed ? look.pressed : .clear, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
        }
    }

    private var title: some View {
        let s = browser.state.spaces.indices.contains(space) ? browser.state.spaces[space].name : ""
        return HStack(spacing: 8) {
            SpaceIcon(icon: browser.icon(at: space), name: s, size: 14).foregroundStyle(look.accentText)
            Text(verbatim: s).font(.subheadline.weight(.semibold)).foregroundStyle(look.text)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).frame(minHeight: 40)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    private var divider: some View {
        let today = browser.state.spaces.indices.contains(space) ? browser.state.spaces[space].today : []
        return HStack(spacing: 10) {
            Text("Today").font(.caption.weight(.medium)).foregroundStyle(look.dim).accessibilityAddTraits(.isHeader)
            Rectangle().fill(look.line).frame(height: 1)
            if !today.isEmpty {
                Button { withAnimation(Motion.move) { browser.clearToday(in: space) } } label: {
                    Text("Clear").font(.caption.weight(.semibold)).foregroundStyle(look.dim).target(48, 34)
                }
                .buttonStyle(.press).accessibilityLabel("Close today’s tabs")
            }
        }
        .padding(.leading, 10).padding(.trailing, 4).frame(minHeight: 34)
    }
}

private struct Tile: View {
    var id: TabID
    var pressed: Bool
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous), active = browser.activeTab == id, tab = browser.state.tabs[id]
        ZStack {
            shape.fill(active ? look.active : look.tile)
            if pressed { shape.fill(look.pressed) }
            SiteIcon(url: tab?.pinnedURL ?? tab?.url ?? "", title: tab?.displayTitle ?? "", size: 24)
            if active { shape.strokeBorder(look.tint, lineWidth: 1.5) }
        }
        .accessibilityElement().accessibilityLabel(Text(verbatim: tab?.displayTitle ?? "")).accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
    }
}

private struct Row: View {
    var row: TabRow
    var pressed: Bool
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous), active = browser.activeTab == row.id, tab = browser.state.tabs[row.id]
        HStack(spacing: 10) {
            if let open = row.folderOpen {
                Image(systemName: "chevron.forward").font(.system(size: 11, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0)).frame(width: 20)
                    .foregroundStyle(look.dim).animation(Motion.fade, value: open)
                Text(verbatim: browser.state.folderName(row.id) ?? "").fontWeight(.medium)
            } else {
                SiteIcon(url: tab?.url ?? "", title: tab?.displayTitle ?? "", size: 20, fetches: !browser.isPrivate(row.id))
                Text(verbatim: tab?.displayTitle ?? "")
            }
            Spacer(minLength: 0)
        }
        .font(.subheadline).foregroundStyle(look.text).lineLimit(1)
        .padding(.horizontal, 10).padding(.leading, CGFloat(row.depth) * 18).frame(minHeight: 44)
        .background { if active { shape.fill(look.active) } else if pressed { shape.fill(look.pressed) } }
        .padding(.vertical, 1)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Close") { if row.folderOpen == nil { browser.close(row.id) } }
    }
}

// MARK: - Paging between spaces

/// Every space's list side by side. Dragging sideways moves the whole app towards the next space.
struct SpacePager: UIViewRepresentable {
    var height: Binding<CGFloat>?
    var opened: () -> Void = {}
    @Environment(Browser.self) private var browser

    func makeUIView(context: Context) -> Pager { Pager(browser: browser) }

    func updateUIView(_ pager: Pager, context: Context) {
        let binding = height
        pager.opened = opened
        pager.heightChanged = { h in
            guard let binding, abs(binding.wrappedValue - h) > 0.5 else { return }
            Task { withAnimation(Motion.move) { binding.wrappedValue = h } }
        }
        pager.show(browser.state, active: browser.state.activeSpace)
    }

    final class Pager: UIScrollView, UIScrollViewDelegate {
        private let browser: Browser
        private var lists: [TabList] = []
        private var active = 0
        private var laidOut = CGSize.zero
        var opened: () -> Void = {}
        var heightChanged: (CGFloat) -> Void = { _ in }

        init(browser: Browser) {
            self.browser = browser
            super.init(frame: .zero)
            isPagingEnabled = true
            showsHorizontalScrollIndicator = false
            alwaysBounceHorizontal = true
            contentInsetAdjustmentBehavior = .never
            scrollsToTop = false
            delegate = self
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        private var mirrored: Bool { effectiveUserInterfaceLayoutDirection == .rightToLeft }
        private func offset(for i: Int) -> CGFloat { CGFloat(mirrored ? lists.count - 1 - i : i) * bounds.width }
        private var position: Double {
            let p = Double(contentOffset.x / max(1, bounds.width))
            return mirrored ? Double(lists.count - 1) - p : p
        }

        func show(_ state: BrowserState, active: Int) {
            let count = state.spaces.count, changed = active != self.active || lists.count != count
            while lists.count < count {
                let l = TabList(browser: browser)
                l.opened = { [weak self] in self?.opened() }
                lists.append(l)
                addSubview(l)
            }
            while lists.count > count { lists.removeLast().removeFromSuperview() }
            self.active = active
            for (i, l) in lists.enumerated() {
                l.heightChanged = { [weak self] h in if let self, self.active == i { heightChanged(h) } }
                l.show(space: i, look: browser.theme(at: i))
            }
            guard changed, !isDragging, !isDecelerating else { return }
            setNeedsLayout()
            layoutIfNeeded()
            let x = offset(for: active), near = abs(contentOffset.x - x) <= bounds.width * 1.01
            if abs(contentOffset.x - x) > 0.5 { setContentOffset(CGPoint(x: x, y: 0), animated: window != nil && near && !UIAccessibility.isReduceMotionEnabled) }
            heightChanged(lists[active].contentSize.height)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let resized = laidOut != bounds.size
            for (i, l) in lists.enumerated() {
                let f = CGRect(x: offset(for: i), y: 0, width: bounds.width, height: bounds.height)
                if l.frame != f { l.frame = f }
            }
            contentSize = CGSize(width: bounds.width * CGFloat(lists.count), height: bounds.height)
            if resized {
                laidOut = bounds.size
                if !isDragging { contentOffset = CGPoint(x: offset(for: active), y: 0) }
            }
        }

        override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard g === panGestureRecognizer, lists.indices.contains(active) else { return super.gestureRecognizerShouldBegin(g) }
            let v = panGestureRecognizer.velocity(in: self), closing = mirrored ? v.x > 0 : v.x < 0, list = lists[active]
            if abs(v.x) > abs(v.y), closing, list.rowTakesSwipe(at: g.location(in: list)) { return false }
            return super.gestureRecognizerShouldBegin(g)
        }

        func scrollViewDidScroll(_ s: UIScrollView) {
            guard isTracking || isDragging || isDecelerating else { return }
            browser.between = position
        }

        func scrollViewDidEndDragging(_ s: UIScrollView, willDecelerate: Bool) { if !willDecelerate { settle() } }
        func scrollViewDidEndDecelerating(_ s: UIScrollView) { settle() }

        private func settle() {
            let i = min(max(Int(position.rounded()), 0), max(0, lists.count - 1))
            if i != active { Haptic.tap(browser.config.mobile.haptics) }
            active = i
            browser.finishSwipe(to: i)
            if lists.indices.contains(i) { heightChanged(lists[i].contentSize.height) }
        }
    }
}
#endif

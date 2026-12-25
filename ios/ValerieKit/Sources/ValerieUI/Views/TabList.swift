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
    private(set) lazy var swiper = RowSwiper(self)
    /// Private tabs can't be dragged, so their menu opens while you hold, as New Tab's does.
    private lazy var holdMenu = HoldMenu(on: self, browser: { [browser] in browser }, endLift: { [unowned self] in
        dragInteractionEnabled = false
        dragInteractionEnabled = true
    }) { [unowned self] p in
        guard browser.state.spaces[space].kind != .private, let path = indexPathForItem(at: p), let id = id(at: path), let f = layoutAttributesForItem(at: path)?.frame else { return nil }
        return (f, { [browser] in browser.menu(for: id) })
    }
    /// In the sheet at the bottom, pulling the list down past its top takes the sheet along.
    private let sheet: Bool
    private var pulledFrom: CGFloat?
    /// Where a drag would land now, and whether inside what's there.
    private var hovered: (IndexPath, Bool)?
    /// Where the finger was when the system last named a place.
    private var heard = CGPoint.zero
    /// The tiles that a drag is over, and whether it's in the free room after the last one.
    private var overTiles: (section: ListSection, beside: Bool)? {
        didSet { if overTiles?.section != oldValue?.section || overTiles?.beside != oldValue?.beside { placeSlots() } }
    }
    /// While you drag a tab: the free place after the last tile. Drawn over the list, so nothing in the list makes room for it.
    private var slots: [ListSection: UIView & UIContentView] = [:]
    private static let columns = 4
    /// What's free beside the rows. A narrow sidebar has less of it, and between the tiles too, so they stay as wide.
    var sides = StageLayout.Insets(leading: 12, trailing: 12) { didSet { if sides != oldValue { collectionViewLayout.invalidateLayout() } } }
    private var tileGap: CGFloat { sides.leading + sides.trailing < 24 ? 6 : 8 }
    private let pullToSync = UIRefreshControl()
    /// Two taps where there's nothing to tap.
    private lazy var onBlank = BeginsIf { [unowned self] in
        browser.config.mobile.doubleTapSearches && browser.dragging == nil && part(at: twice.location(in: self)) == .blank
    }
    private lazy var twice: UITapGestureRecognizer = {
        let t = UITapGestureRecognizer(target: self, action: #selector(tappedTwice))
        t.numberOfTapsRequired = 2
        (t.cancelsTouchesInView, t.delaysTouchesEnded) = (false, false)
        t.delegate = onBlank
        return t
    }()
    var heightChanged: () -> Void = {}
    /// A tab was picked up here, and something is carried over the list (nil: no longer).
    var lifted: (any UIDragSession) -> Void = { _ in }
    var carried: ((any UIDropSession)?) -> Void = { _ in }

    init(browser: Browser, sheet: Bool) {
        (self.browser, self.sheet) = (browser, sheet)
        super.init(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
        // Rows answer at touch-down, not when the system is sure it isn't a scroll.
        delaysContentTouches = false
        isSpringLoaded = true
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
        _ = (swiper, holdMenu)
        addGestureRecognizer(twice)
        pullToSync.addAction(UIAction { [weak self] _ in
            Task {
                await self?.browser.sync.runByHand()
                self?.pullToSync.endRefreshing()
            }
        }, for: .valueChanged)
        watching = observe(\.contentSize) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.heightChanged() }
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// While tabs are being closed, a list that's scrolled to its end doesn't come down to fill the room they leave.
    func keepRoom(_ keeps: Bool) {
        guard keeps != (contentInset.bottom > 0) else { return }
        if keeps { return contentInset.bottom = bounds.height }
        let low = max(0, contentSize.height - bounds.height)
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled || window == nil ? 0 : 0.3) { [self] in
            contentInset.bottom = 0
            if !isTracking, contentOffset.y > low { contentOffset.y = low }
        }
    }

    func nudge() {
        guard !isTracking, !isDecelerating, !hasActiveDrag else { return }
        let o = contentOffset
        contentOffset.y = o.y + 1
        layoutIfNeeded()
        contentOffset = o
    }

    // MARK: what's in it

    func show(space: Int, look: Theme) {
        guard browser.state.spaces.indices.contains(space) else { return }
        defer { placeSlots() }
        let moved = space != self.space || look != self.look
        (self.space, self.look) = (space, look)
        pullToSync.tintColor = UIColor(look.fg).withAlphaComponent(0.6)
        let syncs = browser.sync.isOn && !pullCloses
        if syncs != (refreshControl != nil) { refreshControl = syncs ? pullToSync : nil }
        let s = browser.state, kind = s.spaces[space].kind
        var snap = NSDiffableDataSourceSnapshot<ListSection, ListItem>()
        if sheet || browser.config.mobile.sidebarSpaceName {
            snap.appendSections([.title])
            snap.appendItems([.title])
        }
        if kind == .shared, !s.shownFavorites.isEmpty {
            snap.appendSections([.favorites])
            snap.appendItems(s.shownFavorites.map(ListItem.tile))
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
        swiper.listChanged(Set(saved.map(\.id) + s.spaces[space].today))
        if moved { snap.reconfigureItems(snap.itemIdentifiers.filter { source.indexPath(for: $0) != nil }) }
        guard moved || snap.itemIdentifiers != source.snapshot().itemIdentifiers || snap.sectionIdentifiers != source.snapshot().sectionIdentifiers else { return }
        source.apply(snap, animatingDifferences: window != nil && !moved && !UIAccessibility.isReduceMotionEnabled)
    }

    private func makeSource() -> UICollectionViewDiffableDataSource<ListSection, ListItem> {
        let handler: UICollectionView.CellRegistration<WideCell, ListItem>.Handler = { [weak self] cell, _, item in
            guard let self else { return }
            let browser = browser, look = look, space = space
            cell.backgroundConfiguration = .clear()
            cell.configurationUpdateHandler = { cell, state in
                cell.contentConfiguration = UIHostingConfiguration {
                    ListCell(item: item, space: space, pressed: state.isHighlighted, target: state.cellDropState == .targeted)
                        .environment(browser).environment(self.swiper.row).environment(\.look, look)
                        .ignoresSafeArea(.container, edges: .horizontal)
                }
                .margins(.all, 0).minSize(width: 0, height: 0)
            }
        }
        // Tiles fill whatever room they get, so a row never takes over a tile's cell and its height.
        let tile = UICollectionView.CellRegistration<WideCell, ListItem>(handler: handler), line = UICollectionView.CellRegistration<WideCell, ListItem>(handler: handler)
        return UICollectionViewDiffableDataSource(collectionView: self) { view, path, item in
            if case .tile = item { return view.dequeueConfiguredReusableCell(using: tile, for: path, item: item) }
            return view.dequeueConfiguredReusableCell(using: line, for: path, item: item)
        }
    }

    private func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { [weak self] i, env in
            guard let self, let section = source.sectionIdentifier(for: i) else { return nil }
            if section == .favorites || section == .pinned {
                let gap = tileGap, columns = Self.columns
                func row(_ count: Int) -> NSCollectionLayoutGroup {
                    let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1 / CGFloat(count)), heightDimension: .fractionalHeight(1)))
                    let row = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(54)), repeatingSubitem: item, count: count)
                    row.interItemSpacing = .fixed(gap)
                    return row
                }
                let count = source.snapshot().numberOfItems(inSection: section)
                let group: NSCollectionLayoutGroup
                if browser.config.mobile.fillTileRows && count % columns != 0 {
                    var rows = Array(repeating: row(columns), count: count / columns)
                    rows.append(row(count % columns))
                    let height = CGFloat(rows.count) * (54 + gap) - gap
                    group = .vertical(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(height)), subitems: rows)
                    group.interItemSpacing = .fixed(gap)
                } else {
                    group = row(columns)
                }
                let s = NSCollectionLayoutSection(group: group)
                s.interGroupSpacing = gap
                // With no name above them, the tiles keep the same gap to the address as to each other.
                s.contentInsets = .init(top: i == 0 ? gap - 4 : 0, leading: sides.leading, bottom: 8, trailing: sides.trailing)
                s.contentInsetsReference = .none
                return s
            }
            var list = UICollectionLayoutListConfiguration(appearance: .plain)
            list.backgroundColor = .clear
            list.showsSeparators = false
            let s = NSCollectionLayoutSection.list(using: list, layoutEnvironment: env)
            s.contentInsets = .init(top: 0, leading: sides.leading, bottom: section == .today ? 10 : 0, trailing: sides.trailing)
            // The sheet is clear of an iPhone Duo's clock already.
            s.contentInsetsReference = .none
            return s
        }
    }

    private func row(at path: IndexPath) -> TabRow? {
        if case .row(let r) = source.itemIdentifier(for: path) { r } else { nil }
    }

    private func id(at path: IndexPath) -> TabID? {
        switch source.itemIdentifier(for: path) { case .row(let r): r.id; case .tile(let id): id; default: nil }
    }

    /// The open or saved tab at a place in the list; not folders and tiles.
    func tab(at point: CGPoint) -> TabID? { indexPathForItem(at: point).flatMap { row(at: $0) }.flatMap { $0.folderOpen == nil ? $0.id : nil } }

    @objc private func tappedTwice() {
        // Nothing to take back: the first tap did nothing here.
        browser.tapped = nil
        browser.newSearch()
    }

    /// Whether a sideways swipe starting here goes to the next space.
    func changesSpace(at point: CGPoint) -> Bool { browser.config.mobile.changesSpace(part(at: point)) }

    private func part(at point: CGPoint) -> MobileConfig.ListPart {
        switch indexPathForItem(at: point).flatMap({ source.itemIdentifier(for: $0) }) {
        case nil, .title, .divider: .blank
        case .newTab: .newTab
        case .row(let r): r.folderOpen == nil ? .tab : .folder
        case .tile: .tile
        }
    }
}

extension TabList: UICollectionViewDelegate {
    func collectionView(_ view: UICollectionView, shouldSelectItemAt path: IndexPath) -> Bool { id(at: path) != nil || source.itemIdentifier(for: path) == .newTab }
    func collectionView(_ view: UICollectionView, shouldHighlightItemAt path: IndexPath) -> Bool { self.collectionView(view, shouldSelectItemAt: path) }

    func collectionView(_ view: UICollectionView, didSelectItemAt path: IndexPath) {
        deselectItem(at: path, animated: true)
        if swiper.putBack() { return }
        if source.itemIdentifier(for: path) == .newTab {
            if browser.state.activeSpace != space { browser.go(toSpace: space) }
            browser.home()
            browser.commandBar = .newTab
            return browser.showTabs(false)
        }
        guard let id = id(at: path) else { return }
        if let open = row(at: path)?.folderOpen {
            // Under a drag, it sprang open by itself.
            if browser.dragging != nil { browser.feel(.snap) }
            return browser.edit { $0.setFolder(id, open: !open) }
        }
        if browser.state.favorites.contains(id), browser.state.activeSpace != space { browser.go(toSpace: space) }
        browser.tap(id, in: cellForItem(at: path).map { $0.convert($0.bounds, to: nil) })
    }

    private var pullCloses: Bool { sheet && browser.config.mobile.pullDownCloses }

    func scrollViewWillBeginDragging(_ s: UIScrollView) {
        swiper.putBack()
        browser.settleList()
    }

    func scrollViewDidScroll(_ s: UIScrollView) {
        guard pullCloses, isTracking, browser.drawerOpen, pulledFrom != nil || contentOffset.y < 0 else { return }
        let y = panGestureRecognizer.translation(in: window).y, from = pulledFrom ?? y + contentOffset.y
        pulledFrom = y > from ? from : nil
        browser.drawerPull = y > from ? browser.drawerExtent - (y - from) : nil
        if y > from, contentOffset.y != 0 { contentOffset.y = 0 }
    }

    func scrollViewWillEndDragging(_ s: UIScrollView, withVelocity v: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard pulledFrom != nil else { return }
        pulledFrom = nil
        targetContentOffset.pointee = .zero
        browser.releaseDrawer(speed: -panGestureRecognizer.velocity(in: window).y)
    }

    /// Only closed folders open by themselves when a drag waits over them.
    func collectionView(_ view: UICollectionView, shouldSpringLoadItemAt path: IndexPath, with context: any UISpringLoadedInteractionContext) -> Bool {
        guard let r = row(at: path), r.folderOpen == false, r.id != browser.dragging else { return false }
        context.targetView = cellForItem(at: path)
        return true
    }

    func collectionView(_ view: UICollectionView, contextMenuConfigurationForItemsAt paths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
        guard !holdMenu.waits, let path = paths.first, let item = source.itemIdentifier(for: path) else { return nil }
        let id = id(at: path)
        guard id != nil || !entries(for: item).isEmpty else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            return UIMenu(children: (id.map(browser.menu(for:)) ?? entries(for: item)).map(\.element))
        }
    }

    /// What holding the space's name, New Tab, or the line above it, offers.
    private func entries(for item: ListItem) -> [MenuEntry] {
        if item == .title { return browser.menu(forSpace: space) }
        guard item == .newTab || item == .divider, browser.state.spaces.indices.contains(space) else { return [] }
        var out: [MenuEntry] = []
        if item == .newTab, !browser.state.spaces.contains(where: { $0.kind == .private }) {
            out.append(MenuEntry(title: "New Private Tab", symbol: "eye.slash") { [browser] in
                browser.startPrivate()
                browser.commandBar = .newTab
                browser.showTabs(false)
            })
        }
        if !browser.state.spaces[space].today.isEmpty {
            out.append(MenuEntry(title: "Close Today’s Tabs", symbol: "xmark", destructive: true) { [browser, space] in withAnimation(Motion.move) { browser.clearToday(in: space) } })
        }
        return out
    }
}

extension TabList: UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    func collectionView(_ view: UICollectionView, itemsForBeginning session: UIDragSession, at path: IndexPath) -> [UIDragItem] {
        guard browser.state.spaces[space].kind != .private, let id = id(at: path) else { return [] }
        browser.feel(.lift)
        return [browser.dragItem(for: id)]
    }

    func collectionView(_ view: UICollectionView, dragSessionWillBegin session: UIDragSession) {
        lifted(session)
        if let id = session.items.first?.localObject as? TabID { browser.dragBegan(id, session, from: self, fromPage: false) }
    }

    func collectionView(_ view: UICollectionView, dragSessionDidEnd session: UIDragSession) { browser.dragEnded() }

    /// Tabs and folders from Valerie; links and words from pages and other apps.
    func collectionView(_ view: UICollectionView, canHandle session: UIDropSession) -> Bool {
        browser.state.spaces[space].kind != .private && (dragged(in: session) != nil || session.canLoadObjects(ofClass: NSURL.self) || session.canLoadObjects(ofClass: NSString.self))
    }

    private func dragged(in session: UIDropSession) -> TabID? { session.localDragSession?.items.first?.localObject as? TabID }

    func collectionView(_ view: UICollectionView, dropPreviewParametersForItemAt path: IndexPath) -> UIDragPreviewParameters? {
        self.collectionView(view, dragPreviewParametersForItemAt: path)
    }

    func collectionView(_ view: UICollectionView, dragPreviewParametersForItemAt path: IndexPath) -> UIDragPreviewParameters? {
        guard let cell = cellForItem(at: path) else { return nil }
        let p = UIDragPreviewParameters()
        p.backgroundColor = .clear
        p.visiblePath = UIBezierPath(roundedRect: cell.bounds, cornerRadius: 12)
        return p
    }

    func collectionView(_ view: UICollectionView, dropSessionDidUpdate session: UIDropSession, withDestinationIndexPath path: IndexPath?) -> UICollectionViewDropProposal {
        heard = session.location(in: self)
        carried(session)
        let id = dragged(in: session), room = room(at: heard), path = room ?? path
        let p = proposal(session, path, of: id, inRoom: room != nil)
        let section = path.flatMap { source.sectionIdentifier(for: $0.section) }
        overTiles = p.operation == .cancel ? nil : section.flatMap { $0 == .favorites || $0 == .pinned ? ($0, room != nil) : nil }
        feelPlace(path, p, of: id)
        return p
    }

    private func proposal(_ session: UIDropSession, _ path: IndexPath?, of id: TabID?, inRoom: Bool) -> UICollectionViewDropProposal {
        let how: UIDropOperation = id == nil ? .copy : .move
        guard let path, let section = source.sectionIdentifier(for: path.section) else { return UICollectionViewDropProposal(operation: how, intent: .unspecified) }
        // The name at the top and the line above Today's tabs are places to drop while there's nothing pinned or saved.
        let item = source.itemIdentifier(for: path)
        if item == .title && browser.offers(.pinned, in: space) || item == .divider && browser.offers(.kept, in: space) {
            return UICollectionViewDropProposal(operation: how, intent: .insertIntoDestinationIndexPath)
        }
        // Folders are saved things: they have no place among the tiles or in Today.
        if let id, browser.state.tabs[id] == nil, section != .saved, !(section == .today && path.item == 0) { return UICollectionViewDropProposal(operation: .cancel) }
        if inRoom { return UICollectionViewDropProposal(operation: how, intent: .unspecified) }
        if let r = row(at: path), r.folderOpen != nil, r.id != id, let cell = cellForItem(at: path) {
            // A tab goes into a folder unless you aim right above it, so the folder never slides away from under you.
            // Folders themselves mostly trade places, and only nest when held over the middle.
            let y = session.location(in: cell).y / max(1, cell.bounds.height), nests = id.map { browser.state.tabs[$0] == nil } ?? false
            if y > (nests ? 0.35 : 0.2), y < (nests ? 0.65 : 1.1) { return UICollectionViewDropProposal(operation: how, intent: .insertIntoDestinationIndexPath) }
        }
        return UICollectionViewDropProposal(operation: how, intent: .insertAtDestinationIndexPath)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if browser.dragging != nil { placeSlots() }
    }

    private func placeSlots() {
        for section in [ListSection.favorites, .pinned] {
            let over = overTiles?.section == section ? overTiles : nil
            // Over a tile, the tiles themselves make room.
            guard !browser.config.mobile.fillTileRows, let id = browser.dragging, browser.state.tabs[id] != nil, browser.state.spaces[space].kind != .private, over?.beside != false,
                  let last = lastTile(of: section), (last.item + 1) % Self.columns != 0, let f = layoutAttributesForItem(at: last)?.frame else {
                slots.removeValue(forKey: section)?.removeFromSuperview()
                continue
            }
            let content = UIHostingConfiguration { [look] in Slot(target: over != nil).environment(\.look, look) }.margins(.all, 0).minSize(width: 0, height: 0)
            let v = slots[section] ?? content.makeContentView()
            v.configuration = content
            v.isUserInteractionEnabled = false
            v.frame = f.offsetBy(dx: (f.width + tileGap) * (mirrored ? -1 : 1), dy: 0)
            if v.superview == nil { addSubview(v) }
            slots[section] = v
        }
    }

    private var mirrored: Bool { effectiveUserInterfaceLayoutDirection == .rightToLeft }

    private func lastTile(of section: ListSection) -> IndexPath? {
        guard let i = source.index(for: section), i < numberOfSections, numberOfItems(inSection: i) > 0 else { return nil }
        return IndexPath(item: numberOfItems(inSection: i) - 1, section: i)
    }

    /// After the last tile there's no item, so the system names no place there, or a tile's when you move one. The last tile's place then.
    private func room(at p: CGPoint) -> IndexPath? {
        [ListSection.favorites, .pinned].compactMap { lastTile(of: $0) }.first { last in
            guard let f = layoutAttributesForItem(at: last)?.frame else { return false }
            return f.minY...f.maxY ~= p.y && (mirrored ? p.x < f.minX : p.x > f.maxX)
        }
    }

    func collectionView(_ view: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        // The system's place is where the gap shows. After a quick throw, though, it's one that the finger only passed: then it's above or
        // below the row where you let go, whichever half you're on.
        let session = coordinator.session, end = session.location(in: self), room = room(at: end)
        let thrown = hypot(end.x - heard.x, end.y - heard.y) > 12, here = room ?? (thrown ? indexPathForItem(at: end) : nil)
        let p = here.map { proposal(session, $0, of: dragged(in: session), inRoom: room != nil) } ?? coordinator.proposal
        guard p.operation != .cancel else { return }
        let into = p.intent == .insertIntoDestinationIndexPath
        let carried = dragged(in: session), last = IndexPath(item: numberOfItems(inSection: numberOfSections - 1), section: numberOfSections - 1)
        let path = here.map { into || room != nil ? $0 : thrownPlace($0, at: end, of: carried) } ?? coordinator.destinationIndexPath ?? last
        guard let item = coordinator.items.first?.dragItem, let id = item.localObject as? TabID else {
            let place = landing(path, into: into, atEnd: room != nil, of: nil), space = space
            return browser.take(coordinator.session.items.map(\.itemProvider)) { [browser] url in
                let new = browser.open(url, in: space, activate: false)
                browser.edit { place(&$0, new) }
            }
        }
        browser.leaveSplitIfDraggedOut(id)
        let place = landing(path, into: into, atEnd: room != nil, of: id), target = into ? cellForItem(at: path) : nil
        browser.move(id) { place(&$0, id) }
        browser.dragEnded()
        show(space: space, look: look)
        // The preview glides into the place it now has, or into the folder that took it.
        if let at = self.path(of: id) {
            coordinator.drop(item, toItemAt: at)
        } else if let target {
            coordinator.drop(item, to: UIDragPreviewTarget(container: self, center: target.center, transform: CGAffineTransform(scaleX: 0.2, y: 0.2)))
        }
        browser.feel(.drop)
    }

    /// The place above or below a row, named the way the system does: further down its own section, a row takes the place of the one it passes.
    private func thrownPlace(_ path: IndexPath, at p: CGPoint, of id: TabID?) -> IndexPath {
        guard row(at: path) != nil, let f = layoutAttributesForItem(at: path)?.frame else { return path }
        var place = path
        if p.y > f.midY { place.item += 1 }
        if let from = id.flatMap({ self.path(of: $0) }), from.section == place.section, from.item < place.item { place.item -= 1 }
        return place
    }

    /// A tick for every row a drag passes and every folder it enters, but not where it was picked up.
    private func feelPlace(_ path: IndexPath?, _ p: UICollectionViewDropProposal, of id: TabID?) {
        guard let path, p.operation != .cancel else { return hovered = nil }
        let into = p.intent == .insertIntoDestinationIndexPath
        if let h = hovered { if h != (path, into) { browser.feel(.snap) } } else if id.flatMap({ self.path(of: $0) }) != path { browser.feel(.snap) }
        hovered = (path, into)
    }

    func collectionView(_ view: UICollectionView, dropSessionDidExit session: UIDropSession) { leftBehind() }
    func collectionView(_ view: UICollectionView, dropSessionDidEnd session: UIDropSession) { leftBehind() }

    private func leftBehind() {
        (hovered, overTiles) = (nil, nil)
        carried(nil)
    }

    private func path(of id: TabID) -> IndexPath? {
        source.indexPath(for: .tile(id)) ?? source.snapshot().itemIdentifiers.first { if case .row(let r) = $0 { r.id == id } else { false } }.flatMap { source.indexPath(for: $0) }
    }

    /// What dropping at a place in the list means, worked out before anything moves.
    private func landing(_ path: IndexPath, into: Bool, atEnd: Bool, of id: TabID?) -> (inout BrowserState, TabID) -> Void {
        let section = source.sectionIdentifier(for: path.section) ?? .today, space = space
        if into, let folder = row(at: path) { return { $0.move($1, to: folder.section, in: space, folder: folder.id) } }
        // Dropping further down its own section means "after the row that moved up to make room".
        var before = path
        if let from = id.flatMap({ self.path(of: $0) }), from.section == path.section, from.item < path.item { before.item += 1 }
        let other = atEnd ? nil : self.id(at: before), saved = row(at: before)?.section ?? .kept, atTop = path.item <= 2, aboveToday = path.item == 0
        return { s, id in
            switch section {
            case .title: s.move(id, before: s.tiles(in: space).first, in: .pinned, space: space)
            case .favorites: s.move(id, before: other, in: .favorites, space: space)
            case .pinned: s.move(id, before: other, in: .pinned, space: space)
            case .saved: s.move(id, before: other, in: saved, space: space)
            case .today where aboveToday: s.move(id, before: nil, in: .kept, space: space)
            case .today: s.move(id, before: other ?? (atTop ? s.spaces[space].today.first { $0 != id } : nil), in: .today, space: space)
            }
        }
    }
}

// MARK: - Cells

private struct Slot: View {
    /// A drag would land here.
    var target: Bool

    var body: some View {
        Image(systemName: "pin").font(.system(size: 16, weight: .semibold)).modifier(DropOutline(target: target, radius: 13)).accessibilityHidden(true)
    }
}

/// As wide as its place in the list: the sheet is clear of an iPhone Duo's clock already.
private final class WideCell: UICollectionViewListCell {
    override var safeAreaInsets: UIEdgeInsets {
        var i = super.safeAreaInsets
        (i.left, i.right) = (0, 0)
        return i
    }
}

private struct ListCell: View {
    var item: ListItem
    var space: Int
    var pressed: Bool
    /// A drag is over it and would go inside.
    var target: Bool
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        switch item {
        case .title: title.modifier(BecomesPlace(place: .pinned, space: space, target: target))
        case .tile(let id): Tile(id: id, pressed: pressed || browser.waiting == id).opacity(browser.dragging == id ? 0.35 : 1).modifier(Moves(id: id))
        case .row(let r): Row(row: r, pressed: pressed || browser.waiting == r.id, target: target).opacity(browser.dragging == r.id ? 0.35 : 1).modifier(Moves(id: r.id))
        case .divider: divider.modifier(BecomesPlace(place: .kept, space: space, target: target))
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
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader).accessibilityIdentifier("space-title")
        .accessibilityActions { ForEach(browser.menu(forSpace: space)) { m in Button(m.title, action: m.run) } }
    }

    @ViewBuilder private var divider: some View {
        let today = browser.state.spaces.indices.contains(space) ? browser.state.spaces[space].today : []
        if browser.config.mobile.todayLabels { labels(today) } else {
            Rectangle().fill(look.line).frame(height: 1).padding(.horizontal, 10).frame(minHeight: 28).contentShape(Rectangle())
                .accessibilityElement().accessibilityLabel("Today").accessibilityAddTraits(.isHeader).accessibilityIdentifier("today-line")
                .accessibilityActions { if !today.isEmpty { Button("Close Today’s Tabs") { withAnimation(Motion.move) { browser.clearToday(in: space) } } } }
        }
    }

    private func labels(_ today: [TabID]) -> some View {
        HStack(spacing: 10) {
            Text("Today").font(.caption.weight(.medium)).foregroundStyle(look.dim).accessibilityAddTraits(.isHeader)
            Rectangle().fill(look.line).frame(height: 1)
            if !today.isEmpty {
                Button { withAnimation(Motion.move) { browser.clearToday(in: space) } } label: {
                    Text("Clear").font(.caption.weight(.semibold)).foregroundStyle(look.dim).target(52, 44)
                }
                .buttonStyle(.press).accessibilityLabel("Close today’s tabs")
            }
        }
        .padding(.leading, 10).padding(.trailing, 4).frame(minHeight: 44)
        .accessibilityElement(children: .contain).accessibilityIdentifier("today-line")
    }
}

/// VoiceOver's way to do what a drag does; the rest is under "Move to…" in the menu.
private struct Moves: ViewModifier {
    var id: TabID
    @Environment(Browser.self) private var browser
    func body(content: Content) -> some View {
        content
            .accessibilityAction(named: "Move up") { withAnimation(Motion.move) { browser.edit { $0.nudge(id, by: -1) } } }
            .accessibilityAction(named: "Move down") { withAnimation(Motion.move) { browser.edit { $0.nudge(id, by: 1) } } }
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
    var target: Bool
    @State private var hovered = false
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous), active = browser.activeTab == row.id, tab = browser.state.tabs[row.id]
        // Closing a saved tab only puts its page away and the row stays, so it has a minus, and only while its page is open.
        let saved = row.section != .today
        let closes = saved ? row.folderOpen == nil && browser.config.mobile.savedTabMinus && browser.canClose(row.id) : browser.config.mobile.tabCloseButtons, today = browser.state.canKeep(row.id)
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
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Close") { if row.folderOpen == nil { browser.close(row.id) } }
        .accessibilityActions { if today { Button("Keep") { browser.keep(row.id) } } }
        .padding(.trailing, closes ? 36 : 0)
        .overlay(alignment: .trailing) {
            if closes {
                Button {
                    // The minus goes away under the finger: a quick second tap must not open the tab again.
                    if saved { browser.tapped = FirstTap(at: browser.touch.at, when: browser.touch.when, second: .nothing) { _ in } } else { browser.holdList() }
                    withAnimation(Motion.move) { browser.close(row.id) }
                } label: {
                    Image(systemName: saved ? "minus" : "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(look.dim).target()
                }
                .buttonStyle(.press).accessibilityLabel(Text(verbatim: "Close \(tab?.displayTitle ?? "")")).accessibilityIdentifier(saved ? "close-saved-tab" : "close-tab")
            }
        }
        .background { if active || target { shape.fill(look.active) } else if pressed || hovered { shape.fill(look.pressed) } }
        .overlay { if target { shape.strokeBorder(look.accentText, lineWidth: 2) } }
        .onHover { hovered = $0 }
        .padding(.vertical, 1)
        .modifier(Swipable(id: row.id, saved: row.section != .today))
    }
}

// MARK: - Paging between spaces

/// Every space's list side by side. They follow a swipe on the controls, and one on the lists themselves
/// where `mobile.space_swipe` lets it.
struct SpacePager: UIViewRepresentable {
    var height: Binding<CGFloat>?
    /// What's free beside the rows.
    var sides = StageLayout.Insets(leading: 12, trailing: 12)
    @Environment(Browser.self) private var browser

    func makeUIView(context: Context) -> Pager { Pager(browser: browser, sheet: height != nil) }

    func updateUIView(_ pager: Pager, context: Context) {
        SlideMeter.note("lists")
        let binding = height
        pager.heightChanged = { [weak pager] in
            // Looked up when it's used: a list that shrinks and grows again in one go has only its last height to tell.
            Task {
                guard let binding, let h = pager?.listHeight, abs(binding.wrappedValue - h) > 0.5, h > binding.wrappedValue || !browser.closingTabs && browser.dragging == nil else { return }
                withAnimation(Motion.move) { binding.wrappedValue = h } completion: { browser.listsStopped += 1 }
            }
        }
        pager.sides = sides
        pager.stopped(browser.listsStopped)
        // First, so that a list at its end stays where it is when its rows go.
        pager.hold(browser.closingTabs)
        pager.carries(browser.dragging != nil)
        pager.show(browser.state, active: browser.state.activeSpace)
    }

    final class Pager: UIScrollView, UIScrollViewDelegate {
        private let browser: Browser
        private let sheet: Bool
        private var lists: [TabList] = []
        private var active = 0
        private var laidOut = CGSize.zero
        private var stops = 0
        private var held = false
        var sides = StageLayout.Insets(leading: 12, trailing: 12)
        /// In the space at the end, towards the side with no space: puts the list away.
        private let away = UIPanGestureRecognizer()
        private lazy var leaving = BeginsIf { [unowned self] in lists.indices.contains(active) && leaves(lists[active]) }
        private var landed: CGFloat = 0
        private var way: CGFloat = 1
        private var carrying = false
        /// Something carried to a side of the lists and held there goes on to the next space.
        private let turn = HoverTimer()
        private weak var overhead: (any UIDropSession)?
        /// The side it waits at: 1 towards the next space, -1 towards the one before, 0 neither.
        private var waitsAt = 0
        /// How far along the list it was picked up; nil once it went to another space.
        private var liftedAt: CGFloat?
        var heightChanged: () -> Void = {}
        var listHeight: CGFloat? { lists.indices.contains(active) ? lists[active].contentSize.height : nil }

        init(browser: Browser, sheet: Bool) {
            (self.browser, self.sheet) = (browser, sheet)
            super.init(frame: .zero)
            isPagingEnabled = true
            showsHorizontalScrollIndicator = false
            alwaysBounceHorizontal = true
            contentInsetAdjustmentBehavior = .never
            scrollsToTop = false
            delegate = self
            away.addTarget(self, action: #selector(goAway))
            away.maximumNumberOfTouches = 1
            away.delegate = leaving
            addGestureRecognizer(away)
            panGestureRecognizer.require(toFail: away)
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
                let l = TabList(browser: browser, sheet: sheet)
                lists.append(l)
                l.panGestureRecognizer.require(toFail: away)
                l.lifted = { [weak self] in if let self { liftedAt = $0.location(in: self).x - bounds.minX } }
                l.carried = { [weak self] in self?.over($0) }
                addSubview(l)
            }
            while lists.count > count { lists.removeLast().removeFromSuperview() }
            self.active = active
            for (i, l) in lists.enumerated() {
                l.heightChanged = { [weak self] in if let self, self.active == i { heightChanged() } }
                l.sides = sides
                l.show(space: i, look: browser.theme(at: i))
            }
            guard !isDragging, !isDecelerating else { return }
            if changed {
                setNeedsLayout()
                layoutIfNeeded()
            }
            rest(slides: changed)
            if changed { heightChanged() }
        }

        /// With no finger on them, the lists are at the space you're in. Their place changes at once and only the picture slides there,
        /// so nothing that happens meanwhile can leave them at another space.
        private func rest(slides: Bool = false) {
            let x = offset(for: active), far = abs(contentOffset.x - x)
            guard far > 0.5 else { return }
            guard slides, window != nil, far <= bounds.width * 1.01, !UIAccessibility.isReduceMotionEnabled else { return contentOffset = CGPoint(x: x, y: 0) }
            UIView.animate(withDuration: 0.3, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) { self.contentOffset = CGPoint(x: x, y: 0) } completion: { [weak self] _ in self?.refreshPlaces() }
        }

        func hold(_ holds: Bool) {
            if lists.indices.contains(active) { lists[active].keepRoom(holds) }
            guard holds != held else { return }
            held = holds
            if !holds { heightChanged() }
        }

        /// The sheet keeps its height under a tab you carry, or a shorter list would leave your finger over the page.
        func carries(_ now: Bool) {
            guard now != carrying else { return }
            carrying = now
            guard !now else { return }
            liftedAt = nil
            heightChanged()
        }

        private func over(_ session: (any UIDropSession)?) {
            overhead = session
            let side = session.map { self.side($0) } ?? 0
            guard side != waitsAt else { return }
            wait(at: side, for: 0.6)
        }

        private func wait(at side: Int, for seconds: Double) {
            waitsAt = side
            guard side != 0 else { return turn.stop() }
            turn.start(seconds) { [weak self] in self?.turnOver(side) }
        }

        private func turnOver(_ side: Int) {
            let next = active + side, spaces = browser.state.spaces
            guard let overhead, self.side(overhead) == side, spaces.indices.contains(next), spaces[next].kind != .private else { return }
            liftedAt = nil
            browser.go(toSpace: next)
            // Held on there, it goes on, but not before you've seen where you are.
            wait(at: side, for: 1.1)
        }

        /// A tab picked up near the side, by its icon say, and carried up or down isn't on its way to another space.
        private func side(_ session: any UIDropSession) -> Int {
            guard browser.config.mobile.dragChangesSpace else { return 0 }
            let x = session.location(in: self).x - bounds.minX, from = liftedAt ?? bounds.width / 2, near: CGFloat = 30, clear: CGFloat = 16
            let side = x < near && x < from - clear ? -1 : x > bounds.width - near && x > from + clear ? 1 : 0
            return mirrored ? -side : side
        }

        func stopped(_ n: Int) {
            guard n != stops else { return }
            stops = n
            refreshPlaces()
        }

        /// Rows can go on telling VoiceOver where they were before the sheet or the pager moved, until their list scrolls a little.
        private func refreshPlaces() { if lists.indices.contains(active) { lists[active].nudge() } }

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
                if isDecelerating {
                    // This stops it, and then nobody says that the swipe is over.
                    setContentOffset(CGPoint(x: offset(for: active), y: 0), animated: false)
                    Task { [weak self] in self?.settle() }
                } else if !isDragging {
                    contentOffset = CGPoint(x: offset(for: active), y: 0)
                }
            }
        }

        private func leaves(_ list: TabList) -> Bool {
            let v = away.velocity(in: self)
            return abs(v.x) > abs(v.y) * 1.2 && browser.dragging == nil && list.changesSpace(at: list.swiper.landed) && browser.leavesList(next: (v.x < 0) != mirrored)
        }

        @objc private func goAway() {
            let x = away.location(in: self).x
            if away.state == .began {
                way = away.velocity(in: self).x < 0 ? -1 : 1
                landed = lists.indices.contains(active) ? convert(lists[active].swiper.landed, from: lists[active]).x : x
            }
            switch away.state {
            case .began, .changed: browser.pullListAway((x - landed) * way)
            case .ended: browser.releaseListAway(speed: away.velocity(in: self).x * way)
            case .cancelled, .failed: browser.showTabs(true)
            default: break
            }
        }

        override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            // Two fingers on a trackpad always change space.
            guard g === panGestureRecognizer, g.numberOfTouches > 0, lists.indices.contains(active) else { return super.gestureRecognizerShouldBegin(g) }
            let list = lists[active]
            // Next to an iPhone Duo's controls some of these swipes are the sidebar's: SidebarPull.
            let next = (panGestureRecognizer.velocity(in: self).x < 0) != mirrored
            return (sheet || !browser.blankMovesSidebar(next: next)) && list.changesSpace(at: list.swiper.landed) && super.gestureRecognizerShouldBegin(g)
        }

        func scrollViewDidScroll(_ s: UIScrollView) {
            if isTracking || isDragging || isDecelerating {
                browser.between = position
                browser.feelSpaces(position - Double(active), point: 0.5)
            } else if laidOut == bounds.size {
                // The system scrolls sideways by itself when a tab is carried near the side; `turnOver` decides about that.
                rest()
            }
        }

        func scrollViewDidEndDragging(_ s: UIScrollView, willDecelerate: Bool) { if !willDecelerate { settle() } }
        func scrollViewDidEndDecelerating(_ s: UIScrollView) { settle() }

        private func settle() {
            let i = min(max(Int(position.rounded()), 0), max(0, lists.count - 1))
            browser.feelSpacesEnd(goes: i != active, changes: i != active)
            active = i
            // The page is already there, so it doesn't slide again.
            browser.land(i)
            refreshPlaces()
            heightChanged()
        }
    }
}
#endif

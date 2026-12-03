import AppKit
import Quartz

/// List view of a pane's items: a view-based `NSOutlineView` with one column per `FileColumn` (which
/// show, their order and widths follow `AppSettings.fileListColumns`, shared by both panes; right-click
/// the header to toggle them, drag to reorder or resize), plus a Where column (each item's parent
/// folder) shown only in virtual folders (tag, search results). Name stays first, Where last.
///
/// In a folder, folder rows have disclosure triangles (Finder's list outline): the model
/// (`PaneState.expand`/`collapse`, children in `pane.expanded`) owns which folders are expanded, and the
/// outline follows it; triangle clicks and ←/→ only ask the model. Virtual folders stay flat.
///
/// Reads everything from `PaneState` (no per-row I/O besides cached icon lookup) and writes back
/// sort and selection. Menu actions reach it via `MainWindowController`, which targets the active pane;
/// they act on the selected rows at any depth.
/// Inline rename edits the Name cell in place and hands the result to `performOperation`.
/// The right-click menu (`FileContextMenu`) is rebuilt on every open and sends those same actions.
@MainActor
final class FileListViewController: NSViewController, FileBrowser, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate,
    NSMenuDelegate {
    let pane: PaneState

    private let outlineView = FileOutlineView()
    /// The rows shown: top-level nodes (`pane.visibleItems`, filtered) and each expanded folder's children,
    /// as of the last `show(_:_:)`, plus the model values they were built from (to spot what changed).
    private var roots: [FileNode] = []
    private var childNodes: [URL: [FileNode]] = [:]
    private var shownItems: [FileItem] = []
    private var shownExpanded: [URL: [FileItem]] = [:]
    /// Every shown folder's node by URL (only folders expand, and hashing 50k file URLs per reload is most of
    /// a big folder's reload time). Folder nodes are reused across reloads: the outline tracks expansion by identity.
    private var nodes: [URL: FileNode] = [:]
    private var shownLocation: PaneLocation?
    /// Set while the table selection is being updated from the model, so it isn't written back.
    private var isApplyingSelection = false
    /// Set while the outline's expansion is being updated from the model, so it isn't sent back.
    private var isSyncingExpansion = false
    /// Set while a drag hovers the list: the outline's hover-expansion is off (folders spring open instead).
    private var isTargetingDrop = false
    private let iconCache = NSCache<NSURL, NSImage>()
    /// The item whose name is being edited inline; table reloads wait until editing ends.
    private var renaming: (item: FileItem, field: NSTextField, cancelled: Bool)?

    var performOperation: ((FileOperation) -> Void)?
    var isDualLayout: (() -> Bool)?
    var addToGroupItem: (([URL]) -> NSMenuItem)?
    var onTab: (() -> Bool)?
    var isShown = true {
        didSet { if isShown, !oldValue, isViewLoaded { showModel() } }
    }
    /// Backs the context menu's Share… item; kept until the next menu replaces it.
    private var sharePicker: NSSharingServicePicker?
    private var observations: [Task<Void, Never>] = []

    init(pane: PaneState) {
        self.pane = pane
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit { for observation in observations { observation.cancel() } }

    override func loadView() {
        // Every column exists once; settings only toggle `isHidden`, move and resize them.
        for column in FileColumn.allCases {
            let tableColumn = NSTableColumn(identifier: column.identifier)
            tableColumn.title = column.title
            tableColumn.width = column.defaultWidth
            // Name absorbs width changes, so keep it readable in narrow (dual-pane) layouts.
            tableColumn.minWidth = column == .name ? 150 : 50
            tableColumn.sortDescriptorPrototype = column.sortKey.map { NSSortDescriptor(key: $0.rawValue, ascending: true) }
            if column == .size { tableColumn.headerCell.alignment = .right }
            outlineView.addTableColumn(tableColumn)
        }
        // Disclosure triangles and indentation go in Name (always first); its width doesn't follow the indentation.
        outlineView.outlineTableColumn = outlineView.tableColumn(withIdentifier: FileColumn.name.identifier)
        outlineView.autoresizesOutlineColumn = false
        // Not a sort key: virtual folders mix many parents, but sorting by them isn't worth a key.
        let whereColumn = NSTableColumn(identifier: Self.whereColumn)
        whereColumn.title = "Where"
        whereColumn.width = 220
        whereColumn.minWidth = 50
        whereColumn.isHidden = true
        outlineView.addTableColumn(whereColumn)
        let settings = AppSettings.shared
        applyColumns(settings.fileListColumns)
        let headerMenu = NSMenu()
        headerMenu.delegate = self
        outlineView.headerView?.menu = headerMenu
        outlineView.style = .fullWidth
        outlineView.usesAlternatingRowBackgroundColors = true
        outlineView.allowsMultipleSelection = true
        outlineView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.doubleAction = #selector(rowDoubleClicked)
        outlineView.onQuickLook = { [weak self] in self?.toggleQuickLook() }
        outlineView.onTab = { [weak self] in self?.onTab?() ?? false }
        outlineView.onDisclosureKey = { [weak self] in self?.disclosureKey(expand: $0, allLevels: $1) }
        // Other apps (Finder) pick move/copy/alias themselves. No `.delete`: dropping on the Dock's
        // Trash would make deleting our job.
        outlineView.setDraggingSourceOperationMask(.every, forLocal: true)
        outlineView.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: false)
        outlineView.registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        outlineView.onDragExit = { [weak self] in
            self?.springLoader.cancel()
            self?.isTargetingDrop = false
        }
        let menu = NSMenu()
        menu.delegate = self
        outlineView.menu = menu

        let scrollView = NSScrollView()
        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        view = scrollView

        let pane = pane
        observations.append(Task { [weak self] in
            for await (items, expanded) in Observations({ (pane.visibleItems, pane.expanded) }) {
                self?.show(items, expanded)
            }
        })
        // Sort set by the model (the toolbar's Sort By menu): move the header's sort indicator.
        observations.append(Task { [weak self] in
            for await sort in Observations({ pane.sort }) {
                self?.showSortIndicator(sort)
            }
        })
        // Column changes from Settings, the other pane's header, or this one's (then a no-op).
        observations.append(Task { [weak self] in
            for await columns in Observations({ settings.fileListColumns }) {
                self?.applyColumns(columns)
            }
        })
        // Folder sizes arrive one at a time (Calculate All Sizes).
        observations.append(Task { [weak self] in
            for await _ in Observations({ pane.folderSizes }) {
                self?.showFolderSizes()
            }
        })
        // Selection set by the model (e.g. the sidebar's "Reveal Parent Folder") when items didn't change.
        observations.append(Task { [weak self] in
            for await selection in Observations({ pane.selection }) {
                self?.applySelection(selection)
            }
        })
    }

    // MARK: Model → table

    /// Shows the model's rows: when the top level changed, a full reload, or for a live reload of a flat
    /// list just the rows that changed (`pane.lastUpdate`); else a reload of just the expanded folders
    /// whose children changed. Then expands/collapses rows to match `expanded`.
    private func show(_ newItems: [FileItem], _ expanded: [URL: [FileItem]]) {
        guard renaming == nil, isShown else { return } // re-shown from the model when editing ends or the list shows again
        let hadSelection = !outlineView.selectedRowIndexes.isEmpty
        let locationChanged = shownLocation != pane.location
        isApplyingSelection = true
        isSyncingExpansion = true
        // Collapsed in the model: collapse with everything inside, while the rows are still the old ones.
        for url in Self.shallowestFirst(shownExpanded.keys.filter { expanded[$0] == nil }) {
            if let node = nodes[url] { outlineView.collapseItem(node, collapseChildren: true) }
        }
        if !locationChanged, expanded.isEmpty, shownExpanded.isEmpty, let update = pane.lastUpdate,
           update.from == shownItems, update.to == newItems {
            patchRows(update.rows, to: newItems)
        } else if locationChanged || newItems != shownItems {
            let pool = nodes, old = (roots, childNodes, shownItems)
            nodes = [:]
            roots = newItems.map { node(for: $0, reusing: pool) }
            childNodes = expanded.mapValues { $0.map { node(for: $0, reusing: pool) } }
            shownItems = newItems
            outlineView.reloadData()
            releaseInBackground(old)
        } else {
            // Drop the old children of collapsed and changed folders first (collapsing a folder collapses its
            // subfolders, so that covers every hidden row), then build the new ones, reusing a folder's own nodes.
            let changed = expanded.filter { shownExpanded[$0.key] != $0.value }
            var pools: [URL: [URL: FileNode]] = [:]
            for url in shownExpanded.keys where expanded[url] == nil || changed[url] != nil {
                let old = childNodes.removeValue(forKey: url) ?? []
                let folders = old.filter(\.item.isFolder)
                for node in folders { nodes[node.item.url] = nil }
                pools[url] = Dictionary(folders.lazy.map { ($0.item.url, $0) }, uniquingKeysWith: { first, _ in first })
            }
            for url in Self.shallowestFirst(changed.keys) {
                childNodes[url] = changed[url, default: []].map { node(for: $0, reusing: pools[url] ?? [:]) }
                if let node = nodes[url] { outlineView.reloadItem(node, reloadChildren: true) }
            }
        }
        shownItems = newItems
        shownExpanded = expanded
        // Every expanded folder, not just the changed ones: reloading a folder may collapse expanded rows
        // inside it. Parents first: a row only exists once its folder is expanded.
        for url in Self.shallowestFirst(expanded.keys) {
            if let node = nodes[url], !outlineView.isItemExpanded(node) { outlineView.expandItem(node) }
        }
        isSyncingExpansion = false
        let rows = rows(for: pane.selection)
        outlineView.selectRowIndexes(rows, byExtendingSelection: false)
        isApplyingSelection = false

        if locationChanged {
            shownLocation = pane.location
            outlineView.scrollRowToVisible(rows.first ?? 0)
            outlineView.tableColumn(withIdentifier: Self.whereColumn)?.isHidden = pane.currentURL != nil
        } else if let first = rows.first, !hadSelection {
            // Scroll to a model selection that became visible with this listing: it arrived before its items
            // (going up / Back/Forward after the old items were re-shown, a live reload) or a filter had hidden it.
            outlineView.scrollRowToVisible(first)
        }
        previewPanel?.reloadData()
    }

    /// Turns the (flat) rows into `newItems` by removing and inserting rows and reloading changed ones;
    /// kept rows keep their nodes and views.
    private func patchRows(_ update: ListUpdate, to newItems: [FileItem]) {
        let old = (roots, shownItems)
        var kept = roots.indices.lazy.filter { !update.removed.contains($0) }.map { self.roots[$0] }.makeIterator()
        for index in update.removed where roots[index].item.isFolder { nodes[roots[index].item.url] = nil }
        roots = newItems.indices.map { index in
            guard !update.inserted.contains(index), let node = kept.next() else { return node(for: newItems[index], reusing: [:]) }
            if update.changed.contains(index) { node.item = newItems[index] }
            return node
        }
        shownItems = newItems
        outlineView.beginUpdates()
        outlineView.removeItems(at: update.removed, inParent: nil)
        outlineView.insertItems(at: update.inserted, inParent: nil)
        outlineView.endUpdates()
        if !update.changed.isEmpty {
            outlineView.reloadData(forRowIndexes: update.changed, columnIndexes: IndexSet(outlineView.tableColumns.indices))
        }
        releaseInBackground(old)
    }

    /// Redraws the visible rows' Size cells; rows scrolled in later read `pane.folderSizes` themselves.
    private func showFolderSizes() {
        let column = outlineView.column(withIdentifier: FileColumn.size.identifier)
        let rows = outlineView.rows(in: outlineView.visibleRect)
        guard column >= 0, rows.length > 0 else { return }
        outlineView.reloadData(forRowIndexes: IndexSet(integersIn: Range(rows)!), columnIndexes: [column])
    }

    /// Re-shows the model as it is now (after inline editing, which defers updates).
    private func showModel() {
        show(pane.visibleItems, pane.expanded)
    }

    /// The node for `item`; a folder's is reused from `pool` when it was shown before and registered in `nodes`.
    private func node(for item: FileItem, reusing pool: [URL: FileNode]) -> FileNode {
        guard item.isFolder else { return FileNode(item) }
        let node = pool[item.url] ?? FileNode(item)
        node.item = item
        nodes[item.url] = node
        return node
    }

    private static func shallowestFirst(_ folders: some Sequence<URL>) -> [URL] {
        folders.sorted { $0.pathComponents.count < $1.pathComponents.count }
    }

    /// The rows showing `selection`'s items.
    private func rows(for selection: Set<URL>) -> IndexSet {
        guard !selection.isEmpty else { return [] }
        let matcher = FileItemMatcher(selection)
        // Flat: the rows are `shownItems` (cheaper than asking the outline for each row's item).
        if shownExpanded.isEmpty { return IndexSet(shownItems.indices.filter { matcher.contains(shownItems[$0]) }) }
        return IndexSet((0..<outlineView.numberOfRows).filter { row in
            (outlineView.item(atRow: row) as? FileNode).map { matcher.contains($0.item) } ?? false
        })
    }

    /// Set while `applyColumns` moves and resizes columns, so that isn't written back to the settings.
    private var isApplyingColumns = false

    /// Shows, orders and sizes the columns per the setting (Name keeps the width the table gives it).
    private func applyColumns(_ columns: FileListColumns) {
        isApplyingColumns = true
        defer { isApplyingColumns = false }
        for (index, column) in columns.columns.enumerated() {
            let current = outlineView.column(withIdentifier: column.id.identifier)
            guard current >= 0 else { continue }
            if current != index { outlineView.moveColumn(current, toColumn: index) }
            let tableColumn = outlineView.tableColumns[index]
            if tableColumn.isHidden == column.isShown { tableColumn.isHidden = !column.isShown }
            if column.id != .name, tableColumn.width != column.width { tableColumn.width = column.width }
        }
    }

    /// Skips no-op updates: setting the descriptors calls `sortDescriptorsDidChange`.
    private func showSortIndicator(_ sort: FileSortDescriptor) {
        let descriptors = [NSSortDescriptor(key: sort.key.rawValue, ascending: sort.ascending)]
        if outlineView.sortDescriptors != descriptors { outlineView.sortDescriptors = descriptors }
    }

    private func applySelection(_ selection: Set<URL>) {
        guard isShown, Set(selectedItems.map(\.url)) != selection else { return }
        let rows = rows(for: selection)
        isApplyingSelection = true
        outlineView.selectRowIndexes(rows, byExtendingSelection: false)
        isApplyingSelection = false
        if let first = rows.first { outlineView.scrollRowToVisible(first) }
        previewPanel?.reloadData()
    }

    private var selectedNodes: [FileNode] {
        outlineView.selectedRowIndexes.compactMap { outlineView.item(atRow: $0) as? FileNode }
    }

    /// Selected items (at any depth) in display order.
    var selectedItems: [FileItem] { selectedNodes.map(\.item) }

    // MARK: NSOutlineViewDataSource / Delegate

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? FileNode else { return roots.count }
        return childNodes[node.item.url]?.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? FileNode else { return roots[index] }
        return childNodes[node.item.url, default: []][index]
    }

    /// Folders get a triangle, except in virtual folders (tag, search results), which stay flat.
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? FileNode)?.item.isFolder == true && pane.currentURL != nil
    }

    /// A triangle click (⌥: all levels below) asks the model, whose change then expands the row (`show`).
    /// The outline's own hover-expansion during a drag is refused: hovering springs the folder open instead.
    func outlineView(_ outlineView: NSOutlineView, shouldExpandItem item: Any) -> Bool {
        guard !isSyncingExpansion else { return true }
        if !isTargetingDrop, let node = item as? FileNode {
            pane.expand(node.item.url, recursively: NSEvent.modifierFlags.contains(.option))
        }
        return false
    }

    func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool {
        guard !isSyncingExpansion else { return true }
        if let node = item as? FileNode { pane.collapse(node.item.url) }
        return false
    }

    /// → expands the selected folders (⌥→: all levels below); ← collapses the expanded ones among them,
    /// or, when none is, selects the parent row of the first selected row (⌥← is the same: collapsing is
    /// always all levels).
    private func disclosureKey(expand: Bool, allLevels: Bool) {
        let selected = selectedNodes
        if expand {
            for node in selected where node.item.isFolder { pane.expand(node.item.url, recursively: allLevels) }
            return
        }
        let open = selected.filter { pane.expanded[$0.item.url] != nil }
        if !open.isEmpty {
            for node in open { pane.collapse(node.item.url) }
        } else if let first = selected.first, let parent = outlineView.parent(forItem: first) as? FileNode {
            pane.selection = [parent.item.url]
        }
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let identifier = tableColumn?.identifier, let item = (item as? FileNode)?.item else { return nil }
        let cell = outlineView.makeView(withIdentifier: identifier, owner: nil) as? FileCellView ?? Self.makeCell(identifier: identifier)
        cell.isDimmed = item.isHidden
        let text: String
        switch FileColumn(rawValue: identifier.rawValue) {
        case nil: // Where
            let parent = item.url.deletingLastPathComponent().path
            text = (parent as NSString).abbreviatingWithTildeInPath
            cell.toolTip = parent
        case .name:
            text = item.name
            cell.imageView?.image = icon(for: item)
            cell.tagDots?.tags = item.tags
        case .dateModified: text = Self.format(item.modificationDate)
        case .dateCreated: text = Self.format(item.creationDate)
        case .dateAdded: text = Self.format(item.dateAdded)
        case .lastOpenedDate: text = Self.format(item.lastOpenedDate)
        case .size:
            let size = item.size.map(Int64.init) ?? pane.folderSizes[item]
            text = size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "--"
        case .kind: text = item.kind
        case .version: text = item.version ?? "--"
        case .tags: text = item.tags.joined(separator: ", ")
        case .comment: text = item.comment ?? ""
        }
        cell.textField?.stringValue = text
        return cell
    }

    /// Date columns, as in Finder: "Today at 21:15", "Yesterday at 9:02", otherwise "Dec 1, 2026 at 21:15".
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    private static func format(_ date: Date?) -> String {
        date.map(dateFormatter.string(from:)) ?? "--"
    }

    /// Name stays first and Where last; the columns in between can be dragged anywhere among themselves.
    /// AppKit asks with `newColumnIndex` -1 when a drag starts.
    func outlineView(_ outlineView: NSOutlineView, shouldReorderColumn columnIndex: Int, toColumn newColumnIndex: Int) -> Bool {
        let pinned = [FileColumn.name.identifier, Self.whereColumn]
        let columns = outlineView.tableColumns
        guard columns.indices.contains(columnIndex), !pinned.contains(columns[columnIndex].identifier) else { return false }
        return newColumnIndex < 0 || (columns.indices.contains(newColumnIndex) && !pinned.contains(columns[newColumnIndex].identifier))
    }

    /// A header drag reordered the columns: saved for both panes.
    func outlineViewColumnDidMove(_ notification: Notification) {
        guard !isApplyingColumns else { return }
        AppSettings.shared.fileListColumns.reorder(outlineView.tableColumns.compactMap { FileColumn(rawValue: $0.identifier.rawValue) })
    }

    /// Saves the width of a column the user is dragging. Not the ones the table resizes itself
    /// (Name absorbing the change, window resizes), so each pane's Name keeps fitting its pane.
    func outlineViewColumnDidResize(_ notification: Notification) {
        guard !isApplyingColumns, let tableColumn = notification.userInfo?["NSTableColumn"] as? NSTableColumn,
              let column = FileColumn(rawValue: tableColumn.identifier.rawValue), column != .name,
              let resized = outlineView.headerView?.resizedColumn, resized >= 0,
              outlineView.tableColumns[resized] === tableColumn else { return }
        AppSettings.shared.fileListColumns.setWidth(tableColumn.width, for: column)
    }

    /// Rows drag as file URLs: to the other pane, folders, the sidebar and other apps.
    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        (item as? FileNode)?.item.url as NSURL?
    }

    // MARK: Drop destination

    private let springLoader = SpringLoader()

    /// Drops land on a folder row (which springs open after a hover), in an expanded folder when over
    /// its children, or, anywhere else, in the pane's folder (the whole list highlights; refused in
    /// virtual folders). Move vs copy follows `FileDrop.transfer`; file promises (Mail, Photos, …) are
    /// always received as copies.
    func outlineView(
        _ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int
    ) -> NSDragOperation {
        isTargetingDrop = true
        let proposed = item as? FileNode
        // A proposal between an expanded folder's children names that folder; one on a file, the file.
        let target = proposed?.item.isFolder == true ? proposed : proposed.flatMap { outlineView.parent(forItem: $0) as? FileNode }
        outlineView.setDropItem(target, dropChildIndex: NSOutlineViewDropOnItemIndex)
        let pane = pane
        let onFolderRow = index == NSOutlineViewDropOnItemIndex && target === proposed
        springLoader.hover(onFolderRow ? target?.item.url : nil) { pane.navigate(to: $0) }
        guard let folder = target?.item.url ?? pane.currentURL else { return [] }
        return dropOperation(info, into: folder)
    }

    /// `item` is the target `validateDrop` set: a folder, or nil for the pane's folder.
    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        springLoader.cancel()
        isTargetingDrop = false
        guard let folder = (item as? FileNode)?.item.url ?? pane.currentURL else { return false }
        return acceptDrop(info, into: folder)
    }

    /// Finder-style type-to-select: matches the typed prefix against item names.
    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
        tableColumn?.identifier == FileColumn.name.identifier ? (item as? FileNode)?.item.name : nil
    }

    func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let first = outlineView.sortDescriptors.first,
              let key = first.key.flatMap(FileSortKey.init(rawValue:)) else { return }
        let sort = FileSortDescriptor(key: key, ascending: first.ascending)
        if sort != pane.sort { pane.sort = sort }
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isApplyingSelection else { return }
        pane.selection = Set(selectedItems.map(\.url))
        previewPanel?.reloadData()
    }

    // MARK: Actions

    var hasSelection: Bool { !outlineView.selectedRowIndexes.isEmpty }

    func focus() {
        view.window?.makeFirstResponder(outlineView)
    }

    /// Opens the selection; ⌘-double-click on a folder opens just that folder in a new tab, and on anything
    /// else does nothing (the two ⌘-clicks only toggled the row's selection), as in the icon view.
    @objc private func rowDoubleClicked() {
        guard NSApp.currentEvent?.modifierFlags.contains(.command) == true else { return openSelection() }
        let row = outlineView.clickedRow
        guard (outlineView.item(atRow: row) as? FileNode)?.item.isFolder == true else { return }
        outlineView.selectRowIndexes([row], byExtendingSelection: false)
        openSelectionInNewTab()
    }

    // MARK: Context menu

    /// Built when it opens, after `FileOutlineView.menu(for:)` has focused the list and adjusted the
    /// selection (`contextMenuItems(for:)`).
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard menu !== outlineView.headerView?.menu else { return buildColumnsMenu(menu) }
        let (items, picker) = contextMenuItems(for: selectedItems)
        sharePicker = picker
        for item in items { menu.addItem(item) }
    }

    /// The header's right-click checklist of columns (Name can't be hidden, so it isn't listed).
    private func buildColumnsMenu(_ menu: NSMenu) {
        let columns = AppSettings.shared.fileListColumns
        for column in FileColumn.allCases where column != .name {
            let item = menu.addItem(withTitle: column.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = column.rawValue
            item.state = columns.isShown(column) ? .on : .off
        }
    }

    @objc private func toggleColumn(_ sender: NSMenuItem) {
        guard let column = (sender.representedObject as? String).flatMap(FileColumn.init(rawValue:)) else { return }
        let settings = AppSettings.shared
        settings.fileListColumns.setShown(!settings.fileListColumns.isShown(column), for: column)
    }

    // MARK: Inline rename

    /// Edits the Name cell of `url`'s row in place.
    func beginRenaming(_ url: URL) {
        let path = url.standardizedFileURL.path
        func row() -> Int? {
            (0..<outlineView.numberOfRows).first { (outlineView.item(atRow: $0) as? FileNode)?.item.url.standardizedFileURL.path == path }
        }
        // The model may already list a just-created item that the outline hasn't shown yet.
        if row() == nil { showModel() }
        guard renaming == nil, let row = row(), let item = (outlineView.item(atRow: row) as? FileNode)?.item else { return }
        outlineView.selectRowIndexes([row], byExtendingSelection: false)
        outlineView.scrollRowToVisible(row)
        let nameColumn = outlineView.column(withIdentifier: FileColumn.name.identifier)
        guard let cell = outlineView.view(atColumn: nameColumn, row: row, makeIfNecessary: true) as? NSTableCellView,
              let field = cell.textField else { return }

        renaming = (item, field, false)
        field.isEditable = true
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        field.delegate = self
        view.window?.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = Self.renameSelection(for: item.name, isFolder: item.isFolder)
    }

    /// The part of `name` selected when renaming starts: the stem for files and packages
    /// (`report` of `report.pdf`), everything for folders and extensionless names.
    nonisolated static func renameSelection(for name: String, isFolder: Bool) -> NSRange {
        let whole = NSRange(location: 0, length: name.utf16.count)
        let ext = (name as NSString).pathExtension
        guard !isFolder, !ext.isEmpty else { return whole }
        return NSRange(location: 0, length: whole.length - ext.utf16.count - 1)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard commandSelector == #selector(NSResponder.cancelOperation(_:)), renaming != nil else { return false }
        renaming?.cancelled = true
        view.window?.makeFirstResponder(outlineView) // ends editing
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let (item, field, cancelled) = renaming, notification.object as? NSTextField === field else { return }
        let newName = field.stringValue
        renaming = nil
        field.isEditable = false
        field.drawsBackground = false
        field.delegate = nil
        field.stringValue = item.name
        // Return/Esc leave focus on the field (or the window); hand it back to the list unless the
        // user clicked elsewhere. Deferred: changing first responder inside this callback re-enters it.
        Task { [weak self] in
            guard let self, let window = view.window else { return }
            let responder = window.firstResponder
            if responder === window || responder === field || responder is NSText { focus() }
        }
        showModel() // catch up on changes that arrived while editing
        if !cancelled, !newName.isEmpty, newName != item.name {
            performOperation?(.rename(item.url, to: newName))
        }
    }

    // MARK: Quick Look

    /// The shared panel while this controller drives it (between begin/end of panel control).
    private var previewPanel: QLPreviewPanel?

    func toggleQuickLook() {
        QLPreviewPanel.toggleShared()
    }

    // QLPreviewPanelController: the panel walks the responder chain to find its controller.
    // Quartz declares these nonisolated, but the panel only calls them on the main thread.
    override nonisolated func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override nonisolated func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            previewPanel = panel
            panel.dataSource = self
            panel.delegate = self
        }
    }

    override nonisolated func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { previewPanel = nil }
    }

    // MARK: Cells & icons

    private static let whereColumn = NSUserInterfaceItemIdentifier("where")

    /// A cell for the column with `identifier` (also its reuse identifier): Name has an icon, Size is
    /// right-aligned, the rest (Where included) are secondary text.
    private static func makeCell(identifier: NSUserInterfaceItemIdentifier) -> FileCellView {
        let column = FileColumn(rawValue: identifier.rawValue)
        let cell = FileCellView()
        cell.identifier = identifier
        let textField = NSTextField(labelWithString: "")
        textField.lineBreakMode = .byTruncatingMiddle
        textField.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(textField)
        cell.textField = textField
        textField.centerYAnchor.constraint(equalTo: cell.centerYAnchor).isActive = true

        if column == .name {
            let tagDots = TagDotsView()
            tagDots.translatesAutoresizingMaskIntoConstraints = false
            tagDots.setContentHuggingPriority(.required, for: .horizontal)
            tagDots.setContentCompressionResistancePriority(.required, for: .horizontal)
            cell.addSubview(tagDots)
            cell.tagDots = tagDots
            NSLayoutConstraint.activate([
                tagDots.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                tagDots.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                textField.trailingAnchor.constraint(lessThanOrEqualTo: tagDots.leadingAnchor, constant: -4),
            ])

            let imageView = NSImageView()
            imageView.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(imageView)
            cell.imageView = imageView
            NSLayoutConstraint.activate([
                imageView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                imageView.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                imageView.widthAnchor.constraint(equalToConstant: 16),
                imageView.heightAnchor.constraint(equalToConstant: 16),
                textField.leadingAnchor.constraint(equalTo: imageView.trailingAnchor, constant: 6),
            ])
        } else {
            textField.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2).isActive = true
            textField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2).isActive = true
            textField.textColor = .secondaryLabelColor
            if column == .size { textField.alignment = .right }
        }
        return cell
    }

    /// System icon for the item, looked up once per URL (only for rows actually displayed).
    private func icon(for item: FileItem) -> NSImage {
        let key = item.url as NSURL
        if let cached = iconCache.object(forKey: key) { return cached }
        let icon = NSWorkspace.shared.icon(forFile: item.url.path)
        icon.size = NSSize(width: 16, height: 16)
        iconCache.setObject(icon, forKey: key)
        return icon
    }
}

/// Outline view that turns Space into Quick Look, ←/→ (also with ⌥) into `onDisclosureKey` and Tab into
/// "switch pane" (when `onTab` handles it), and on right-click focuses itself and adjusts the selection
/// for its context menu. Return is File > Rename's key equivalent. Everything else (↑/↓, type-select, ⌘A)
/// is standard behavior.
final class FileOutlineView: NSOutlineView {
    var onQuickLook: (() -> Void)?
    /// ← (`expand` false) or → (true); `allLevels` while ⌥ is held.
    var onDisclosureKey: ((_ expand: Bool, _ allLevels: Bool) -> Void)?
    /// Returns false to fall back to the normal key-view loop.
    var onTab: (() -> Bool)?
    /// A drag left the table or ended (stops spring-loading).
    var onDragExit: (() -> Void)?

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        super.draggingExited(sender)
        onDragExit?()
    }

    // No `super` call: NSTableView (and NSOutlineView) doesn't implement this optional method, so calling it crashes.
    override func draggingEnded(_ sender: any NSDraggingInfo) {
        onDragExit?()
    }

    /// Right-click / ⌃-click: focuses the table (making its pane active) and adjusts the selection
    /// (`FileContextMenu.selection`) before the menu's delegate builds it.
    override func menu(for event: NSEvent) -> NSMenu? {
        window?.makeFirstResponder(self)
        let rows = FileContextMenu.selection(afterClickOn: row(at: convert(event.locationInWindow, from: nil)), in: selectedRowIndexes)
        if rows != selectedRowIndexes { selectRowIndexes(rows, byExtendingSelection: false) }
        return super.menu(for: event)
    }

    /// Tab never reaches `keyDown` (the window's key-view loop takes it first), so it's caught here,
    /// where every view in the window gets a look; only the focused table acts on it.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 48, Self.plainModifiers(event).isEmpty, window?.firstResponder === self, onTab?() == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = Self.plainModifiers(event)
        if event.keyCode == 49, modifiers.isEmpty { // Space
            onQuickLook?()
        } else if event.keyCode == 123 || event.keyCode == 124, modifiers.isSubset(of: .option) { // ←, →
            onDisclosureKey?(event.keyCode == 124, modifiers.contains(.option))
        } else {
            super.keyDown(with: event)
        }
    }

    private static func plainModifiers(_ event: NSEvent) -> NSEvent.ModifierFlags {
        event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
    }
}

// `@preconcurrency`: Quartz's protocols aren't main-actor annotated, but are only called on the main thread.
extension FileListViewController: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        outlineView.selectedRowIndexes.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        selectedItems[index].url as NSURL
    }

    /// While the panel is key, ↑/↓ move the list selection (the panel then follows it) and Space closes it.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown, [125, 126, 49].contains(event.keyCode) else { return false } // ↓, ↑, Space
        outlineView.keyDown(with: event)
        return true
    }
}

/// An outline row. NSOutlineView identifies items by object, so each listed folder keeps one node across reloads
/// (expansion follows it); files get new nodes on a full reload.
private final class FileNode: NSObject {
    var item: FileItem

    init(_ item: FileItem) {
        self.item = item
    }
}

private extension FileColumn {
    var identifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier(rawValue) }
}

/// A file list cell that can be drawn dimmed (hidden items, as in Finder): icon and text at half
/// opacity, except while the row is selected in a key window (emphasized), so it stays readable.
private final class FileCellView: NSTableCellView {
    /// The Name cell's color tags.
    var tagDots: TagDotsView?
    var isDimmed = false {
        didSet { updateAlpha() }
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateAlpha() }
    }

    private func updateAlpha() {
        alphaValue = isDimmed && backgroundStyle != .emphasized ? 0.5 : 1
    }
}

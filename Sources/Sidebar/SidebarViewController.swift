import AppKit
import SwiftUI

/// Source-list `NSOutlineView` rendering `SidebarStore.sections` as collapsible group headers
/// with item rows beneath (Devices rows add free space and an eject button, Tags rows a colored
/// dot). Clicking an item calls `onOpen` with its location and target; routing to a pane is decided
/// by the owner.
///
/// The selection highlight is not the user's click: it always shows the row matching
/// `highlightedLocation()` (the active pane's location), re-evaluated whenever that value changes.
///
/// Custom groups are edited here, straight on the store: context menus (new/rename/delete group,
/// per-entry actions), dropping folders between a group's rows to pin them, and dragging pinned
/// rows to reorder within or across groups. Files dropped *onto* any folder row (Devices, Favorites,
/// pinned) are moved/copied into it via `onTransfer`; hovering such a row springs it open.
@MainActor
final class SidebarViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    /// Where an entry should open: plain click → active pane; ⌥-click, middle-click or
    /// "Open in Opposite Pane" → inactive pane; ⌘-click or "Open in New Tab" → a new workspace tab;
    /// "Reveal Parent Folder" → the active pane shows the entry's parent with the entry selected.
    enum OpenTarget {
        case activePane, inactivePane, newTab, revealInActivePane
    }

    private let store: SidebarStore
    private let highlightedLocation: @MainActor () -> PaneLocation?
    private let onOpen: (PaneLocation, OpenTarget) -> Void
    private let onTransfer: (FileOperation) -> Void
    private let springLoader = SpringLoader()
    private let outlineView = SidebarOutlineView()
    /// One node per section, kept across updates so the outline keeps their expanded state
    /// (which `SidebarStore.collapsedSections` mirrors).
    private var sectionNodes: [SectionNode] = []

    /// `highlightedLocation` is read inside an observation scope, so it should read `@Observable` state.
    /// `onTransfer` runs the copy/move of files dropped onto a row.
    init(
        store: SidebarStore,
        highlightedLocation: @escaping @MainActor () -> PaneLocation?,
        onTransfer: @escaping (FileOperation) -> Void,
        onOpen: @escaping (PaneLocation, OpenTarget) -> Void
    ) {
        self.store = store
        self.highlightedLocation = highlightedLocation
        self.onTransfer = onTransfer
        self.onOpen = onOpen
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let column = NSTableColumn(identifier: .init("main"))
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.style = .sourceList
        outlineView.floatsGroupRows = false
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.action = #selector(rowClicked)
        outlineView.onMiddleClick = { [weak self] row in self?.open(row: row, in: .inactivePane) }
        outlineView.onDragExit = { [weak self] in self?.springLoader.cancel() }
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        outlineView.menu = menu
        outlineView.registerForDraggedTypes([.fileURL, .sidebarPin])
        outlineView.setDraggingSourceOperationMask(.move, forLocal: true)
        outlineView.setDraggingSourceOperationMask([], forLocal: false)

        let scrollView = NSScrollView()
        scrollView.documentView = outlineView
        scrollView.drawsBackground = false // keep the sidebar's vibrancy
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        view = scrollView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let store = store
        store.startMonitoringDevices()
        store.startMonitoringTags()
        Task { [weak self] in
            for await sections in Observations({ store.sections }) {
                self?.show(sections)
            }
        }
        let highlightedLocation = highlightedLocation
        Task { [weak self] in
            for await _ in Observations({ highlightedLocation() }) {
                self?.applyHighlight()
            }
        }
    }

    private func show(_ sections: [SidebarSection]) {
        if sectionNodes.map(\.section.id) == sections.map(\.id) {
            for (node, section) in zip(sectionNodes, sections) {
                node.update(section)
                outlineView.reloadItem(node, reloadChildren: true)
            }
        } else {
            // Sections were added or removed (or this is the first load): expand all but the ones
            // the store has as collapsed (restored from the session or collapsed by the user).
            let existing = Dictionary(uniqueKeysWithValues: sectionNodes.map { ($0.section.id, $0) })
            let collapsed = store.collapsedSections
            sectionNodes = sections.map { section in
                guard let node = existing[section.id] else { return SectionNode(section) }
                node.update(section)
                return node
            }
            outlineView.reloadData()
            for node in sectionNodes where !collapsed.contains(node.section.id) {
                outlineView.expandItem(node)
            }
        }
        applyHighlight()
    }

    /// Selects the row for `highlightedLocation()`, or clears the selection when no entry matches.
    private func applyHighlight() {
        let match = highlightedLocation().flatMap { SidebarStore.item(matching: $0, in: sectionNodes.map(\.section)) }
        let node = sectionNodes.lazy.flatMap(\.children).first { $0.item == match }
        let row = node.map { outlineView.row(forItem: $0) } ?? -1
        outlineView.selectRowIndexes(row >= 0 ? [row] : [], byExtendingSelection: false)
    }

    /// Ejects a Devices row's volume off the main actor; on failure shows an alert sheet. Success
    /// needs no UI: the unmount notification removes the row. Also File ▸ Eject's action.
    func eject(_ item: SidebarItem) {
        guard let volume = item.url else { return }
        Task {
            do {
                try await store.eject(volume)
            } catch {
                guard let window = view.window else { return }
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "Couldn’t eject “\(item.title)”"
                alert.informativeText = error.localizedDescription
                await alert.beginSheetModal(for: window)
            }
        }
    }

    @objc private func rowClicked() {
        let modifiers = NSApp.currentEvent?.modifierFlags ?? []
        let target: OpenTarget = modifiers.contains(.command) ? .newTab : modifiers.contains(.option) ? .inactivePane : .activePane
        open(row: outlineView.clickedRow, in: target)
    }

    private func open(row: Int, in target: OpenTarget) {
        guard let node = outlineView.item(atRow: row) as? ItemNode else { return }
        open(node.item, in: target)
    }

    private func open(_ item: SidebarItem, in target: OpenTarget) {
        if item.isMissing {
            NSSound.beep()
            store.refreshMissingPins() // in case it's back (e.g. the drive was reconnected)
        } else {
            onOpen(item.location, target)
        }
        // The click moved the selection; snap it back to the active pane's folder (a no-op when
        // the active pane just navigated there, a revert for inactive-pane opens).
        applyHighlight()
    }

    // MARK: Context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = outlineView.clickedRow
        switch row >= 0 ? outlineView.item(atRow: row) : nil {
        case let node as ItemNode:
            addEntryActions(for: node.item, to: menu)
        case let section as SectionNode:
            if case .group(let id) = section.section.id {
                menu.addItem(ActionMenuItem("Rename Group…") { [weak self] in self?.renameGroup(id) })
                menu.addItem(ActionMenuItem("Delete Group…") { [weak self] in self?.deleteGroup(id) })
                menu.addItem(.separator())
                let sortsByName = store.customGroups.groups.first { $0.id == id }?.sortsByName ?? false
                for (title, byName) in [("Sort by Name", true), ("Custom Order", false)] {
                    let item = ActionMenuItem(title) { [store] in store.updateGroups { $0.setSortsByName(byName, for: id) } }
                    item.state = sortsByName == byName ? .on : .off
                    menu.addItem(item)
                }
                menu.addItem(.separator())
            }
            menu.addItem(ActionMenuItem("New Group…") { [weak self] in self?.newGroup() })
        default:
            menu.addItem(ActionMenuItem("New Group…") { [weak self] in self?.newGroup() })
        }
    }

    /// Plan §4.4 entry actions. Built-in folder rows (Devices, Recent Folders, Favorites) get the open
    /// actions plus "Add to Group" (and Eject for ejectable Devices); Tags rows only the two open actions.
    private func addEntryActions(for item: SidebarItem, to menu: NSMenu) {
        let store = store
        menu.addItem(ActionMenuItem("Open in Opposite Pane") { [weak self] in self?.open(item, in: .inactivePane) })
        menu.addItem(ActionMenuItem("Open in New Tab") { [weak self] in self?.open(item, in: .newTab) })
        guard let url = item.url else { return }
        let reveal = ActionMenuItem("Reveal Parent Folder") { [weak self] in self?.open(item, in: .revealInActivePane) }
        reveal.isEnabled = url.path != "/"
        menu.addItem(reveal)
        menu.addItem(.separator())
        guard let pin = item.pinID else {
            menu.addItem(addToGroupMenuItem(pinning: [url]))
            if item.isEjectable {
                menu.addItem(.separator())
                menu.addItem(ActionMenuItem("Eject “\(item.title)”") { [weak self] in self?.eject(item) })
            }
            return
        }
        menu.addItem(ActionMenuItem("Change Icon…") { [weak self] in self?.changeIcon(pin) })
        menu.addItem(ActionMenuItem("Rename Alias…") { [weak self] in self?.renameAlias(pin) })
        menu.addItem(groupsSubmenu("Move to Group", excluding: store.customGroups.group(containing: pin)?.id) { group in
            store.updateGroups { $0.moveEntry(pin, to: group, at: .max) }
        })
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("Remove from Sidebar") { store.updateGroups { $0.removeEntry(pin) } })
    }

    /// "Add to Group ▸": pins `urls` (folders) into the chosen group, or a new one. Also the file
    /// list's context menu item.
    func addToGroupMenuItem(pinning urls: [URL]) -> NSMenuItem {
        let store = store
        return groupsSubmenu("Add to Group", excluding: nil) { group in
            store.updateGroups { $0.pin(urls, in: group) }
        }
    }

    /// A submenu listing the custom groups (minus `excluding`) plus "New Group…", which creates the
    /// group first; `action` gets the chosen group's id.
    private func groupsSubmenu(_ title: String, excluding: UUID?, action: @escaping (UUID) -> Void) -> NSMenuItem {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for group in store.customGroups.groups where group.id != excluding {
            submenu.addItem(ActionMenuItem(group.name) { action(group.id) })
        }
        if !submenu.items.isEmpty { submenu.addItem(.separator()) }
        submenu.addItem(ActionMenuItem("New Group…") { [weak self] in self?.newGroup(then: action) })
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    // MARK: Group editing

    /// Asks for a name, appends the group, then hands its id to `then` (e.g. to pin an entry there).
    private func newGroup(then: ((UUID) -> Void)? = nil) {
        Task {
            guard let name = await prompt("New Group", placeholder: "Projects", initial: "", confirm: "Create") else { return }
            let id = store.updateGroups { $0.addGroup(named: name) }
            then?(id)
        }
    }

    private func renameGroup(_ id: UUID) {
        guard let group = store.customGroups.groups.first(where: { $0.id == id }) else { return }
        Task {
            guard let name = await prompt("Rename Group", placeholder: group.name, initial: group.name, confirm: "Rename") else { return }
            store.updateGroups { $0.renameGroup(id, to: name) }
        }
    }

    /// Deletes right away when empty; otherwise confirms first (the folders themselves are untouched).
    private func deleteGroup(_ id: UUID) {
        guard let group = store.customGroups.groups.first(where: { $0.id == id }) else { return }
        guard !group.entries.isEmpty, let window = view.window else {
            return store.updateGroups { $0.removeGroup(id) }
        }
        let alert = NSAlert()
        alert.messageText = "Delete the group “\(group.name)”?"
        alert.informativeText = "Its \(group.entries.count) pinned folders are removed from the sidebar. The folders themselves aren’t affected."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        Task {
            guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return }
            store.updateGroups { $0.removeGroup(id) }
        }
    }

    private func renameAlias(_ id: UUID) {
        guard let entry = store.customGroups.entry(id) else { return }
        Task {
            guard let alias = await prompt(
                "Rename “\(entry.title)”", placeholder: entry.url.lastPathComponent, initial: entry.title, confirm: "Rename",
                info: "Only the sidebar name changes, not the folder. Leave empty to use the folder’s name."
            ) else { return }
            store.updateGroups { $0.setAlias(alias, for: id) }
        }
    }

    private func changeIcon(_ id: UUID) {
        guard let entry = store.customGroups.entry(id),
              let node = sectionNodes.lazy.flatMap(\.children).first(where: { $0.item.pinID == id }) else { return }
        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        let store = store
        popover.contentViewController = NSHostingController(rootView: SymbolPicker(selected: entry.symbolName) { [weak popover] symbol in
            store.updateGroups { $0.setSymbol(symbol, for: id) }
            popover?.close()
        })
        popover.show(relativeTo: outlineView.rect(ofRow: row), of: outlineView, preferredEdge: .maxX)
    }

    /// A sheet with one text field; returns its text, or nil when cancelled.
    private func prompt(_ title: String, placeholder: String, initial: String, confirm: String, info: String? = nil) async -> String? {
        guard let window = view.window else { return nil }
        let alert = NSAlert()
        alert.messageText = title
        if let info { alert.informativeText = info }
        let field = NSTextField(string: initial)
        field.placeholderString = placeholder
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 22)
        alert.accessoryView = field
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn ? field.stringValue : nil
    }

    // MARK: Drag and drop

    /// Pinned rows drag as their id (sidebar-internal); other rows don't drag.
    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard let pin = (item as? ItemNode)?.item.pinID else { return nil }
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(pin.uuidString, forType: .sidebarPin)
        return pasteboardItem
    }

    /// Two kinds of file drop, told apart by where they land:
    /// - *onto* a folder row (any section but Tags): transfer the files into it (`FileDrop.transfer`);
    /// - *between* a group's rows or on a group header: pin the dragged folders there.
    /// Dragging a pinned row reorders it (onto a row = insert above it). A group sorted by name has
    /// no positions: drops highlight the whole group and append, and reordering within it is refused.
    func outlineView(
        _ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int
    ) -> NSDragOperation {
        let isReorder = draggedPin(info) != nil
        if !isReorder, let node = item as? ItemNode {
            springLoader.hover(node.item.isMissing ? nil : node.item.url) { [weak self] in self?.onOpen(.folder($0), .activePane) }
            return fileTransfer(info, onto: node)?.dragOperation(allowed: info.draggingSourceOperationMask) ?? []
        }
        springLoader.cancel()
        guard let target = dropTarget(item: item, index: index) else { return [] }
        if !isReorder, target.isOnRow || Self.draggedFolders(info).isEmpty { return [] }
        if target.sortsByName {
            if let pin = draggedPin(info), store.customGroups.group(containing: pin)?.id == target.groupID { return [] }
            outlineView.setDropItem(target.section, dropChildIndex: NSOutlineViewDropOnItemIndex)
        } else {
            outlineView.setDropItem(target.section, dropChildIndex: target.index)
        }
        return isReorder ? .move : .link
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        springLoader.cancel()
        if draggedPin(info) == nil, let node = item as? ItemNode {
            guard let transfer = fileTransfer(info, onto: node), let folder = node.item.url else { return false }
            onTransfer(transfer.operation(FileDrop.fileURLs(on: info.draggingPasteboard), into: folder))
            return true
        }
        guard let target = dropTarget(item: item, index: index) else { return false }
        if let pin = draggedPin(info) {
            store.updateGroups { $0.moveEntry(pin, to: target.groupID, at: target.index) }
            return true
        }
        let folders = Self.draggedFolders(info)
        guard !folders.isEmpty else { return false }
        store.updateGroups { $0.pin(folders, in: target.groupID, at: target.index) }
        return true
    }

    private struct DropTarget {
        let section: SectionNode
        let groupID: UUID
        /// Insertion index among the group's rows (the end in a group sorted by name).
        let index: Int
        /// Hovering a pinned row itself; reorders then insert above it.
        let isOnRow: Bool
        let sortsByName: Bool
    }

    /// Pin and reorder drops only land in custom groups: between rows, on a group header (appends), or on a row (reorders).
    private func dropTarget(item: Any?, index: Int) -> DropTarget? {
        func target(_ section: SectionNode, _ id: UUID, index: Int, isOnRow: Bool) -> DropTarget {
            let sortsByName = store.customGroups.groups.first { $0.id == id }?.sortsByName ?? false
            return DropTarget(section: section, groupID: id, index: sortsByName ? .max : index, isOnRow: isOnRow, sortsByName: sortsByName)
        }
        switch item {
        case let section as SectionNode:
            guard case .group(let id) = section.section.id else { return nil }
            return target(section, id, index: index >= 0 ? index : section.children.count, isOnRow: false)
        case let node as ItemNode:
            guard let section = outlineView.parent(forItem: node) as? SectionNode, case .group(let id) = section.section.id,
                  let row = section.children.firstIndex(of: node) else { return nil }
            return target(section, id, index: row, isOnRow: true)
        default:
            return nil
        }
    }

    /// The pinned entry being dragged, if the drag is a reorder from this sidebar.
    private func draggedPin(_ info: any NSDraggingInfo) -> UUID? {
        guard (info.draggingSource as AnyObject?) === outlineView else { return nil }
        return info.draggingPasteboard.string(forType: .sidebarPin).flatMap(UUID.init(uuidString:))
    }

    /// Moving or copying the dragged files into `node`'s folder; nil if refused (missing folder, a
    /// Tags row, nothing to drop, or a no-op/invalid move).
    private func fileTransfer(_ info: any NSDraggingInfo, onto node: ItemNode) -> FileDrop.Transfer? {
        guard !node.item.isMissing, let folder = node.item.url else { return nil }
        return FileDrop.transfer(
            FileDrop.fileURLs(on: info.draggingPasteboard), into: folder, allowed: info.draggingSourceOperationMask,
            optionHeld: NSEvent.modifierFlags.contains(.option), isSameVolume: FileOperationRunner.isSameVolume
        )
    }

    /// Browsable folders among the dragged file URLs (files and packages can't be pinned).
    private static func draggedFolders(_ info: any NSDraggingInfo) -> [URL] {
        FileDrop.fileURLs(on: info.draggingPasteboard).filter { url in
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            return values?.isDirectory == true && values?.isPackage != true
        }
    }

    // MARK: NSOutlineViewDataSource

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        switch item {
        case nil: sectionNodes.count
        case let section as SectionNode: section.children.count
        default: 0
        }
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let section = item as? SectionNode else { return sectionNodes[index] }
        return section.children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        item is SectionNode
    }

    // MARK: NSOutlineViewDelegate

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        item is SectionNode
    }

    func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool {
        true // the hover "chevron" on section headers is what collapses them
    }

    // Expand/collapse (user chevron clicks and our own `expandItem`) is mirrored into the store,
    // which persists it with the session.
    func outlineViewItemDidExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? SectionNode else { return }
        store.setCollapsed(node.section.id, false)
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? SectionNode else { return }
        store.setCollapsed(node.section.id, true)
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        item is ItemNode
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        switch item {
        case let section as SectionNode:
            let cell = outlineView.makeView(withIdentifier: HeaderCellView.identifier, owner: nil) as? HeaderCellView
                ?? HeaderCellView()
            cell.textField?.stringValue = section.section.title
            return cell
        case let node as ItemNode:
            let cell = outlineView.makeView(withIdentifier: ItemCellView.identifier, owner: nil) as? ItemCellView
                ?? ItemCellView()
            cell.configure(node.item)
            cell.onEject = { [weak self] in self?.eject(node.item) }
            return cell
        default:
            return nil
        }
    }
}

private extension NSPasteboard.PasteboardType {
    /// A pinned entry's id, for drag-reordering inside the sidebar.
    static let sidebarPin = NSPasteboard.PasteboardType("app.pairpane.sidebar-pin")
}

/// Outline view that reports middle-clicks on rows (the plain `action` only fires for left clicks)
/// and drags leaving or ending (to stop spring-loading).
private final class SidebarOutlineView: NSOutlineView {
    var onMiddleClick: ((Int) -> Void)?
    var onDragExit: (() -> Void)?

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        super.draggingExited(sender)
        onDragExit?()
    }

    // No `super` call: NSOutlineView doesn't implement this optional method, so calling it crashes.
    override func draggingEnded(_ sender: any NSDraggingInfo) {
        onDragExit?()
    }

    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2 else { return super.otherMouseUp(with: event) }
        let row = row(at: convert(event.locationInWindow, from: nil))
        if row >= 0 { onMiddleClick?(row) }
    }
}

// MARK: - Outline nodes

/// NSOutlineView tracks items by object identity, so rows are wrapped in reference types.
private final class SectionNode: NSObject {
    private(set) var section: SidebarSection
    private(set) var children: [ItemNode]

    init(_ section: SidebarSection) {
        self.section = section
        self.children = section.items.map(ItemNode.init)
    }

    func update(_ section: SidebarSection) {
        self.section = section
        children = section.items.map(ItemNode.init)
    }
}

private final class ItemNode: NSObject {
    let item: SidebarItem
    init(_ item: SidebarItem) { self.item = item }
}

// MARK: - Cells

private final class HeaderCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("SidebarHeader")

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        let label = NSTextField(labelWithString: "")
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

/// Icon + title, plus a right-aligned free-space readout and eject button for Devices. Tags rows
/// tint the icon with the tag's color.
private final class ItemCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("SidebarItem")

    var onEject: (() -> Void)?
    private let capacityLabel = NSTextField(labelWithString: "")
    private let ejectButton = NSButton()

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        let icon = NSImageView()
        icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        imageView = icon
        textField = label

        capacityLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        capacityLabel.textColor = .secondaryLabelColor
        capacityLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        capacityLabel.setContentHuggingPriority(.required, for: .horizontal)
        capacityLabel.alignment = .right

        ejectButton.image = NSImage(systemSymbolName: "eject", accessibilityDescription: "Eject")
        ejectButton.isBordered = false
        ejectButton.contentTintColor = .secondaryLabelColor
        ejectButton.target = self
        ejectButton.action = #selector(ejectClicked)
        ejectButton.setContentHuggingPriority(.required, for: .horizontal)

        // Hidden arranged views are detached, so rows without a readout/eject keep a full-width title.
        let stack = NSStackView(views: [icon, label, capacityLabel, ejectButton])
        // `.fill` lets the low-hugging title absorb the spare width, pinning the readout and eject
        // button to the trailing edge (the default `.gravityAreas` packs everything leading).
        stack.distribution = .fill
        stack.spacing = 6
        stack.setCustomSpacing(4, after: capacityLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(_ item: SidebarItem) {
        imageView?.image = NSImage(systemSymbolName: item.symbolName, accessibilityDescription: nil)
        imageView?.contentTintColor = item.tagColor?.color
        textField?.stringValue = item.title
        // Missing pinned folders stay listed, dimmed, with the reason in the tooltip.
        textField?.textColor = item.isMissing ? .tertiaryLabelColor : .labelColor
        imageView?.alphaValue = item.isMissing ? 0.4 : 1
        toolTip = item.isMissing
            ? "“\(item.title)” can’t be found at \(item.url?.path ?? ""). It may have been moved or deleted, or its drive may be disconnected."
            : item.url?.path
        capacityLabel.isHidden = item.availableCapacity == nil
        capacityLabel.stringValue = item.availableCapacity
            .map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""
        ejectButton.isHidden = !item.isEjectable
        ejectButton.toolTip = "Eject “\(item.title)”"
    }

    @objc private func ejectClicked() {
        onEject?()
    }
}

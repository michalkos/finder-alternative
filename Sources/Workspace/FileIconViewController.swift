import AppKit
import Quartz

/// Icon view of a pane's items (`pane.visibleItems`, sorted by the pane's sort): an `NSCollectionView`
/// grid of 64pt icons with names below (up to two lines, middle-truncated). Files show their Quick Look
/// thumbnail once `ThumbnailCache` has it, generated for the items on screen only.
///
/// Works like the list: the selection is `pane.selection`; arrows move it, typing selects by name prefix,
/// Space is Quick Look, double-click (or ⌘↓) opens, Return renames inline, and the right-click menu,
/// drags out and drops in (onto a folder icon, which springs open after a hover, or anywhere else for the
/// pane's folder) are the list's. The grid is flat: no expanded folders.
@MainActor
final class FileIconViewController: NSViewController, FileBrowser, NSCollectionViewDataSource, NSCollectionViewDelegate,
    NSTextFieldDelegate, NSMenuDelegate {
    let pane: PaneState

    private let collectionView = FileCollectionView()
    /// The items shown, as of the last `show(_:)`.
    private var items: [FileItem] = []
    private var shownLocation: PaneLocation?
    /// Set while the grid's selection is being updated from the model, so it isn't written back.
    private var isApplyingSelection = false
    private let iconCache = NSCache<NSURL, NSImage>()
    private let thumbnails = ThumbnailCache.shared
    /// The item whose name is being edited inline; reloads wait until editing ends.
    private var renaming: (item: FileItem, cell: FileIconItem, cancelled: Bool)?
    /// Type-to-select: the prefix typed so far and when its last key came.
    private var typeSelect = (prefix: "", time: TimeInterval(0))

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
    /// The window whose key state the selection color follows.
    private weak var observedWindow: NSWindow?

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
        let layout = IconGridLayout()
        layout.itemSize = FileIconItem.size
        layout.minimumInteritemSpacing = 4
        layout.minimumLineSpacing = 8
        layout.sectionInset = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        collectionView.collectionViewLayout = layout
        collectionView.register(FileIconItem.self, forItemWithIdentifier: FileIconItem.identifier)
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        collectionView.backgroundColors = [.controlBackgroundColor]
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.onQuickLook = { [weak self] in self?.toggleQuickLook() }
        collectionView.onTab = { [weak self] in self?.onTab?() ?? false }
        collectionView.onDoubleClick = { [weak self] in self?.openSelection() }
        collectionView.onCommandDoubleClick = { [weak self] path in self?.openInNewTab(at: path) }
        collectionView.onTypeSelect = { [weak self] in self?.typeSelect($0) }
        collectionView.onSelectionChange = { [weak self] in self?.selectionChanged() }
        collectionView.onFocusChange = { [weak self] in self?.updateEmphasis(hasFocus: $0) }
        collectionView.onDragExit = { [weak self] in self?.springLoader.cancel() }
        // As the list: other apps pick move/copy/alias themselves; no `.delete` (the Dock's Trash).
        collectionView.setDraggingSourceOperationMask(.every, forLocal: true)
        collectionView.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: false)
        collectionView.registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        let menu = NSMenu()
        menu.delegate = self
        collectionView.menu = menu

        let scrollView = NSScrollView()
        scrollView.documentView = collectionView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        view = scrollView

        let pane = pane
        observations.append(Task { [weak self] in
            for await items in Observations({ pane.visibleItems }) {
                self?.show(items)
            }
        })
        // Selection set by the model (e.g. the sidebar's "Reveal Parent Folder") when items didn't change.
        observations.append(Task { [weak self] in
            for await selection in Observations({ pane.selection }) {
                self?.applySelection(selection)
            }
        })
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard let window = view.window, window !== observedWindow else { return }
        observedWindow = window
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowKeyStateChanged), name: name, object: window)
        }
    }

    @objc private func windowKeyStateChanged() { updateEmphasis() }

    // MARK: Model → grid

    private func show(_ newItems: [FileItem]) {
        guard renaming == nil, isShown else { return } // re-shown from the model when editing ends or the grid shows again
        let locationChanged = shownLocation != pane.location
        let hadSelection = !collectionView.selectionIndexPaths.isEmpty
        isApplyingSelection = true
        if locationChanged || newItems != items {
            let old = items
            items = newItems
            collectionView.reloadData()
            releaseInBackground(old)
        }
        let paths = indexPaths(for: pane.selection)
        // Setting it lays out the visible cells right away: skipped when unchanged.
        if collectionView.selectionIndexPaths != paths { collectionView.selectionIndexPaths = paths }
        isApplyingSelection = false
        if locationChanged {
            shownLocation = pane.location
            scroll(to: paths.min() ?? IndexPath(item: 0, section: 0))
        } else if let first = paths.min(), !hadSelection {
            // A model selection that became visible with this listing (see `FileListViewController.show`).
            scroll(to: first)
        }
        previewPanel?.reloadData()
    }

    private func showModel() {
        show(pane.visibleItems)
    }

    private func applySelection(_ selection: Set<URL>) {
        guard isShown, Set(selectedItems.map(\.url)) != selection else { return }
        let paths = indexPaths(for: selection)
        isApplyingSelection = true
        collectionView.selectionIndexPaths = paths
        isApplyingSelection = false
        if let first = paths.min() { scroll(to: first) }
        previewPanel?.reloadData()
    }

    private func indexPaths(for selection: Set<URL>) -> Set<IndexPath> {
        guard !selection.isEmpty else { return [] }
        let matcher = FileItemMatcher(selection)
        return Set(items.indices.lazy.filter { matcher.contains(self.items[$0]) }.map { IndexPath(item: $0, section: 0) })
    }

    private func scroll(to indexPath: IndexPath) {
        guard items.indices.contains(indexPath.item) else { return }
        collectionView.scrollToItems(at: [indexPath], scrollPosition: .nearestHorizontalEdge)
    }

    var selectedItems: [FileItem] {
        collectionView.selectionIndexPaths.map(\.item).sorted().compactMap { items.indices.contains($0) ? items[$0] : nil }
    }

    var hasSelection: Bool { !collectionView.selectionIndexPaths.isEmpty }

    /// Clicks, arrows and ⌘A (the delegate calls) and the right-click adjustment write the selection back.
    /// ⌘-double-click on a folder icon: selects just it and opens it in a new tab.
    private func openInNewTab(at path: IndexPath) {
        guard items.indices.contains(path.item), items[path.item].isFolder else { return }
        collectionView.selectionIndexPaths = [path]
        selectionChanged()
        openSelectionInNewTab()
    }

    private func selectionChanged() {
        guard !isApplyingSelection else { return }
        let selection = Set(selectedItems.map(\.url))
        if selection != pane.selection { pane.selection = selection }
        previewPanel?.reloadData()
    }

    // MARK: NSCollectionViewDataSource / Delegate

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

    /// Shows the cached thumbnail, else the file's icon and asks for its thumbnail.
    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let cell = collectionView.makeItem(withIdentifier: FileIconItem.identifier, for: indexPath) as? FileIconItem ?? FileIconItem()
        let item = items[indexPath.item]
        let scale = scale
        cell.show(item, image: thumbnails.cached(item, scale: scale) ?? icon(for: item))
        cell.isEmphasized = isEmphasized
        thumbnails.load(item, scale: scale) { [weak cell] thumbnail in
            if cell?.item?.url == item.url { cell?.imageView?.image = thumbnail }
        }
        return cell
    }

    func collectionView(
        _ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath
    ) {
        if let shown = (item as? FileIconItem)?.item { thumbnails.cancel(shown, scale: scale) }
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { selectionChanged() }
    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { selectionChanged() }

    private var scale: CGFloat { view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    /// Selection draws in the accent color while the grid has focus in the key window, gray otherwise.
    private var isEmphasized: Bool {
        guard let window = collectionView.window else { return false }
        return window.isKeyWindow && window.firstResponder === collectionView
    }

    /// `hasFocus` comes from the grid's responder change: while it resigns, the window still reports it
    /// as first responder.
    private func updateEmphasis(hasFocus: Bool? = nil) {
        let emphasized = hasFocus.map { $0 && collectionView.window?.isKeyWindow == true } ?? isEmphasized
        for case let cell as FileIconItem in collectionView.visibleItems() { cell.isEmphasized = emphasized }
    }

    // MARK: Drag and drop

    private let springLoader = SpringLoader()

    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool {
        renaming == nil
    }

    /// Icons drag as file URLs: to the other pane, folders, the sidebar and other apps.
    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
        items.indices.contains(indexPath.item) ? items[indexPath.item].url as NSURL : nil
    }

    /// Drops land on a folder icon (which springs open after a hover) or, anywhere else, in the pane's
    /// folder (refused in virtual folders). `IconGridLayout` draws no insertion gap for the latter.
    func collectionView(
        _ collectionView: NSCollectionView, validateDrop draggingInfo: any NSDraggingInfo,
        proposedIndexPath proposedDropIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
        dropOperation proposedDropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>
    ) -> NSDragOperation {
        let folder = dropFolder(at: proposedDropIndexPath.pointee as IndexPath, proposedDropOperation.pointee)
        if folder == nil { proposedDropOperation.pointee = .before }
        let pane = pane
        springLoader.hover(folder?.url) { pane.navigate(to: $0) }
        guard let target = folder?.url ?? pane.currentURL else { return [] }
        return dropOperation(draggingInfo, into: target)
    }

    func collectionView(
        _ collectionView: NSCollectionView, acceptDrop draggingInfo: any NSDraggingInfo, indexPath: IndexPath,
        dropOperation: NSCollectionView.DropOperation
    ) -> Bool {
        springLoader.cancel()
        guard let target = dropFolder(at: indexPath, dropOperation)?.url ?? pane.currentURL else { return false }
        return acceptDrop(draggingInfo, into: target)
    }

    /// The folder a drop proposed `on` the item at `indexPath` goes into; nil for the pane's folder.
    private func dropFolder(at indexPath: IndexPath, _ operation: NSCollectionView.DropOperation) -> FileItem? {
        guard operation == .on, items.indices.contains(indexPath.item), items[indexPath.item].isFolder else { return nil }
        return items[indexPath.item]
    }

    // MARK: Actions

    func focus() {
        view.window?.makeFirstResponder(collectionView)
    }

    /// Selects the first item whose name starts with the typed prefix (keys less than a second apart extend it).
    private func typeSelect(_ event: NSEvent) {
        guard let characters = event.characters else { return }
        let extends = event.timestamp - typeSelect.time < 1
        typeSelect = ((extends ? typeSelect.prefix : "") + characters, event.timestamp)
        guard let index = Self.typeSelectIndex(for: typeSelect.prefix, in: items) else { return }
        let path = IndexPath(item: index, section: 0)
        collectionView.selectionIndexPaths = [path]
        selectionChanged()
        scroll(to: path)
    }

    /// `name` as the icon view shows it in `width` points: the first line wraps (at a word break if there
    /// is one), the rest goes on a second line, middle-truncated if it doesn't fit (as Finder does). The
    /// lines are joined with a line break, so a word-wrapping label shows them as computed.
    static func twoLineName(_ name: String, font: NSFont, width: CGFloat) -> String {
        let storage = NSTextStorage(string: name, attributes: [.font: font])
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        guard storage.length > 0 else { return name }
        var firstLineGlyphs = NSRange()
        layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: &firstLineGlyphs)
        let firstLineEnd = layout.characterRange(forGlyphRange: firstLineGlyphs, actualGlyphRange: nil).upperBound
        let characters = name as NSString
        guard firstLineEnd < characters.length else { return name }

        let firstLine = characters.substring(to: firstLineEnd).trimmingCharacters(in: .whitespaces)
        let rest = Array(characters.substring(from: firstLineEnd))
        func fits(_ line: String) -> Bool { (line as NSString).size(withAttributes: [.font: font]).width <= width }
        /// `rest` keeping `kept` characters, split around an ellipsis.
        func truncated(keeping kept: Int) -> String {
            kept >= rest.count ? String(rest) : String(rest[..<((kept + 1) / 2)]) + "…" + String(rest[(rest.count - kept / 2)...])
        }
        // Binary search for the most characters that fit.
        var low = 0, high = rest.count
        while low < high {
            let mid = (low + high + 1) / 2
            if fits(truncated(keeping: mid)) { low = mid } else { high = mid - 1 }
        }
        return firstLine + "\n" + truncated(keeping: low)
    }

    /// The first of `items` whose name starts with `prefix`, ignoring case and diacritics.
    nonisolated static func typeSelectIndex(for prefix: String, in items: [FileItem]) -> Int? {
        guard !prefix.isEmpty else { return nil }
        return items.firstIndex { $0.name.range(of: prefix, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil }
    }

    // MARK: Context menu

    /// Built when it opens, after `FileCollectionView.menu(for:)` has focused the grid and adjusted the selection.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let (items, picker) = contextMenuItems(for: selectedItems)
        sharePicker = picker
        for item in items { menu.addItem(item) }
    }

    // MARK: Inline rename

    /// Edits the name under `url`'s icon in place.
    func beginRenaming(_ url: URL) {
        let path = url.standardizedFileURL.path
        func index() -> Int? { items.firstIndex { $0.url.standardizedFileURL.path == path } }
        // The model may already list a just-created item that the grid hasn't shown yet.
        if index() == nil { showModel() }
        guard renaming == nil, let index = index() else { return }
        let indexPath = IndexPath(item: index, section: 0)
        collectionView.selectionIndexPaths = [indexPath]
        selectionChanged()
        scroll(to: indexPath)
        collectionView.layoutSubtreeIfNeeded()
        guard let cell = collectionView.item(at: indexPath) as? FileIconItem, let field = cell.textField else { return }

        let item = items[index]
        renaming = (item, cell, false)
        cell.isEditing = true
        field.delegate = self
        view.window?.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = FileListViewController.renameSelection(for: item.name, isFolder: item.isFolder)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard commandSelector == #selector(NSResponder.cancelOperation(_:)), renaming != nil else { return false }
        renaming?.cancelled = true
        view.window?.makeFirstResponder(collectionView) // ends editing
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let (item, cell, cancelled) = renaming, let field = cell.textField, notification.object as? NSTextField === field else { return }
        let newName = field.stringValue
        renaming = nil
        field.delegate = nil
        cell.isEditing = false // shows the (two-line) name again
        // As in the list: hand focus back unless the user clicked elsewhere (deferred, this callback re-enters).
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

    // MARK: Icons

    /// System icon for the item at icon size, looked up once per URL (only for items actually displayed).
    private func icon(for item: FileItem) -> NSImage {
        let key = item.url as NSURL
        if let cached = iconCache.object(forKey: key) { return cached }
        let icon = NSWorkspace.shared.icon(forFile: item.url.path)
        icon.size = NSSize(width: ThumbnailCache.side, height: ThumbnailCache.side)
        iconCache.setObject(icon, forKey: key)
        return icon
    }
}

// `@preconcurrency`: Quartz's protocols aren't main-actor annotated, but are only called on the main thread.
extension FileIconViewController: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        collectionView.selectionIndexPaths.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        selectedItems[index].url as NSURL
    }

    /// While the panel is key, arrows move the grid selection (the panel then follows it) and Space closes it.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown, [123, 124, 125, 126, 49].contains(event.keyCode) else { return false } // ←, →, ↓, ↑, Space
        collectionView.keyDown(with: event)
        return true
    }
}

/// Collection view that turns Space into Quick Look, typed characters into type-select, a double-click
/// on an icon into `onDoubleClick` (with ⌘: `onCommandDoubleClick`) and Tab into "switch pane" (when `onTab` handles it), and on
/// right-click focuses itself and adjusts the selection for its context menu. Arrows, ⌘A and
/// rubber-band selection are standard behavior; Return is File > Rename's key equivalent.
private final class FileCollectionView: NSCollectionView {
    var onQuickLook: (() -> Void)?
    var onTab: (() -> Bool)?
    var onDoubleClick: (() -> Void)?
    var onCommandDoubleClick: ((IndexPath) -> Void)?
    var onTypeSelect: ((NSEvent) -> Void)?
    /// The selection changed without a delegate call (right-click adjustment).
    var onSelectionChange: (() -> Void)?
    /// Became (true) or stopped being (false) first responder (selection color).
    var onFocusChange: ((Bool) -> Void)?
    /// A drag left the grid (stops spring-loading).
    var onDragExit: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocusChange?(true) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onFocusChange?(false) }
        return resigned
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        super.draggingExited(sender)
        onDragExit?()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        super.draggingEnded(sender)
        onDragExit?()
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        guard event.clickCount == 2, let clicked = clickedItem(at: event.locationInWindow) else { return }
        let modifiers = Self.plainModifiers(event).intersection([.command, .shift, .control, .option])
        if modifiers.isEmpty, selectionIndexPaths == [clicked] {
            onDoubleClick?()
        } else if modifiers == .command {
            onCommandDoubleClick?(clicked)
        }
    }

    private func clickedItem(at windowPoint: NSPoint) -> IndexPath? {
        guard let path = indexPathForItem(at: convert(windowPoint, from: nil)),
              let surface = item(at: path)?.view as? FileIconItemView,
              surface.containsContent(at: surface.convert(windowPoint, from: nil)) else { return nil }
        return path
    }

    /// Right-click / ⌃-click: focuses the grid (making its pane active) and adjusts the selection
    /// (`FileContextMenu.selection`) before the menu's delegate builds it.
    override func menu(for event: NSEvent) -> NSMenu? {
        window?.makeFirstResponder(self)
        let clicked = clickedItem(at: event.locationInWindow)?.item ?? -1
        let selected = IndexSet(selectionIndexPaths.map(\.item))
        let rows = FileContextMenu.selection(afterClickOn: clicked, in: selected)
        if rows != selected {
            selectionIndexPaths = Set(rows.map { IndexPath(item: $0, section: 0) })
            onSelectionChange?()
        }
        return super.menu(for: event)
    }

    /// Tab never reaches `keyDown` (the window's key-view loop takes it first); see `FileOutlineView`.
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
        } else if event.specialKey == nil, modifiers.subtracting(.capsLock).isSubset(of: .shift), let characters = event.characters, !characters.isEmpty,
                  characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
            onTypeSelect?(event)
        } else {
            super.keyDown(with: event)
        }
    }

    private static func plainModifiers(_ event: NSEvent) -> NSEvent.ModifierFlags {
        event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
    }
}

/// Flow layout without the insertion gap NSCollectionView draws for drops between items: a drop that
/// isn't on a folder icon goes into the pane's folder, wherever it lands.
private final class IconGridLayout: NSCollectionViewFlowLayout {
    override func layoutAttributesForInterItemGap(before indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? { nil }
}

/// One icon: the image (icon or thumbnail) in a box that highlights when selected or targeted by a
/// drop, and the name below in a pill that highlights when selected. Hidden items are dimmed (as in
/// the list) unless selected and emphasized. The item surface receives clicks for collection-view tracking,
/// while the name field receives them during inline editing.
private final class FileIconItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("FileIconItem")
    static let size = NSSize(width: 104, height: 112)
    /// The name label's width; its text gets 4pt less (the cell's insets).
    private static let nameWidth = size.width - 12

    private(set) var item: FileItem?
    /// `item`'s name as shown (`twoLineName`); the field holds the full name while editing.
    private var displayName = ""
    var isEmphasized = false {
        didSet { if isEmphasized != oldValue { updateAppearance() } }
    }
    var isEditing = false {
        didSet {
            guard let field = textField else { return }
            if isEditing != oldValue { field.stringValue = isEditing ? item?.name ?? "" : displayName }
            field.isEditable = isEditing
            field.drawsBackground = isEditing
            field.backgroundColor = .textBackgroundColor
            (view as? FileIconItemView)?.isEditing = isEditing
            updateAppearance()
        }
    }
    override var isSelected: Bool {
        didSet { updateAppearance() }
    }
    override var highlightState: NSCollectionViewItem.HighlightState {
        didSet { updateAppearance() }
    }

    private let iconBox = FileIconItem.box(cornerRadius: 6)
    private let nameBox = FileIconItem.box(cornerRadius: 4)

    override func loadView() {
        let view = FileIconItemView()
        let image = NSImageView()
        image.imageScaling = .scaleProportionallyUpOrDown
        let name = NSTextField(wrappingLabelWithString: "")
        view.icon = image
        view.name = name
        name.alignment = .center
        name.font = .systemFont(ofSize: NSFont.smallSystemFontSize + 1)
        name.maximumNumberOfLines = 2
        name.lineBreakMode = .byWordWrapping // a truncating mode would make it a single line
        name.cell?.truncatesLastVisibleLine = true
        name.preferredMaxLayoutWidth = Self.nameWidth
        for subview in [iconBox, nameBox, image, name] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        let side = ThumbnailCache.side
        NSLayoutConstraint.activate([
            iconBox.topAnchor.constraint(equalTo: view.topAnchor),
            iconBox.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            iconBox.widthAnchor.constraint(equalToConstant: side + 8),
            iconBox.heightAnchor.constraint(equalToConstant: side + 8),
            image.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
            image.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: side),
            image.heightAnchor.constraint(equalToConstant: side),
            name.topAnchor.constraint(equalTo: iconBox.bottomAnchor, constant: 4),
            name.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            name.widthAnchor.constraint(lessThanOrEqualToConstant: Self.nameWidth),
            nameBox.topAnchor.constraint(equalTo: name.topAnchor, constant: -1),
            nameBox.bottomAnchor.constraint(equalTo: name.bottomAnchor, constant: 1),
            nameBox.leadingAnchor.constraint(equalTo: name.leadingAnchor, constant: -4),
            nameBox.trailingAnchor.constraint(equalTo: name.trailingAnchor, constant: 4),
        ])
        imageView = image
        textField = name
        self.view = view
        updateAppearance()
    }

    func show(_ item: FileItem, image: NSImage) {
        self.item = item
        imageView?.image = image
        if let field = textField, let font = field.font {
            displayName = FileIconViewController.twoLineName(item.name, font: font, width: Self.nameWidth - 4)
            field.stringValue = isEditing ? item.name : displayName
            field.toolTip = item.name
        }
        updateAppearance()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        item = nil
        isEditing = false
    }

    private func updateAppearance() {
        guard isViewLoaded else { return }
        let selected = isSelected && !isEditing
        iconBox.isHidden = !(selected || highlightState == .asDropTarget)
        nameBox.isHidden = !selected
        nameBox.fillColor = isEmphasized ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor
        textField?.textColor = selected && isEmphasized ? .alternateSelectedControlTextColor : .labelColor
        view.alphaValue = item?.isHidden == true && !(selected && isEmphasized) ? 0.5 : 1
    }

    private static func box(cornerRadius: CGFloat) -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.borderWidth = 0
        box.cornerRadius = cornerRadius
        box.fillColor = .quaternaryLabelColor
        box.isHidden = true
        return box
    }
}

/// Hit-test the item surface so AppKit can identify the item. During rename, let the editor take clicks.
private final class FileIconItemView: NSView {
    weak var icon: NSImageView?
    weak var name: NSTextField?
    var isEditing = false

    func containsContent(at point: NSPoint) -> Bool {
        icon?.frame.contains(point) == true || name?.frame.contains(point) == true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if isEditing { return hit }
        return containsContent(at: convert(point, from: superview)) ? self : nil
    }
}

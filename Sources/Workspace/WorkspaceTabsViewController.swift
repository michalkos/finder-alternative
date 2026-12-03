import AppKit

/// Hosts the selected split controller and keeps previously displayed controllers for their view state.
/// With multiple tabs, a strip appears above it. Tabs share the width equally (scrolling once they'd get
/// narrower than `TabItemView.minimumWidth`), the selected one is a raised pill, and dual-layout
/// tabs show both folder names side by side. Dragging a tab sideways reorders the tabs (it follows the
/// pointer, the others make room). Hovering a file drag over a tab selects it after the spring-loading delay,
/// so the drag can end in that tab's panes. Right-clicking a tab offers Duplicate Tab, Close Tab, Close Other Tabs
/// and Reopen Closed Tab.
@MainActor
final class WorkspaceTabsViewController: NSViewController {
    private static let stripHeight: CGFloat = 30
    private static let dividerHeight: CGFloat = 1
    private static let stripInset: CGFloat = 6
    private static let tabSpacing: CGFloat = 4

    private let tabs: WorkspaceTabs
    private let makeWorkspace: (WorkspaceTabs.Tab) -> WorkspaceSplitViewController
    private let tabBar = NSView()
    private let tabStrip = TabStripView()
    private let tabScroll = NSScrollView()
    private let workspaceHost = NSView()
    private var tabBarHeight: NSLayoutConstraint?
    private var tabItems: [TabItemView] = []
    private var lastRevealedTab: (id: UUID, frame: NSRect, viewportWidth: CGFloat)?
    /// The tab being dragged and where its left edge should be (under the pointer, as it was grabbed).
    private var draggedTab: (id: UUID, x: CGFloat)?
    private let springLoader = SpringLoader()
    /// The tab a file drag is over, if any.
    private var springTab: UUID?
    private var controllers: [UUID: WorkspaceSplitViewController] = [:]
    private var displayedID: UUID?
    private var stripObservation: Task<Void, Never>?

    var onAdd: (() -> Void)?
    var onSelect: ((UUID) -> Void)?
    var onClose: ((UUID) -> Void)?
    var onDuplicate: ((UUID) -> Void)?
    var onCloseOthers: ((UUID) -> Void)?
    var onReopenClosed: (() -> Void)?

    init(tabs: WorkspaceTabs, makeWorkspace: @escaping (WorkspaceTabs.Tab) -> WorkspaceSplitViewController) {
        self.tabs = tabs
        self.makeWorkspace = makeWorkspace
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit { stripObservation?.cancel() }

    var workspace: WorkspaceSplitViewController {
        let tab = tabs.selected
        if let controller = controllers[tab.id] { return controller }
        let controller = makeWorkspace(tab)
        controllers[tab.id] = controller
        return controller
    }

    override func loadView() {
        view = NSView()
        tabScroll.documentView = tabStrip
        tabScroll.drawsBackground = false
        tabScroll.hasHorizontalScroller = true
        tabScroll.hasVerticalScroller = false
        tabScroll.verticalScrollElasticity = .none
        tabScroll.scrollerStyle = .overlay
        tabScroll.autohidesScrollers = true

        let add = NSButton(image: symbol("plus", title: "New Tab", pointSize: 12), target: self, action: #selector(addTab(_:)))
        add.bezelStyle = .accessoryBarAction
        add.showsBorderOnlyWhileMouseInside = true
        add.contentTintColor = .secondaryLabelColor
        add.toolTip = "New Tab (⌘T)"
        add.setAccessibilityLabel("New Tab")
        let divider = NSBox()
        divider.boxType = .separator
        for child in [tabScroll, add, divider] {
            child.translatesAutoresizingMaskIntoConstraints = false
            tabBar.addSubview(child)
        }
        for child in [tabBar, workspaceHost] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
        }
        let barHeight = tabBar.heightAnchor.constraint(equalToConstant: 0)
        tabBarHeight = barHeight
        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            barHeight,
            tabScroll.topAnchor.constraint(equalTo: tabBar.topAnchor),
            tabScroll.leadingAnchor.constraint(equalTo: tabBar.leadingAnchor),
            tabScroll.trailingAnchor.constraint(equalTo: add.leadingAnchor, constant: -2),
            tabScroll.heightAnchor.constraint(equalToConstant: Self.stripHeight),
            add.centerYAnchor.constraint(equalTo: tabScroll.centerYAnchor),
            add.trailingAnchor.constraint(equalTo: tabBar.trailingAnchor, constant: -Self.stripInset),
            add.widthAnchor.constraint(equalToConstant: 26),
            add.heightAnchor.constraint(equalToConstant: 24),
            divider.topAnchor.constraint(equalTo: tabScroll.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: tabBar.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: tabBar.trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: Self.dividerHeight),
            workspaceHost.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            workspaceHost.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            workspaceHost.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            workspaceHost.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        showSelection()

        let tabs = tabs
        stripObservation = Task { [weak self] in
            for await labels in Observations({ tabs.tabs.map(TabLabel.init) }) {
                guard let self else { return }
                updateStrip(labels)
            }
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        layoutTabs()
    }

    /// Swaps the split view synchronously so commands immediately reach the new selected workspace.
    func showSelection() {
        guard isViewLoaded else { return }
        updateStrip(tabs.tabs.map(TabLabel.init))
        let selectedID = tabs.selected.id
        if displayedID != selectedID {
            if let displayedID, let old = controllers[displayedID] {
                old.detachFromWindow()
                old.view.removeFromSuperview()
                old.removeFromParent()
            }
            let controller = workspace
            addChild(controller)
            let content = controller.view
            content.translatesAutoresizingMaskIntoConstraints = false
            workspaceHost.addSubview(content)
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: workspaceHost.topAnchor),
                content.leadingAnchor.constraint(equalTo: workspaceHost.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: workspaceHost.trailingAnchor),
                content.bottomAnchor.constraint(equalTo: workspaceHost.bottomAnchor),
            ])
            displayedID = selectedID
            controller.attachToWindow()
        }
        let ids = Set(tabs.tabs.map(\.id))
        controllers = controllers.filter { ids.contains($0.key) }
    }

    private func updateStrip(_ labels: [TabLabel]) {
        let showsTabBar = labels.count > 1
        tabBar.isHidden = !showsTabBar
        tabBarHeight?.constant = showsTabBar ? Self.stripHeight + Self.dividerHeight : 0

        // Reuse item views by ID so title changes and closing other tabs keep hover and VoiceOver focus.
        let existing = Dictionary(uniqueKeysWithValues: tabItems.map { ($0.id, $0) })
        let items = labels.map { label in
            existing[label.id] ?? TabItemView(
                id: label.id,
                select: { [weak self] in self?.onSelect?(label.id) },
                close: { [weak self] in self?.onClose?(label.id) },
                menu: { [weak self] in self?.contextMenu(for: label.id) },
                drag: { [weak self] x in self?.dragTab(label.id, to: x) },
                fileDragHover: { [weak self] hovering in self?.fileDragHover(over: label.id, hovering) }
            )
        }
        let kept = Set(items.map(\.id))
        for item in tabItems where !kept.contains(item.id) { item.removeFromSuperview() }
        for item in items where item.superview == nil { tabStrip.addSubview(item) }
        if items.map(\.id) != tabItems.map(\.id) { tabStrip.setAccessibilityTabs(items) }
        tabItems = items
        if let draggedTab, !kept.contains(draggedTab.id) { self.draggedTab = nil } // closed mid-drag

        let selectedID = tabs.selected.id
        for (item, label) in zip(items, labels) {
            item.update(label, selected: label.id == selectedID, canClose: showsTabBar)
        }
        layoutTabs()
    }

    /// Width of each tab: the visible width split equally, but at least `TabItemView.minimumWidth`.
    private var tabWidth: CGFloat {
        let count = CGFloat(tabItems.count)
        let fill = (tabScroll.contentView.bounds.width - 2 * Self.stripInset - Self.tabSpacing * (count - 1)) / count
        return max(TabItemView.minimumWidth, floor(fill))
    }

    private func slotX(_ index: Int) -> CGFloat { Self.stripInset + CGFloat(index) * (tabWidth + Self.tabSpacing) }

    /// Splits the visible width equally between the tabs; below the minimum width the strip scrolls.
    /// A dragged tab sits under the pointer; while dragging (or when `animated`) the others slide into their slots.
    private func layoutTabs(animated: Bool = false) {
        let visibleWidth = tabScroll.contentView.bounds.width
        guard !tabBar.isHidden, visibleWidth > 0, !tabItems.isEmpty else { return }
        let animated = animated || draggedTab != nil
        let width = tabWidth
        let height = Self.stripHeight - 6
        let contentWidth = slotX(tabItems.count - 1) + width + Self.stripInset
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animated ? 0.15 : 0
            for (index, item) in tabItems.enumerated() {
                var frame = NSRect(x: slotX(index), y: 3, width: width, height: height)
                if let draggedTab, draggedTab.id == item.id {
                    frame.origin.x = min(max(draggedTab.x, Self.stripInset), contentWidth - Self.stripInset - width)
                    item.frame = frame
                } else if animated {
                    item.animator().frame = frame
                } else {
                    item.frame = frame
                }
            }
        }
        tabStrip.setFrameSize(NSSize(width: max(contentWidth, visibleWidth), height: Self.stripHeight))

        // The selected tab's slot, not its frame, which may still be animating there.
        guard draggedTab == nil, let index = tabItems.firstIndex(where: { $0.id == tabs.selected.id }) else { return }
        let frame = NSRect(x: slotX(index), y: 3, width: width, height: height).insetBy(dx: -Self.stripInset, dy: 0)
        guard lastRevealedTab?.id != tabs.selected.id || lastRevealedTab?.frame != frame
            || lastRevealedTab?.viewportWidth != visibleWidth else { return }
        lastRevealedTab = (tabs.selected.id, frame, visibleWidth)
        tabStrip.scrollToVisible(frame)
    }

    @objc private func addTab(_ sender: NSButton) { onAdd?() }

    /// A tab dragged so its left edge is at `x` (nil: released). Its center's slot is its new place in the order.
    private func dragTab(_ id: UUID, to x: CGFloat?) {
        guard let x else {
            draggedTab = nil
            return layoutTabs(animated: true)
        }
        guard let item = tabItems.first(where: { $0.id == id }) else { return }
        if draggedTab?.id != id {
            for other in tabItems { other.layer?.zPosition = 0 }
            item.layer?.zPosition = 1 // drawn above the tabs it passes over
        }
        draggedTab = (id, x)
        let center = x + tabWidth / 2
        let target = Int(((center - Self.stripInset) / (tabWidth + Self.tabSpacing)).rounded(.down))
        tabs.move(id, to: target)
        let labels = tabs.tabs.map(TabLabel.init)
        if labels.map(\.id) != tabItems.map(\.id) { updateStrip(labels) } else { layoutTabs() }
    }

    /// A file drag entered (`hovering`) or left tab `id`: spring-loads it (selects it after the delay).
    private func fileDragHover(over id: UUID, _ hovering: Bool) {
        if hovering {
            springTab = id
            springLoader.hover(id) { [weak self] in self?.onSelect?($0) }
        } else if springTab == id {
            springTab = nil
            springLoader.cancel()
        }
    }

    private func contextMenu(for id: UUID) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ActionMenuItem("Duplicate Tab") { [weak self] in self?.onDuplicate?(id) })
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("Close Tab") { [weak self] in self?.onClose?(id) })
        menu.addItem(ActionMenuItem("Close Other Tabs") { [weak self] in self?.onCloseOthers?(id) })
        menu.addItem(.separator())
        let reopen = ActionMenuItem("Reopen Closed Tab") { [weak self] in self?.onReopenClosed?() }
        reopen.isEnabled = tabs.canReopenClosedTab
        menu.addItem(reopen)
        return menu
    }
}

/// What a tab shows: one folder name per visible pane, plus full paths for the tooltip.
private struct TabLabel {
    let id: UUID
    let names: [String]
    let detail: String

    @MainActor init(tab: WorkspaceTabs.Tab) {
        id = tab.id
        let workspace = tab.workspace
        let locations = workspace.layout == .dual ? [workspace.left.location, workspace.right.location] : [workspace.left.location]
        names = locations.map { Self.name(of: $0) }
        detail = locations.map { $0.baseFolder?.path(percentEncoded: false) ?? Self.name(of: $0) }.joined(separator: "\n")
    }

    private static func name(of location: PaneLocation) -> String {
        switch location {
        case .folder(let url) where Trash.isTrash(url): "Trash"
        case .folder(let url): url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent
        case .tag(let name): name
        case .search(let query, _): "Search: \(query)"
        }
    }
}

/// Flipped document view of the tab scroller; exposed to VoiceOver as the tab group.
@MainActor
private final class TabStripView: NSView {
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("Workspace Tabs")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// One tab: selects on mouse down, closes via its hover × button or a middle click; right-click shows `menu`.
/// Dragging it sideways (past a few points) reports to `drag` where its left edge should be, then nil on release.
/// File drags entering and leaving it are reported to `fileDragHover` (it accepts no drop itself).
/// Dual-layout tabs show both folder names around a thin divider; each name truncates on its own,
/// so the shorter one stays whole when space runs out.
@MainActor
private final class TabItemView: NSView {
    static let minimumWidth: CGFloat = 132
    private static let sideInset: CGFloat = 26 // close button column, mirrored on the right to center the title
    private static let nameGap: CGFloat = 15 // space for the divider between the two names
    private static let selectedFill = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .white.withAlphaComponent(0.13) : .white
    }
    private static let hoverFill = NSColor.labelColor.withAlphaComponent(0.06)

    let id: UUID
    private let select: () -> Void
    private let close: () -> Void
    private let makeMenu: () -> NSMenu?
    private let drag: (CGFloat?) -> Void
    private let fileDragHover: (Bool) -> Void
    /// Pointer x (in the strip) at mouse down and its offset from the tab's left edge, and whether it has
    /// moved far enough to drag.
    private var dragStart: (x: CGFloat, grabOffset: CGFloat)?
    private var isDragging = false
    private let nameFields = [NSTextField(labelWithString: ""), NSTextField(labelWithString: "")]
    private let closeButton = NSButton()
    private var nameCount = 1
    private var dividerX: CGFloat?
    private var isSelected = false
    private var canClose = false
    private var isHovered = false {
        didSet {
            guard isHovered != oldValue else { return }
            updateCloseButton()
            needsDisplay = true
        }
    }

    init(
        id: UUID, select: @escaping () -> Void, close: @escaping () -> Void, menu: @escaping () -> NSMenu?,
        drag: @escaping (CGFloat?) -> Void, fileDragHover: @escaping (Bool) -> Void
    ) {
        self.id = id
        self.select = select
        self.close = close
        makeMenu = menu
        self.drag = drag
        self.fileDragHover = fileDragHover
        super.init(frame: .zero)
        wantsLayer = true // the dragged tab is raised by its layer's zPosition
        for field in nameFields {
            field.lineBreakMode = .byTruncatingMiddle
            field.maximumNumberOfLines = 1
            field.setAccessibilityElement(false)
            addSubview(field)
        }
        closeButton.image = symbol("xmark", title: "Close Tab", pointSize: 9, weight: .bold)
        closeButton.bezelStyle = .accessoryBarAction
        closeButton.showsBorderOnlyWhileMouseInside = true
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.toolTip = "Close Tab (⌘W)"
        closeButton.target = self
        closeButton.action = #selector(closeClicked(_:))
        closeButton.setAccessibilityElement(false) // VoiceOver closes the tab through its custom action.
        addSubview(closeButton)

        registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })

        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilitySubrole(NSAccessibility.Subrole(rawValue: "AXTabButton")) // no AppKit constant
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ label: TabLabel, selected: Bool, canClose: Bool) {
        nameCount = min(label.names.count, nameFields.count)
        let font = NSFont.systemFont(ofSize: 12, weight: selected ? .medium : .regular)
        for (index, field) in nameFields.enumerated() {
            field.isHidden = index >= nameCount
            field.stringValue = index < nameCount ? label.names[index] : ""
            field.font = font
            field.textColor = selected ? .labelColor : .secondaryLabelColor
        }
        toolTip = label.detail
        isSelected = selected
        self.canClose = canClose
        updateCloseButton()

        let title = label.names.joined(separator: ", ")
        closeButton.setAccessibilityLabel("Close \(title)")
        setAccessibilityLabel(title)
        setAccessibilityHelp(label.detail)
        setAccessibilityValue(selected)
        setAccessibilityCustomActions(canClose ? [
            NSAccessibilityCustomAction(name: "Close Tab") { [weak self] in
                self?.close()
                return true
            },
        ] : [])
        needsLayout = true
        needsDisplay = true
    }

    private func updateCloseButton() {
        closeButton.isHidden = !canClose || !isHovered
    }

    override func layout() {
        super.layout()
        closeButton.frame = NSRect(x: 5, y: (bounds.height - 18) / 2, width: 18, height: 18).integral
        let textRect = bounds.insetBy(dx: Self.sideInset, dy: 0)
        let fields = Array(nameFields.prefix(nameCount))
        // These labels are manually framed. The cell size includes the insets used when drawing text.
        let natural = fields.map { ceil(($0.cell?.cellSize ?? $0.intrinsicContentSize).width) }
        let gap = fields.count > 1 ? Self.nameGap : 0
        let available = max(0, textRect.width - gap)
        var widths = natural
        if natural.reduce(0, +) > available {
            if natural.count == 2 {
                // The shorter name keeps its full width when it fits in half; the longer one truncates.
                widths[0] = min(natural[0], max(available / 2, available - natural[1]))
                widths[1] = available - widths[0]
            } else {
                widths = [available]
            }
        }
        var x = floor(textRect.midX - (widths.reduce(0, +) + gap) / 2)
        dividerX = nil
        for (index, (field, width)) in zip(fields, widths).enumerated() {
            let height = ceil(field.intrinsicContentSize.height)
            field.frame = NSRect(x: x, y: floor((bounds.height - height) / 2), width: width, height: height)
            x += width
            if index == 0, fields.count > 1 {
                dividerX = floor(x + gap / 2) + 0.5
                x += gap
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let pill = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        if isSelected {
            Self.selectedFill.setFill()
            pill.fill()
            NSColor.separatorColor.setStroke()
            pill.lineWidth = 0.5
            pill.stroke()
        } else if isHovered {
            Self.hoverFill.setFill()
            pill.fill()
        }
        if let dividerX {
            let line = NSBezierPath()
            line.move(to: NSPoint(x: dividerX, y: bounds.midY - 6))
            line.line(to: NSPoint(x: dividerX, y: bounds.midY + 6))
            line.lineWidth = 1
            NSColor.tertiaryLabelColor.setStroke()
            line.stroke()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        if let window { isHovered = visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    // Labels never take clicks; only the visible × does.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview else { return nil }
        let local = convert(point, from: superview)
        if !closeButton.isHidden, closeButton.frame.contains(local) { return closeButton }
        return bounds.contains(local) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }
    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 1, dy: 1) }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 7, yRadius: 7).fill()
    }

    override func keyDown(with event: NSEvent) {
        if event.characters == " " { select() } else { super.keyDown(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        // ⌃-click is a right-click: it shows the menu without selecting.
        if event.modifierFlags.contains(.control) { return super.mouseDown(with: event) }
        isDragging = false
        select()
        // After selecting, which may scroll the strip to reveal this tab.
        dragStart = superview.map { strip in
            let x = strip.convert(event.locationInWindow, from: nil).x
            return (x, x - frame.minX)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragStart, let x = superview?.convert(event.locationInWindow, from: nil).x else { return }
        if !isDragging, abs(x - dragStart.x) < 4 { return }
        isDragging = true
        drag(x - dragStart.grabOffset)
    }

    override func mouseUp(with event: NSEvent) {
        if isDragging { drag(nil) }
        dragStart = nil
        isDragging = false
    }

    override func menu(for event: NSEvent) -> NSMenu? { makeMenu() }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        fileDragHover(true)
        return []
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { [] }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { fileDragHover(false) }
    // No `super` call: NSView doesn't implement this optional method.
    override func draggingEnded(_ sender: any NSDraggingInfo) { fileDragHover(false) }
    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2, canClose, bounds.contains(convert(event.locationInWindow, from: nil)) { close() }
    }

    override func accessibilityPerformPress() -> Bool {
        select()
        return true
    }

    @objc private func closeClicked(_ sender: NSButton) { close() }
}

@MainActor private func symbol(_ name: String, title: String, pointSize: CGFloat, weight: NSFont.Weight = .regular) -> NSImage {
    let image = NSImage(systemSymbolName: name, accessibilityDescription: title) ?? NSImage()
    return image.withSymbolConfiguration(.init(pointSize: pointSize, weight: weight)) ?? image
}

import AppKit

/// Inner split holding the left and right file panes, driven by `WorkspaceState`.
///
/// The right pane is created once; single layout only collapses its split item, so its view
/// (scroll position included) and `PaneState` survive. The active pane follows keyboard focus:
/// whichever pane contains the window's first responder is active, and clicking anywhere in a
/// pane (header included) focuses its file list.
@MainActor
final class WorkspaceSplitViewController: NSSplitViewController {
    let workspace: WorkspaceState
    private let leftPane: PaneViewController
    private let rightPane: PaneViewController
    private let rightItem: NSSplitViewItem
    /// Set while a collapse/expand animates, so intermediate frames don't overwrite `splitRatio`.
    private var isChangingLayout = false
    /// Layout passes before this tab has applied its divider position must not overwrite the model.
    private var hasAppliedSplitRatio = false
    private var focusObservation: NSKeyValueObservation?
    private var clickMonitor: Any?
    private var layoutObservation: Task<Void, Never>?

    /// `performOperation` runs the file operations the lists start themselves (inline rename, drops).
    /// `addToGroupItem` makes the lists' context menu "Add to Group ▸" item for the given folders.
    /// `fallbacks` are the restored panes whose saved folder was missing; each gets a banner.
    init(
        workspace: WorkspaceState, fallbacks: [PathFallback] = [], performOperation: @escaping (FileOperation) -> Void,
        addToGroupItem: @escaping ([URL]) -> NSMenuItem
    ) {
        self.workspace = workspace
        leftPane = PaneViewController(workspace: workspace, side: .left, fallback: fallbacks.first { $0.side == .left })
        rightPane = PaneViewController(workspace: workspace, side: .right, fallback: fallbacks.first { $0.side == .right })
        rightItem = NSSplitViewItem(viewController: rightPane)
        super.init(nibName: nil, bundle: nil)
        for browser in leftPane.browsers + rightPane.browsers {
            browser.performOperation = performOperation
            browser.addToGroupItem = addToGroupItem
            browser.isDualLayout = { workspace.layout == .dual }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit { layoutObservation?.cancel() }

    /// File list or icon grid of the active pane: the target of File/Go menu actions.
    var activeBrowser: any FileBrowser { paneController(workspace.activeSide).browser }

    /// Moves keyboard focus into `side`'s file list (or icon grid), which makes it the active pane.
    func focus(_ side: PaneSide) {
        paneController(side).browser.focus()
    }

    /// Moves keyboard focus into the active pane's filter field.
    func focusFilter() {
        paneController(workspace.activeSide).focusFilter()
    }

    /// Focuses the other pane (dual layout only). Returns whether it did.
    @discardableResult
    func switchPane() -> Bool {
        guard workspace.layout == .dual else { return false }
        focus(workspace.activeSide.opposite)
        return true
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        splitView.isVertical = true
        splitView.dividerStyle = .thin

        let leftItem = NSSplitViewItem(viewController: leftPane)
        for item in [leftItem, rightItem] {
            item.minimumThickness = 200
            item.holdingPriority = .defaultLow // both panes share window resizes
        }
        rightItem.canCollapse = true
        rightItem.isCollapsed = workspace.layout == .single
        addSplitViewItem(leftItem)
        addSplitViewItem(rightItem)
        for browser in leftPane.browsers + rightPane.browsers {
            browser.onTab = { [weak self] in self?.switchPane() ?? false }
        }

        let workspace = workspace
        layoutObservation = Task { [weak self] in
            for await layout in Observations({ workspace.layout }) {
                await self?.apply(layout)
            }
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        attachToWindow()
    }

    /// Called when the split becomes the selected tab. At initial launch, `viewDidAppear` retries if needed.
    func attachToWindow() {
        guard focusObservation == nil, let window = view.window else { return }
        window.layoutIfNeeded()
        if !rightItem.isCollapsed { applySplitRatio() }
        if window.attachedSheet == nil { focus(workspace.activeSide) }
        focusObservation = window.observe(\.firstResponder) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.firstResponderChanged() }
        }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.mouseDownInWindow(event) }
            return event
        }
    }

    func detachFromWindow() {
        hasAppliedSplitRatio = false
        focusObservation?.invalidate()
        focusObservation = nil
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    // MARK: Layout

    /// Animates the right pane to match `layout`; expanding restores the remembered divider ratio.
    private func apply(_ layout: PaneLayout) async {
        let collapse = layout == .single
        guard rightItem.isCollapsed != collapse else { return }
        if collapse, ownsFirstResponder(rightPane) { focus(.left) }

        isChangingLayout = true
        await NSAnimationContext.runAnimationGroup { _ in
            rightItem.animator().isCollapsed = collapse
        }
        if !collapse, view.window != nil { applySplitRatio() }
        isChangingLayout = false
    }

    private func applySplitRatio() {
        let width = splitView.bounds.width - splitView.dividerThickness
        guard width > 0 else { return }
        let wasChangingLayout = isChangingLayout
        isChangingLayout = true
        splitView.setPosition((width * workspace.splitRatio).rounded(), ofDividerAt: 0)
        isChangingLayout = wasChangingLayout
        hasAppliedSplitRatio = true
    }

    /// Records divider drags (and window resizes) into `splitRatio` while both panes show.
    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        guard view.window != nil, !isChangingLayout, !rightItem.isCollapsed else { return }
        let width = splitView.bounds.width - splitView.dividerThickness
        guard width > 0 else { return }
        guard hasAppliedSplitRatio else {
            if focusObservation != nil { applySplitRatio() }
            return
        }
        workspace.splitRatio = leftPane.view.frame.width / width
    }

    // MARK: Focus

    private func paneController(_ side: PaneSide) -> PaneViewController {
        side == .left ? leftPane : rightPane
    }

    private func ownsFirstResponder(_ pane: PaneViewController) -> Bool {
        guard let responder = view.window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: pane.view)
    }

    private func firstResponderChanged() {
        for pane in [leftPane, rightPane] where ownsFirstResponder(pane) {
            workspace.activate(pane.side)
        }
    }

    /// Clicking anywhere in a pane (breadcrumbs, empty list area, scroller) focuses that pane.
    private func mouseDownInWindow(_ event: NSEvent) {
        guard event.window === view.window else { return }
        for pane in [leftPane, rightPane] where !pane.view.isHiddenOrHasHiddenAncestor {
            let point = pane.view.convert(event.locationInWindow, from: nil)
            if pane.view.bounds.contains(point), !ownsFirstResponder(pane) {
                pane.browser.focus()
            }
        }
    }
}

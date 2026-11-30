import AppKit
import SwiftUI

/// A single file pane: SwiftUI breadcrumb header (which lays out this controller's inline filter
/// field at its trailing edge) above the AppKit file list or icon grid (per `pane.viewMode`; the other
/// one is kept, off screen and idle), all driven by the workspace's `PaneState` for `side`. After a
/// session restore that had to replace this pane's missing folder, a `PathFallbackBanner` floats over
/// the top of the list until it dismisses itself.
@MainActor
final class PaneViewController: NSViewController, NSSearchFieldDelegate {
    let workspace: WorkspaceState
    let side: PaneSide
    let fileList: FileListViewController
    let iconGrid: FileIconViewController
    private let fallback: PathFallback?
    private var banner: NSView?
    private let filterField = NSSearchField()
    private var header: NSView?
    /// The view on screen (`browser` once loaded).
    private var shownBrowser: (any FileBrowser)?
    private var observations: [Task<Void, Never>] = []

    init(workspace: WorkspaceState, side: PaneSide, fallback: PathFallback? = nil) {
        self.workspace = workspace
        self.side = side
        self.fallback = fallback
        self.fileList = FileListViewController(pane: workspace.pane(side))
        self.iconGrid = FileIconViewController(pane: workspace.pane(side))
        super.init(nibName: nil, bundle: nil)
    }

    /// Both views; the workspace configures them alike.
    var browsers: [any FileBrowser] { [fileList, iconGrid] }

    /// The view `pane.viewMode` picks: the one menu actions act on.
    var browser: any FileBrowser { workspace.pane(side).viewMode == .list ? fileList : iconGrid }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit { for observation in observations { observation.cancel() } }

    override func loadView() {
        view = NSView()
        filterField.placeholderString = "Filter"
        filterField.sendsSearchStringImmediately = true
        filterField.target = self
        filterField.action = #selector(filterChanged)
        filterField.delegate = self
        let header = NSHostingView(rootView: PaneHeaderView(workspace: workspace, side: side, filterField: filterField))
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)
        self.header = header
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        addChild(fileList)
        addChild(iconGrid)
        showBrowser()
        if let fallback { showBanner(fallback, below: header) }

        // Model → field: navigation clears the filter; an invalid regex filter shows in red.
        let pane = workspace.pane(side)
        observations.append(Task { [weak self] in
            for await filter in Observations({ pane.filter }) {
                guard let self else { return }
                if filterField.stringValue != filter { filterField.stringValue = filter }
                filterField.textColor = PaneState.isInvalidFilter(filter) ? .systemRed : .labelColor
            }
        })
        observations.append(Task { [weak self] in
            for await _ in Observations({ pane.viewMode }) { self?.showBrowser() }
        })
    }

    /// Puts `browser` below the header in place of the other view, which stops following the model until
    /// it shows again. Focus moves along when the pane had it.
    private func showBrowser() {
        let next = browser
        guard next !== shownBrowser, let header else { return }
        let hadFocus = (view.window?.firstResponder as? NSView)?.isDescendant(of: view) == true && !(view.window?.firstResponder is NSText)
        if let shownBrowser {
            shownBrowser.isShown = false
            shownBrowser.view.removeFromSuperview()
        }
        next.isShown = true
        let browserView = next.view
        browserView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(browserView, positioned: .below, relativeTo: nil) // under the fallback banner
        NSLayoutConstraint.activate([
            browserView.topAnchor.constraint(equalTo: header.bottomAnchor),
            browserView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            browserView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            browserView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        shownBrowser = next
        if hadFocus { next.focus() }
    }

    // MARK: Filter

    /// ⌘F: puts keyboard focus (and so the active pane) in the filter field, selecting its text.
    func focusFilter() {
        view.window?.makeFirstResponder(filterField)
    }

    /// Every keystroke (and the field's clear button) filters instantly.
    @objc private func filterChanged() {
        workspace.pane(side).filter = filterField.stringValue
    }

    /// Esc clears the filter and returns to the list; Return and ↓ just return to the list.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.cancelOperation(_:)):
            filterField.stringValue = ""
            filterChanged()
            browser.focus()
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.moveDown(_:)):
            browser.focus()
        default:
            return false
        }
        return true
    }

    private func showBanner(_ fallback: PathFallback, below header: NSView) {
        let banner = NSHostingView(rootView: PathFallbackBanner(fallback: fallback, pane: workspace.pane(side)) { [weak self] in
            self?.dismissBanner()
        })
        banner.translatesAutoresizingMaskIntoConstraints = false
        banner.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) // truncate in narrow panes
        view.addSubview(banner)
        NSLayoutConstraint.activate([
            banner.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            banner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            banner.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 8),
        ])
        self.banner = banner
    }

    private func dismissBanner() {
        guard let banner else { return }
        self.banner = nil
        Task {
            await NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                banner.animator().alphaValue = 0
            }
            banner.removeFromSuperview()
        }
    }
}

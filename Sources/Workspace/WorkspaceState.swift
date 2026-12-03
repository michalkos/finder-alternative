import Foundation
import Observation

enum PaneSide: String, Codable, Sendable {
    case left, right

    var opposite: PaneSide { self == .left ? .right : .left }
}

enum PaneLayout: String, Codable, Sendable {
    case single, dual
}

/// Persistable slice of `WorkspaceState`, saved by SessionStore.
struct WorkspaceSnapshot: Codable, Equatable, Sendable {
    var left: PaneSnapshot
    var right: PaneSnapshot
    var layout: PaneLayout
    var activeSide: PaneSide
    var splitRatio: Double

    /// Seeds a new tab with the same layout and view modes and fresh pane histories. The active pane shows
    /// `location` when given; panes otherwise show their folder (a virtual folder's base folder, else `home`).
    func newTab(home: URL, opening location: PaneLocation? = nil) -> Self {
        func seed(_ pane: PaneSnapshot, side: PaneSide) -> PaneSnapshot {
            let initial = (side == activeSide ? location : nil) ?? .folder(pane.location.baseFolder ?? home)
            return PaneSnapshot(
                location: initial, backStack: [], forwardStack: [], sort: pane.sort, showHidden: pane.showHidden,
                viewMode: pane.viewMode
            )
        }
        return Self(
            left: seed(left, side: .left), right: seed(right, side: .right),
            layout: layout, activeSide: activeSide, splitRatio: splitRatio
        )
    }
}

/// Central workspace model: both panes, single/dual layout, which pane is active, and the divider ratio.
///
/// Both panes live for the workspace's lifetime: collapsing to single layout only hides the right
/// pane, it never resets its folder, history or selection. In single layout the left pane is active.
@Observable @MainActor
final class WorkspaceState {
    let left: PaneState
    let right: PaneState
    private(set) var layout: PaneLayout
    private(set) var activeSide: PaneSide
    /// Left pane's share of the dual-pane width, kept while collapsed so expanding restores it.
    var splitRatio: Double {
        didSet {
            let clamped = min(max(splitRatio, 0.1), 0.9)
            if clamped != splitRatio { splitRatio = clamped }
        }
    }

    /// `activeSide` is forced to `.left` in single layout.
    init(
        left: PaneState, right: PaneState, layout: PaneLayout = .single,
        activeSide: PaneSide = .left, splitRatio: Double = 0.5
    ) {
        self.left = left
        self.right = right
        self.layout = layout
        self.activeSide = layout == .dual ? activeSide : .left
        self.splitRatio = min(max(splitRatio, 0.1), 0.9)
    }

    /// Restores a saved workspace. Validate the snapshot first (`SessionRestore.validated`).
    /// `extras`: the costly item fields both panes load (`FileListColumns.extras`).
    convenience init(
        snapshot: WorkspaceSnapshot, extras: Set<FileItem.Extra> = [], loader: DirectoryLoader = DirectoryLoader(),
        isBrowsing: Bool = true
    ) {
        self.init(
            left: PaneState(snapshot: snapshot.left, extras: extras, loader: loader, isBrowsing: isBrowsing),
            right: PaneState(snapshot: snapshot.right, extras: extras, loader: loader, isBrowsing: isBrowsing),
            layout: snapshot.layout, activeSide: snapshot.activeSide, splitRatio: snapshot.splitRatio
        )
    }

    var snapshot: WorkspaceSnapshot {
        WorkspaceSnapshot(left: left.snapshot, right: right.snapshot, layout: layout, activeSide: activeSide, splitRatio: splitRatio)
    }

    func setBrowsing(_ enabled: Bool) {
        left.setBrowsing(enabled)
        right.setBrowsing(enabled)
    }

    func pane(_ side: PaneSide) -> PaneState { side == .left ? left : right }
    var activePane: PaneState { pane(activeSide) }
    var inactivePane: PaneState { pane(activeSide.opposite) }

    func setLayout(_ newLayout: PaneLayout) {
        layout = newLayout
        if newLayout == .single { activeSide = .left }
    }

    func toggleLayout() {
        setLayout(layout == .single ? .dual : .single)
    }

    /// Makes `side` the active pane. The right pane can only be active in dual layout.
    func activate(_ side: PaneSide) {
        guard side == .left || layout == .dual else { return }
        activeSide = side
    }

    /// Points the inactive pane at the active pane's location (dual layout only).
    func matchInactivePaneToActive() {
        guard layout == .dual else { return }
        inactivePane.navigate(to: activePane.location)
    }

    /// Swap Panes (dual layout only): the panes trade folders, histories, selection and view settings.
    /// The active side stays, so focus stays where it was in the window.
    func swapPanes() {
        guard layout == .dual else { return }
        left.swapContents(with: right)
    }

    /// Opens `location` in the inactive pane, expanding to dual layout first if needed. Focus stays put.
    func openInInactivePane(_ location: PaneLocation) {
        setLayout(.dual)
        inactivePane.navigate(to: location)
    }
}

import AppKit
import SwiftUI

/// Per-pane header (hosted in `PaneViewController`): folder icon + clickable breadcrumb of the
/// current folder's ancestors (in a tag view: the tag's name; in search results: the query and its root;
/// in the Trash: "Trash", with a link to the Full Disk Access settings when it can't be read),
/// and a summary line "N items, X available" ("M of N items" while filtering, "S of N items selected (Y)"
/// with several selected, Y being the selected files' size, "searching…" while a search runs; the filter is
/// typed in the toolbar's search field). In dual layout an accent-colored bar along the top
/// marks the active pane. Files dropped onto a breadcrumb segment move or copy into that folder.
struct PaneHeaderView: View {
    let workspace: WorkspaceState
    let side: PaneSide
    /// Runs the file operations of drops onto breadcrumb segments.
    let performOperation: (FileOperation) -> Void
    /// Breadcrumb segments' frames, and the one a file drag is over (highlighted); drops are handled by
    /// the hosting view (`PaneHeaderHostingView`).
    let drops = BreadcrumbDrops()
    /// Where breadcrumb frames are measured: the header's bounds, top-left origin.
    static let coordinateSpace = "PaneHeader"
    @State private var availableCapacity: Int64?
    /// Breadcrumb segment under the mouse; it gets top layout priority so its truncated title expands.
    @State private var hoveredCrumb: URL?

    private var pane: PaneState { workspace.pane(side) }
    private var showsActiveBar: Bool { workspace.layout == .dual && workspace.activeSide == side }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                switch pane.location {
                case .folder where pane.isTrash:
                    Image(systemName: "trash").frame(width: 16, height: 16)
                    Text("Trash").fontWeight(.semibold)
                case .folder(let folder): breadcrumb(folder)
                case .tag(let name):
                    Image(systemName: "tag").frame(width: 16, height: 16)
                    Text(name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                case .search(let query, let root):
                    Image(systemName: "magnifyingglass").frame(width: 16, height: 16)
                    Text("“\(query)” in \(FileManager.default.displayName(atPath: root.path))")
                        .fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                }
            }
            HStack(spacing: 6) {
                Text(summary).foregroundStyle(.secondary)
                if pane.isTrash, pane.loadError == .permissionDenied {
                    Button("Open Privacy Settings…") { NSWorkspace.shared.open(Trash.fullDiskAccessSettings) }
                        .buttonStyle(.link)
                }
            }
            .font(.caption)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(showsActiveBar ? Color.accentColor : .clear)
                .frame(height: 2)
        }
        .task(id: pane.currentURL) {
            // Keep the previous value until the new one arrives (usually the same volume), so the
            // summary line doesn't flash shorter and back on every folder change.
            guard let url = pane.currentURL else { availableCapacity = nil; return }
            availableCapacity = await PaneHeaderFormat.availableCapacity(at: url)
        }
        .coordinateSpace(.named(Self.coordinateSpace))
    }

    /// Folder icon, then `folder` and its ancestors as buttons (root first, or the home folder when
    /// inside it). The hovered segment shows its full title, squeezing the others.
    @ViewBuilder private func breadcrumb(_ folder: URL) -> some View {
        FolderIcon(url: folder)
        let crumbs = PaneHeaderFormat.ancestors(of: folder)
        ForEach(crumbs, id: \.self) { url in
            let isCurrent = url.path == folder.path
            if url != crumbs.first {
                Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary)
            }
            Button(FileManager.default.displayName(atPath: url.path)) { pane.navigate(to: url) }
                .buttonStyle(.plain)
                .fontWeight(isCurrent ? .semibold : .regular)
                .foregroundStyle(isCurrent ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(hoveredCrumb == url ? 2 : isCurrent ? 1 : 0)
                .background {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(drops.target == url ? Color.accentColor.opacity(0.25) : .clear)
                        .padding(.horizontal, -2)
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.coordinateSpace)) } action: { drops.frames[url] = $0 }
                .onDisappear { drops.frames[url] = nil }
                .onHover { hovering in
                    withAnimation(.easeOut(duration: 0.2)) {
                        if hovering { hoveredCrumb = url } else if hoveredCrumb == url { hoveredCrumb = nil }
                    }
                }
        }
    }

    private var summary: String {
        if let error = pane.loadError { return PaneHeaderFormat.message(for: error, inTrash: pane.isTrash) }
        let summary = PaneHeaderFormat.summary(
            itemCount: pane.items.count,
            shownCount: pane.filter.isEmpty ? nil : pane.visibleItems.count,
            selectedCount: pane.selection.count,
            selectedSize: pane.selection.count > 1 ? pane.selectedFilesSize : nil,
            availableCapacity: availableCapacity
        )
        guard case .search = pane.location else { return summary }
        return PaneHeaderFormat.searchSummary(summary, itemCount: pane.items.count, isSearching: pane.isSearching)
    }
}

/// A folder's Finder icon at 16 pt. Its own view so the icon is fetched only when `url` changes:
/// `NSWorkspace.icon(forFile:)` returns a new image each call, which SwiftUI would cross-fade on every
/// header re-render (e.g. the breadcrumb hover animation), making the icon flash.
private struct FolderIcon: View {
    let url: URL

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
            .resizable()
            .frame(width: 16, height: 16)
    }
}

/// Breadcrumb segments as drop targets: `PaneHeaderView` reports where each segment is, and
/// `PaneHeaderHostingView` handles drags over them and sets `target`, which the view highlights.
@Observable @MainActor
final class BreadcrumbDrops {
    /// Each segment's folder → its frame in `PaneHeaderView.coordinateSpace`.
    @ObservationIgnored var frames: [URL: CGRect] = [:]
    /// The segment a file drag would drop into.
    var target: URL?

    func folder(at point: CGPoint) -> URL? {
        frames.first { $0.value.contains(point) }?.key
    }
}

/// Hosts `PaneHeaderView` and takes file drags onto its breadcrumb segments (`BreadcrumbDrops`) in AppKit,
/// where the drag's source operations are known (SwiftUI's drop info lacks them): files move or copy into
/// the segment's folder by `FileDrop.transfer`, like drops on list rows. File promises aren't taken here.
final class PaneHeaderHostingView: NSHostingView<PaneHeaderView> {
    required init(rootView: PaneHeaderView) {
        super.init(rootView: rootView)
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var drops: BreadcrumbDrops { rootView.drops }

    /// The drop `sender` would make here: its files, the segment's folder and the transfer, or nil.
    private func drop(_ sender: any NSDraggingInfo) -> (sources: [URL], folder: URL, transfer: FileDrop.Transfer)? {
        let point = convert(sender.draggingLocation, from: nil)
        let sources = FileDrop.fileURLs(on: sender.draggingPasteboard)
        guard let folder = drops.folder(at: CGPoint(x: point.x, y: isFlipped ? point.y : bounds.height - point.y)),
              let transfer = FileDrop.transfer(
                  sources, into: folder, allowed: sender.draggingSourceOperationMask,
                  optionHeld: NSEvent.modifierFlags.contains(.option), isSameVolume: FileOperationRunner.isSameVolume
              ) else { return nil }
        return (sources, folder, transfer)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let drop = drop(sender)
        if drops.target != drop?.folder { drops.target = drop?.folder }
        return drop?.transfer.dragOperation(allowed: sender.draggingSourceOperationMask) ?? []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { drops.target = nil }
    // No `super` call: NSView doesn't implement this optional method.
    override func draggingEnded(_ sender: any NSDraggingInfo) { drops.target = nil }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        drops.target = nil
        guard let drop = drop(sender) else { return false }
        rootView.performOperation(drop.transfer.operation(drop.sources, into: drop.folder))
        return true
    }
}

/// Pure formatting/path logic behind `PaneHeaderView`.
enum PaneHeaderFormat {
    /// `url` and all its ancestors, root first: `/var/log` → `[/, /var, /var/log]`. Inside `home` the chain
    /// starts there instead: `/Users/me/Documents` → `[/Users/me, /Users/me/Documents]`.
    static func ancestors(of url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        let homePath = home.standardizedFileURL.path
        var chain = [url.standardizedFileURL]
        while let last = chain.last, last.path != "/", last.path != homePath {
            chain.append(last.deletingLastPathComponent())
        }
        return chain.reversed()
    }

    /// "1 item" / "12 items, 1.2 TB available" (free space omitted until known); with `shownCount`
    /// (a filter is active) "3 of 12 items"; with more than one selected "2 of 12 items selected"
    /// (counted against the shown items), plus the selected files' `selectedSize` when known:
    /// "2 of 12 items selected (14.2 MB)".
    static func summary(
        itemCount: Int, shownCount: Int? = nil, selectedCount: Int = 0, selectedSize: Int64? = nil, availableCapacity: Int64?
    ) -> String {
        var count = itemCount == 1 ? "1 item" : "\(itemCount.formatted()) items"
        if selectedCount > 1 {
            let total = shownCount ?? itemCount
            count = "\(selectedCount.formatted()) of \(total.formatted()) items selected"
            if let selectedSize { count += " (\(ByteCountFormatter.string(fromByteCount: selectedSize, countStyle: .file)))" }
        } else if let shownCount {
            count = "\(shownCount.formatted()) of \(count)"
        }
        guard let availableCapacity else { return count }
        return "\(count), \(ByteCountFormatter.string(fromByteCount: availableCapacity, countStyle: .file)) available"
    }

    /// Search results' `summary` with its state: "12 items, searching…" while running, "10,000 items
    /// (limit reached)" when it stopped at `PaneState.searchResultLimit`.
    static func searchSummary(_ summary: String, itemCount: Int, isSearching: Bool) -> String {
        if isSearching { return "\(summary), searching…" }
        return itemCount >= PaneState.searchResultLimit ? "\(summary) (limit reached)" : summary
    }

    /// The summary line of a pane whose folder can't be listed. `inTrash`: macOS lets only apps with Full Disk
    /// Access read the Trash.
    static func message(for error: DirectoryLoadError, inTrash: Bool = false) -> String {
        switch error {
        case .permissionDenied where inTrash: "Pairpane needs Full Disk Access to show the Trash"
        case .notFound: "Folder not found"
        case .permissionDenied: "You don't have permission to view this folder"
        case .notADirectory: "Not a folder"
        case .other(let description): description
        }
    }

    /// Free space on the volume containing `url`, as Finder reports it. Queried off the main actor.
    @concurrent
    static func availableCapacity(at url: URL) async -> Int64? {
        var url = url
        url.removeAllCachedResourceValues() // otherwise a revisited URL reports stale free space
        return (try? url.resourceValues(forKeys: VolumeCapacity.keys)).flatMap(VolumeCapacity.available(in:))
    }
}

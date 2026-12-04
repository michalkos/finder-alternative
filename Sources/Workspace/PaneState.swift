import Foundation
import Observation

/// How a pane shows its items: the list (`FileListViewController`) or an icon grid (`FileIconViewController`).
/// Raw values are saved in the session.
enum PaneViewMode: String, Codable, CaseIterable, Sendable {
    case list, icons
}

/// Persistable slice of a pane's state, saved by SessionStore. Fields only, no I/O.
struct PaneSnapshot: Codable, Equatable, Sendable {
    var location: PaneLocation
    var backStack: [PaneLocation]
    var forwardStack: [PaneLocation]
    var sort: FileSortDescriptor
    var showHidden: Bool
    /// Restored after the first load; entries no longer in the folder are dropped then.
    var selection: Set<URL> = []
    var viewMode = PaneViewMode.list
}

extension PaneSnapshot {
    /// Sessions saved before view modes existed have no `viewMode`: those panes show the list.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        location = try container.decode(PaneLocation.self, forKey: .location)
        backStack = try container.decode([PaneLocation].self, forKey: .backStack)
        forwardStack = try container.decode([PaneLocation].self, forKey: .forwardStack)
        sort = try container.decode(FileSortDescriptor.self, forKey: .sort)
        showHidden = try container.decode(Bool.self, forKey: .showHidden)
        selection = try container.decode(Set<URL>.self, forKey: .selection)
        viewMode = try container.decodeIfPresent(PaneViewMode.self, forKey: .viewMode) ?? .list
    }
}

/// State of one file pane: current location, back/forward history, loaded items, selection, sort,
/// the inline name filter and the toolbar's recursive search.
///
/// Selection follows navigation like Finder: going up to an ancestor (⌘↑, breadcrumbs) selects the child
/// folder you came from, and Back/Forward restore the selection a location had when you left it. Either is
/// applied once the new listing lands; entries no longer listed are dropped.
///
/// Every navigation cancels the in-flight load and starts a new one; results from a superseded
/// load are dropped. `items` keeps showing the previous location until the new load lands (no flash).
/// The current folder is watched (FSEvents) and reloaded live (on network volumes also when the window
/// becomes key: `reloadIfOnNetworkVolume`); if it disappears (deleted, moved, volume ejected) the pane falls
/// back to the nearest existing ancestor. A tag location is a live
/// Spotlight query instead: its results update as files gain or lose the tag. A search location walks
/// its root's tree and appends matches as they're found; its results are a snapshot (⌘R re-runs it).
///
/// In a folder, the list can expand subfolders in place (outline): `expanded` holds each expanded
/// folder's children, loaded lazily and sorted and filtered for hidden items like `items`, watched by
/// the same stream as the folder and reloaded live. Expansion isn't remembered: every navigation
/// collapses everything. Selection may include items at any depth; a restored one (Back/Forward, relaunch)
/// selects the top-level folder of items that were inside expanded folders. The icon view (`viewMode`)
/// is flat: switching to it collapses everything.
///
/// With `calculatesFolderSizes` on, the listed folders' sizes (`folderSizes`) are calculated one at a time
/// off the main actor after each listing lands, without holding up the listing or navigation.
@Observable @MainActor
final class PaneState {
    /// A back/forward history entry: a location and the selection it had when the pane left it.
    private struct HistoryEntry {
        var location: PaneLocation
        var selection: Set<URL> = []
    }

    private(set) var location: PaneLocation
    private var back: [HistoryEntry]
    private var forward: [HistoryEntry]
    /// History locations, oldest first (the last one is where Back goes). Saved selections aren't persisted.
    var backStack: [PaneLocation] { back.map(\.location) }
    var forwardStack: [PaneLocation] { forward.map(\.location) }
    private(set) var items: [FileItem] = [] {
        didSet { calculateFolderSizes() }
    }
    /// How the last reload of the shown folder (live or not) changed `items` (`from` → `to`, as `items` held
    /// them), so the list can patch its rows instead of reloading them all (the icon grid reloads:
    /// `NSCollectionView`'s batch updates cost more). It can be stale: a view checks it describes its own change
    /// by comparing arrays, O(1) for the same storage. Cleared on navigation and sort changes.
    @ObservationIgnored private(set) var lastUpdate: (from: [FileItem], to: [FileItem], rows: ListUpdate)?
    /// Set when the last load of `currentURL` (or a search's root) failed; `items` is then empty.
    private(set) var loadError: DirectoryLoadError?
    /// True while a search location is still walking its tree (`items` keeps growing).
    private(set) var isSearching = false
    var selection: Set<URL> = []
    var sort: FileSortDescriptor {
        didSet {
            guard sort != oldValue, !isSwapping else { return }
            resortInBackground()
        }
    }
    var showHidden: Bool {
        didSet { if showHidden != oldValue, !isSwapping { reload() } }
    }
    /// List or icons, per pane. Icons show `visibleItems` only, so switching to them collapses expanded
    /// folders; a selection inside one selects that folder.
    var viewMode: PaneViewMode {
        didSet {
            guard viewMode == .icons, !expanded.isEmpty, !isSwapping else { return }
            selection = Self.listedAncestors(of: selection, in: items)
            collapseAll()
            trimSelection()
        }
    }
    /// The costly item fields to load (those of the shown file list columns; pass them to `init` so the
    /// first load has them); adding one reloads.
    var extras: Set<FileItem.Extra> = [] {
        didSet { if !extras.isSubset(of: oldValue) { reload() } }
    }
    /// Inline filter text (substring, or regex when it starts with "/": see `filtered`); narrows
    /// `visibleItems`. Not persisted, cleared on every navigation.
    var filter = ""

    /// `items` matching `filter`: what the file list shows. Selected items hidden by the filter stay
    /// in `selection` (and come back when it's cleared) but aren't acted on, since actions use the list's rows.
    /// The filter applies to the top level only, not to expanded folders' children.
    var visibleItems: [FileItem] { Self.filtered(items, by: filter) }

    /// Expanded folders (listed URLs, at any depth) → their children, sorted like `items`; empty until
    /// loaded. A folder is only ever expanded while its parent is (collapsing one collapses its subfolders).
    private(set) var expanded: [URL: [FileItem]] = [:] {
        didSet { calculateFolderSizes() }
    }

    /// `items` and every expanded folder's children, in the list's row order.
    var allItems: [FileItem] { Self.flattened(items, expanded: expanded) }

    /// Combined logical size of the selected files (folders and packages don't count); nil when none is selected.
    var selectedFilesSize: Int64? {
        guard !selection.isEmpty else { return nil }
        let matcher = FileItemMatcher(selection)
        return allItems.lazy.filter(matcher.contains).compactMap(\.size).reduce(nil) { ($0 ?? 0) + Int64($1) }
    }

    /// Calculate All Sizes (a setting): fills `folderSizes` for the listed folders and packages.
    var calculatesFolderSizes = false {
        didSet {
            guard calculatesFolderSizes != oldValue else { return }
            if calculatesFolderSizes {
                calculateFolderSizes()
            } else {
                stopCalculatingFolderSizes()
                folderSizes = [:]
            }
        }
    }
    /// Logical size of everything inside each listed folder (expanded folders' children included) calculated
    /// so far. Keyed by the listed item, so a folder whose entry changed (its direct contents did) is
    /// calculated again; changes deeper inside show after `refresh()`.
    private(set) var folderSizes: [FileItem: Int64] = [:]
    /// Calculates the queued folders one by one (in parallel they'd compete for the disk), then ends.
    /// Exposed so tests can await it.
    @ObservationIgnored private(set) var sizeTask: Task<Void, Never>?
    /// Listed folders without a size, as a stack (the first row last), and the one being measured.
    @ObservationIgnored private var unsizedFolders: [FileItem] = []
    @ObservationIgnored private var measuredFolder: FileItem?
    @ObservationIgnored private var listedFolders: Set<FileItem> = []

    /// The in-flight (or last finished) load. Exposed so tests and callers can await it.
    @ObservationIgnored private(set) var loadTask: Task<Void, Never>?
    /// The in-flight (or last finished) re-sort after `sort` changed. Exposed so tests and callers can await it.
    @ObservationIgnored private(set) var sortTask: Task<Void, Never>?
    /// Bumped whenever `items` is replaced by a load, search, navigation or swap, so an in-flight `sortTask`
    /// won't overwrite a fresher listing with its stale snapshot.
    @ObservationIgnored private var itemsVersion: UInt64 = 0
    /// Per-folder version bumped whenever `expanded[folder]` is created or loaded, so an in-flight `sortTask`
    /// won't overwrite a fresher child listing or revive a collapsed folder.
    @ObservationIgnored private var expandedVersions: [URL: UInt64] = [:]
    @ObservationIgnored private var nextExpandedVersion: UInt64 = 0
    @ObservationIgnored private let loader: DirectoryLoader
    /// Watches the current folder; replaced on every navigation, stops when the pane is deallocated.
    @ObservationIgnored private var watcher: DirectoryWatcher?
    /// The live query behind a tag location; nil for folders.
    @ObservationIgnored private var tagQuery: SpotlightQuery?
    /// In-flight loads of expanded folders' children; each removes itself when it lands.
    @ObservationIgnored private var childLoads: [URL: Task<Void, Never>] = [:]
    /// Live reloads (FSEvents) wait for the folder's in-flight listing instead of cancelling it: a cancelled
    /// listing still runs to its end, so a burst of changes in a big folder would pile up listings. The
    /// folder (nil: the current one) is then listed once more when the listing lands.
    @ObservationIgnored private var isListingFolder = false
    @ObservationIgnored private var pendingLiveReloads: Set<URL?> = []
    @ObservationIgnored private var isBrowsing: Bool
    @ObservationIgnored private var pendingOperationSelection: Set<String>?
    /// Set by `show` (and the initial load) until the listing lands: the pending selection (Back/Forward,
    /// relaunch) may hold items inside folders that were expanded then, and selects those folders instead.
    @ObservationIgnored private var selectsCollapsedAncestors = true
    /// Set while `swapContents` trades settings: their didSets' re-sort, reload and collapse are left to its `show`.
    @ObservationIgnored private var isSwapping = false

    init(
        location: PaneLocation,
        backStack: [PaneLocation] = [],
        forwardStack: [PaneLocation] = [],
        sort: FileSortDescriptor = FileSortDescriptor(),
        showHidden: Bool = false,
        viewMode: PaneViewMode = .list,
        extras: Set<FileItem.Extra> = [],
        loader: DirectoryLoader = DirectoryLoader(),
        isBrowsing: Bool = true
    ) {
        self.location = location
        self.back = backStack.map { HistoryEntry(location: $0) }
        self.forward = forwardStack.map { HistoryEntry(location: $0) }
        self.sort = sort
        self.showHidden = showHidden
        self.viewMode = viewMode
        self.extras = extras
        self.loader = loader
        self.isBrowsing = isBrowsing
        watchCurrentFolder()
        reload()
    }

    convenience init(url: URL) {
        self.init(location: .folder(url))
    }

    /// Restores a saved pane. Validate the snapshot first (`SessionRestore.validated`).
    convenience init(
        snapshot: PaneSnapshot, extras: Set<FileItem.Extra> = [], loader: DirectoryLoader = DirectoryLoader(),
        isBrowsing: Bool = true
    ) {
        self.init(
            location: snapshot.location, backStack: snapshot.backStack, forwardStack: snapshot.forwardStack,
            sort: snapshot.sort, showHidden: snapshot.showHidden, viewMode: snapshot.viewMode, extras: extras, loader: loader,
            isBrowsing: isBrowsing
        )
        // Set before the initial load lands; the load intersects it with the listed items.
        selection = snapshot.selection
    }

    var snapshot: PaneSnapshot {
        PaneSnapshot(
            location: location, backStack: backStack, forwardStack: forwardStack,
            sort: sort, showHidden: showHidden, selection: selection, viewMode: viewMode
        )
    }

    /// The folder shown; nil in a virtual folder (tag, search results), which nothing can be created, pasted or dropped into.
    var currentURL: URL? { location.folderURL }

    /// Showing a Trash folder: nothing is created or pasted there, drops move items to the Trash, and
    /// Move to Trash becomes Put Back.
    var isTrash: Bool { currentURL.map { Trash.isTrash($0) } ?? false }

    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }
    var canGoUp: Bool { currentURL.map { $0.path != "/" } ?? false }

    /// Opens `location`, pushing the current one onto the back stack and clearing forward history.
    /// Navigating to the current location just reloads it. Going to an ancestor of the current folder
    /// selects the child on the way back down (callers may assign `selection` afterwards to override it).
    func navigate(to location: PaneLocation) {
        guard !location.isSame(as: self.location) else { return reload() }
        var preselect: Set<URL> = []
        if let ancestor = location.folderURL, let current = currentURL, let child = Self.child(of: ancestor, toward: current) {
            preselect = [child]
        }
        back.append(HistoryEntry(location: self.location, selection: selection))
        forward.removeAll()
        show(location, selecting: preselect)
    }

    func navigate(to url: URL) {
        navigate(to: .folder(url))
    }

    func goBack() {
        guard let previous = back.popLast() else { return }
        forward.append(HistoryEntry(location: location, selection: selection))
        show(previous.location, selecting: previous.selection)
    }

    func goForward() {
        guard let next = forward.popLast() else { return }
        back.append(HistoryEntry(location: location, selection: selection))
        show(next.location, selecting: next.selection)
    }

    /// Swap Panes: trades location, history (with its saved selections), selection, sort, hidden-files setting
    /// and view mode with `other`. Each pane shows the other's listing (and folder sizes) until its own reload
    /// lands; expanded folders and the filter reset, as on navigation.
    func swapContents(with other: PaneState) {
        guard other !== self else { return }
        // Captured first: `show` restores them (items inside expanded folders select their top-level folder).
        let (location, selection) = (self.location, self.selection)
        let (otherLocation, otherSelection) = (other.location, other.selection)
        isSwapping = true
        other.isSwapping = true
        defer {
            isSwapping = false
            other.isSwapping = false
        }
        swap(&back, &other.back)
        swap(&forward, &other.forward)
        for pane in [self, other] {
            releaseInBackground(pane.lastUpdate)
            pane.lastUpdate = nil
        }
        swap(&folderSizes, &other.folderSizes) // before `items`, whose didSet drops the sizes of unlisted folders
        swap(&items, &other.items)
        swap(&loadError, &other.loadError)
        swap(&sort, &other.sort)
        swap(&viewMode, &other.viewMode)
        swap(&showHidden, &other.showHidden)
        show(otherLocation, selecting: otherSelection)
        other.show(location, selecting: selection)
        // `show` stopped the sizing, and the reload won't restart it: it lands the listing already shown.
        calculateFolderSizes()
        other.calculateFolderSizes()
    }

    /// Navigates to the parent folder (a normal history entry, like Finder's ⌘↑). No-op at `/`.
    func goUp() {
        guard canGoUp, let currentURL else { return }
        navigate(to: currentURL.deletingLastPathComponent())
    }

    /// Toolbar search: shows the items under the current folder whose name contains `query`, as a
    /// virtual folder. Starting a search from a folder is a history entry; changing the query while
    /// searching replaces it in place (same root), and an empty query returns to the root folder.
    /// Ignored in a tag view (nothing to search under).
    func search(_ query: String) {
        switch location {
        case .folder(let url):
            if !query.isEmpty { navigate(to: .search(query: query, root: url)) }
        case .search(let current, let root) where query != current:
            guard query.isEmpty else { return show(.search(query: query, root: root)) }
            if back.last?.location.isSame(as: .folder(root)) == true { goBack() } else { show(.folder(root)) }
        case .search, .tag:
            break
        }
    }

    /// Search results are capped (a one-letter query in a big tree would list everything).
    nonisolated static let searchResultLimit = 10_000

    /// Re-lists the current folder (and its expanded subfolders), restarts a tag's query or re-runs a search.
    func reload(walkUpIfMissing: Bool = false) {
        guard isBrowsing else { return }
        switch location {
        case .folder(let url):
            load(url, walkUpIfMissing: walkUpIfMissing)
            for folder in expanded.keys { loadChildren(of: folder) }
        case .tag(let name):
            loadTask?.cancel()
            loadError = nil
            tagQuery = SpotlightQuery(predicate: SpotlightQuery.files(taggedWith: name)) { [weak self] query in
                self?.showResults(SpotlightQuery.fileURLs(of: query))
            }
        case .search(let query, let root): runSearch(query, in: root)
        }
    }

    /// ⌘R: re-lists like `reload`, and calculates folder sizes anew.
    func refresh() {
        stopCalculatingFolderSizes()
        folderSizes = [:]
        calculateFolderSizes()
        reload()
    }

    /// FSEvents doesn't report changes other computers make on a network volume: the window calls this when
    /// it becomes key, and a folder on one is listed again (with its expanded subfolders), like a live update.
    func reloadIfOnNetworkVolume() {
        guard isBrowsing, let url = currentURL else { return }
        Task {
            guard await Self.isOnNetworkVolume(url), currentURL == url else { return }
            reload(walkUpIfMissing: true)
        }
    }

    @concurrent
    nonisolated private static func isOnNetworkVolume(_ url: URL) async -> Bool {
        (try? url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == false
    }

    /// A background tab keeps its model and listing, but stops live I/O until it is selected again.
    func setBrowsing(_ enabled: Bool) {
        guard isBrowsing != enabled else { return }
        isBrowsing = enabled
        if enabled {
            calculateFolderSizes()
            watchCurrentFolder()
            for folder in expanded.keys { watcher?.watch(folder) }
            reload(walkUpIfMissing: true)
            if pendingOperationSelection != nil {
                Task { [weak self] in await self?.waitForLoads() }
            }
        } else {
            loadTask?.cancel()
            loadTask = nil
            sortTask?.cancel()
            sortTask = nil
            isListingFolder = false
            pendingLiveReloads = []
            for load in childLoads.values { load.cancel() }
            childLoads.removeAll()
            watcher = nil
            tagQuery = nil
            isSearching = false
            stopCalculatingFolderSizes()
        }
    }

    /// Selects filesystem operation results after a fresh listing, waiting until the tab is visible if needed.
    func selectOperationResults(_ urls: [URL]) async {
        // Compare paths: listed folder URLs carry a trailing slash, the engine's don't.
        pendingOperationSelection = Set(urls.map(\.standardizedFileURL.path))
        guard isBrowsing else { return }
        reload()
        await waitForLoads()
    }

    /// Re-sorts the currently listed `items` and `expanded` children off the main actor, cancelling any
    /// previous in-flight re-sort.
    private func resortInBackground() {
        sortTask?.cancel()
        sortTask = nil
        releaseInBackground(lastUpdate)
        lastUpdate = nil
        guard !items.isEmpty || !expanded.isEmpty else { return }
        let targetSort = sort
        let snapshotItems = items
        let snapshotExpanded = expanded
        let startItemsVersion = itemsVersion
        let startExpandedVersions = expanded.keys.reduce(into: [URL: UInt64](minimumCapacity: expanded.count)) {
            $0[$1] = expandedVersions[$1] ?? 0
        }
        sortTask = Task { [weak self] in
            defer {
                releaseInBackground(snapshotItems)
                releaseInBackground(snapshotExpanded)
            }
            let sorted = await Self.sortedListing(snapshotItems, expanded: snapshotExpanded, by: targetSort)
            guard let self, !Task.isCancelled, self.sort == targetSort, let sorted else {
                releaseInBackground(sorted)
                return
            }
            sortTask = nil
            if itemsVersion == startItemsVersion {
                let old = items
                releaseInBackground(lastUpdate)
                lastUpdate = nil
                items = sorted.items
                releaseInBackground(old)
            } else {
                releaseInBackground(sorted.items)
            }
            if !sorted.expanded.isEmpty, !expanded.isEmpty {
                var updated = expanded
                var changed = false
                for (folder, children) in sorted.expanded {
                    if updated[folder] != nil, (expandedVersions[folder] ?? 0) == startExpandedVersions[folder] {
                        updated[folder] = children
                        changed = true
                    }
                }
                if changed {
                    let oldExpanded = expanded
                    expanded = updated
                    releaseInBackground(oldExpanded)
                } else {
                    releaseInBackground(sorted.expanded)
                }
            } else {
                releaseInBackground(sorted.expanded)
            }
        }
    }

    @concurrent
    nonisolated private static func sortedListing(
        _ items: [FileItem], expanded: [URL: [FileItem]], by sort: FileSortDescriptor
    ) async -> (items: [FileItem], expanded: [URL: [FileItem]])? {
        guard !Task.isCancelled else { return nil }
        let sortedItems = sort.sorted(items)
        guard !Task.isCancelled else { return nil }
        var sortedExpanded: [URL: [FileItem]] = [:]
        if !expanded.isEmpty {
            sortedExpanded.reserveCapacity(expanded.count)
            for (url, children) in expanded {
                guard !Task.isCancelled else { return nil }
                sortedExpanded[url] = sort.sorted(children)
            }
        }
        guard !Task.isCancelled else { return nil }
        return (sortedItems, sortedExpanded)
    }

    @concurrent
    nonisolated private static func combineSearchBatch(
        _ batch: [FileItem], with existing: [FileItem], existingSortedBy existingSort: FileSortDescriptor?,
        sort: FileSortDescriptor
    ) async -> [FileItem] {
        guard !Task.isCancelled else { return [] }
        if existingSort == sort {
            return sort.merging(batch, into: existing)
        }
        var all: [FileItem] = []
        all.reserveCapacity(existing.count + batch.count)
        all.append(contentsOf: existing)
        all.append(contentsOf: batch)
        return sort.sorted(all)
    }

    /// Walks `root` for `query`, starting from an empty list and merging sorted batches off the main actor as they arrive.
    private func runSearch(_ query: String, in root: URL) {
        loadTask?.cancel()
        sortTask?.cancel()
        sortTask = nil
        let old = items
        itemsVersion &+= 1
        items = []
        releaseInBackground(old)
        loadError = nil
        isSearching = true
        let includeHidden = showHidden, extras = extras, loader = loader
        loadTask = Task { [weak self] in
            var accumulated: [FileItem] = []
            var accumulatedSort: FileSortDescriptor?
            defer { releaseInBackground(accumulated) }
            do {
                for try await batch in loader.search(
                    query, in: root, includeHidden: includeHidden, extras: extras, limit: Self.searchResultLimit
                ) {
                    guard !Task.isCancelled, var targetSort = self?.sort else { return }
                    var merged = await Self.combineSearchBatch(
                        batch, with: accumulated, existingSortedBy: accumulatedSort, sort: targetSort
                    )
                    while !Task.isCancelled, let currentSort = self?.sort, currentSort != targetSort {
                        targetSort = currentSort
                        merged = await targetSort.sortedInBackground(merged)
                    }
                    guard let self, !Task.isCancelled else {
                        releaseInBackground(merged)
                        return
                    }
                    // `merged` includes all batches so far in `self.sort`'s order, superseding any sort-change task.
                    sortTask?.cancel()
                    sortTask = nil
                    let previousAccumulated = accumulated
                    let previousItems = items
                    accumulated = merged
                    accumulatedSort = targetSort
                    itemsVersion &+= 1
                    items = merged
                    releaseInBackground((previousAccumulated, previousItems))
                }
            } catch let error as DirectoryLoadError {
                if !Task.isCancelled { self?.loadError = error }
            } catch {
                return // cancelled: a newer load owns the pane
            }
            guard let self, !Task.isCancelled else { return }
            isSearching = false
            trimSelection()
        }
    }

    /// Lists the folder. `walkUpIfMissing` (used for live updates) moves the pane to the nearest existing
    /// ancestor, without a history entry, if the folder no longer exists.
    private func load(_ url: URL, walkUpIfMissing: Bool) {
        loadTask?.cancel()
        isListingFolder = true
        pendingLiveReloads.remove(nil)
        let includeHidden = showHidden, extras = extras, loader = loader, initialSort = sort
        // Re-listing the shown folder (not navigating to it): compared off the main actor with what it replaces.
        let base = selectsCollapsedAncestors ? nil : items
        loadTask = Task { [weak self] in
            defer { releaseInBackground(base) }
            let result: Result<Listing, DirectoryLoadError>
            var usedSort = initialSort
            do {
                let loaded = try await loader.load(url, includeHidden: includeHidden, extras: extras)
                var listing = await Listing.make(loaded, sortedBy: usedSort, comparedWith: base)
                while !Task.isCancelled, let currentSort = self?.sort, currentSort != usedSort {
                    usedSort = currentSort
                    listing = await Listing.make(listing.items, sortedBy: usedSort, comparedWith: nil)
                }
                result = .success(listing)
            } catch let error as DirectoryLoadError {
                result = .failure(error)
            } catch {
                return // cancelled: a newer load owns the pane
            }
            guard !Task.isCancelled, let self else {
                if case .success(let listing) = result { releaseInBackground(listing) }
                return
            }
            isListingFolder = false
            defer { if pendingLiveReloads.contains(nil) { load(url, walkUpIfMissing: true) } }
            switch result {
            case .success(let listing):
                apply(listing.items, comparedWith: listing.base, rows: listing.rows)
            case .failure(let error) where walkUpIfMissing && (error == .notFound || error == .notADirectory):
                show(.folder(Self.nearestExistingFolder(to: url) { path in
                    var isDirectory: ObjCBool = false
                    return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
                }))
            case .failure(let error):
                let old = items
                itemsVersion &+= 1
                items = []
                releaseInBackground(old)
                loadError = error
                collapseAll()
                trimSelection()
            }
        }
    }

    /// Reads a tag query's result files (off the main actor) and shows them.
    private func showResults(_ urls: [URL]) {
        guard isBrowsing else { return }
        loadTask?.cancel()
        let extras = extras, loader = loader, initialSort = sort
        loadTask = Task { [weak self] in
            guard let loaded = try? await loader.items(at: urls, extras: extras) else { return } // cancelled
            var usedSort = initialSort
            var sorted = await usedSort.sortedInBackground(loaded)
            while !Task.isCancelled, let currentSort = self?.sort, currentSort != usedSort {
                usedSort = currentSort
                sorted = await usedSort.sortedInBackground(sorted)
            }
            guard !Task.isCancelled, let self else {
                releaseInBackground(sorted)
                return
            }
            apply(sorted)
        }
    }

    /// A folder listing sorted off the main actor and, for a live reload, compared there with `base`, the
    /// items it replaces: comparing 50k items takes tens of milliseconds.
    private struct Listing: Sendable {
        var items: [FileItem]
        var base: [FileItem]?
        /// `base` → `items`; nil when rows were reordered (or there's no base).
        var rows: ListUpdate?

        @concurrent static func make(_ loaded: [FileItem], sortedBy sort: FileSortDescriptor, comparedWith base: [FileItem]?) async -> Listing {
            let items = sort.sorted(loaded)
            return Listing(items: items, base: base, rows: base.flatMap { ListUpdate(from: $0, to: items) })
        }
    }

    /// Installs `sorted` (already sorted by the current `sort`).
    /// `rows`: how it differs from `base` (see `Listing`), used while `items` is still `base`.
    private func apply(_ sorted: [FileItem], comparedWith base: [FileItem]? = nil, rows: ListUpdate? = nil) {
        let old = items
        itemsVersion &+= 1
        if expanded.isEmpty {
            sortTask?.cancel()
            sortTask = nil
        }
        // Skip unchanged listings so live updates don't trigger needless table reloads.
        let isCompared = base.map { $0 == old } == true
        if isCompared ? rows?.isEmpty != true : sorted != old {
            releaseInBackground(lastUpdate)
            lastUpdate = isCompared ? rows.map { (old, sorted, $0) } : nil
            items = sorted
        } else {
            releaseInBackground(sorted) // the unchanged new listing: as costly to free as the old one
        }
        loadError = nil
        collapseRemoved(from: old, keeping: sorted)
        releaseInBackground(old)
        if selectsCollapsedAncestors, currentURL != nil {
            let revealed = Self.listedAncestors(of: selection, in: sorted)
            if revealed != selection { selection = revealed }
        }
        selectsCollapsedAncestors = false
        trimSelection()
    }

    /// Drops selections that no longer exist (e.g. after reload or a collapse). Assigns only on change, so live
    /// reloads don't notify observers (session saving) for nothing.
    private func trimSelection() {
        var kept = Self.listedURLs(for: selection, in: items, folder: currentURL)
        if !expanded.isEmpty, kept.count < selection.count {
            let matcher = FileItemMatcher(selection)
            kept.formUnion(expanded.values.joined().lazy.filter(matcher.contains).map(\.url))
        }
        if kept != selection { selection = kept }
    }

    // MARK: Expanded folders (list outline)

    /// Expands the listed folder `folder` (at any depth), loading its children off the main actor.
    /// `recursively` also expands every folder below it as their children arrive (and re-lists an
    /// already expanded one to do so). Folders only, never in virtual folders.
    func expand(_ folder: URL, recursively: Bool = false) {
        guard currentURL != nil else { return }
        let isNew = expanded[folder] == nil
        if isNew {
            nextExpandedVersion &+= 1
            expandedVersions[folder] = nextExpandedVersion
            expanded[folder] = []
            watcher?.watch(folder)
        }
        if isNew || recursively { loadChildren(of: folder, expandingAll: recursively) }
    }

    /// Collapses `folder` and every expanded folder inside it; their selected items are deselected.
    func collapse(_ folder: URL) {
        let prefix = folder.path + "/"
        let gone = Set(expanded.keys.filter { $0 == folder || $0.path.hasPrefix(prefix) })
        guard !gone.isEmpty else { return }
        for url in gone {
            childLoads.removeValue(forKey: url)?.cancel()
            expandedVersions.removeValue(forKey: url)
            watcher?.unwatch(url)
        }
        expanded = expanded.filter { !gone.contains($0.key) }
        trimSelection()
    }

    /// Waits until the listing, any in-flight sort, and every expanded folder's children have landed
    /// (recursive expansions included).
    func waitForLoads() async {
        var awaitedLoad: Task<Void, Never>?
        var awaitedSort: Task<Void, Never>?
        repeat {
            awaitedLoad = loadTask
            awaitedSort = sortTask
            await awaitedLoad?.value
            await awaitedSort?.value
            while let load = childLoads.values.first { await load.value }
        } while awaitedLoad != loadTask || awaitedSort != sortTask
        guard isBrowsing, let paths = pendingOperationSelection else { return }
        pendingOperationSelection = nil
        selection = Set(allItems.lazy.map(\.url).filter { paths.contains($0.standardizedFileURL.path) })
    }

    /// Lists `folder`'s children (it must be expanded). A folder that's gone collapses; one that can't
    /// be read shows no children.
    private func loadChildren(of folder: URL, expandingAll: Bool = false) {
        guard isBrowsing else { return }
        childLoads[folder]?.cancel()
        pendingLiveReloads.remove(folder)
        let includeHidden = showHidden, extras = extras, loader = loader, initialSort = sort
        childLoads[folder] = Task { [weak self] in
            var usedSort = initialSort
            let loaded: [FileItem]?
            do {
                let raw = try await loader.load(folder, includeHidden: includeHidden, extras: extras)
                var sorted = await usedSort.sortedInBackground(raw)
                while !Task.isCancelled, let currentSort = self?.sort, currentSort != usedSort {
                    usedSort = currentSort
                    sorted = await usedSort.sortedInBackground(sorted)
                }
                loaded = sorted
            } catch DirectoryLoadError.notFound, DirectoryLoadError.notADirectory {
                loaded = nil
            } catch is DirectoryLoadError {
                loaded = []
            } catch {
                return // cancelled: collapsed, or a newer load of this folder owns it
            }
            guard let self, !Task.isCancelled else {
                releaseInBackground(loaded)
                return
            }
            childLoads[folder] = nil
            guard let loaded, let old = expanded[folder] else {
                releaseInBackground(loaded)
                return collapse(folder)
            }
            defer { if pendingLiveReloads.contains(folder) { loadChildren(of: folder) } }
            nextExpandedVersion &+= 1
            expandedVersions[folder] = nextExpandedVersion
            if loaded != old {
                expanded[folder] = loaded
                releaseInBackground(old)
            } else {
                releaseInBackground(loaded)
            }
            collapseRemoved(from: old, keeping: loaded)
            trimSelection()
            if expandingAll {
                for child in loaded where child.isFolder { expand(child.url, recursively: true) }
            }
        }
    }

    /// After a listing changed from `old` to `new`: collapses expanded folders that are no longer listed.
    private func collapseRemoved(from old: [FileItem], keeping new: [FileItem]) {
        guard !expanded.isEmpty, old != new else { return }
        let listed = Set(new.lazy.map(\.url))
        for item in old where expanded[item.url] != nil && !listed.contains(item.url) { collapse(item.url) }
    }

    // MARK: Folder sizes

    /// Queues the listed folders without a size (in row order) and starts measuring them unless that's
    /// running; drops the sizes of folders no longer listed.
    private func calculateFolderSizes() {
        guard calculatesFolderSizes, isBrowsing else { return }
        let folders = allItems.filter(\.isDirectory)
        listedFolders = Set(folders)
        if folderSizes.keys.contains(where: { !listedFolders.contains($0) }) {
            folderSizes = folderSizes.filter { listedFolders.contains($0.key) }
        }
        unsizedFolders = folders.reversed().filter { folderSizes[$0] == nil && $0 != measuredFolder }
        guard sizeTask == nil, !unsizedFolders.isEmpty else { return }
        sizeTask = Task { [weak self] in
            // A task stopped before it first ran must leave the queue to the one that replaced it.
            while !Task.isCancelled, let folder = self?.unsizedFolders.popLast() {
                self?.measuredFolder = folder
                let size = try? await FileInfo.folderSize(of: folder.url)
                guard let self, !Task.isCancelled else { return } // stopped: a newer task may be running
                measuredFolder = nil
                if let size, listedFolders.contains(folder) { folderSizes[folder] = size.bytes }
            }
            self?.sizeTask = nil
        }
    }

    /// Cancels the measuring and empties the queue; sizes calculated so far stay.
    private func stopCalculatingFolderSizes() {
        sizeTask?.cancel()
        sizeTask = nil
        unsizedFolders = []
        measuredFolder = nil
    }

    private func collapseAll() {
        for load in childLoads.values { load.cancel() }
        childLoads = [:]
        expandedVersions.removeAll()
        guard !expanded.isEmpty else { return }
        for folder in expanded.keys { watcher?.unwatch(folder) }
        expanded = [:]
    }

    /// Shows `location` with `selection` pending: it's set now and trimmed to the listing when the load lands.
    private func show(_ location: PaneLocation, selecting selection: Set<URL> = []) {
        self.location = location
        sortTask?.cancel()
        sortTask = nil
        itemsVersion &+= 1
        releaseInBackground(lastUpdate)
        lastUpdate = nil
        isListingFolder = false
        pendingLiveReloads = []
        self.selection = selection
        pendingOperationSelection = nil
        selectsCollapsedAncestors = true
        filter = ""
        tagQuery = nil
        isSearching = false
        collapseAll()
        stopCalculatingFolderSizes() // after collapsing, which queues the old listing's folders
        watchCurrentFolder()
        reload()
    }

    /// One stream for the folder and its expanded subfolders: each reloads on its own changes.
    private func watchCurrentFolder() {
        guard isBrowsing else { return }
        watcher = currentURL.map { url in
            DirectoryWatcher(url: url) { [weak self] changed in
                guard let self, isBrowsing, currentURL == url else { return }
                if changed.contains(url) {
                    if isListingFolder { pendingLiveReloads.insert(nil) } else { load(url, walkUpIfMissing: true) }
                }
                for folder in changed where expanded[folder] != nil {
                    if childLoads[folder] != nil { pendingLiveReloads.insert(folder) } else { loadChildren(of: folder) }
                }
            }
        }
    }

    /// `roots`, each followed by its children when it's expanded (recursively): the list's rows in order.
    nonisolated static func flattened(_ roots: [FileItem], expanded: [URL: [FileItem]]) -> [FileItem] {
        guard !expanded.isEmpty else { return roots }
        var rows: [FileItem] = []
        func append(_ items: [FileItem]) {
            for item in items {
                rows.append(item)
                if let children = expanded[item.url] { append(children) }
            }
        }
        append(roots)
        return rows
    }

    /// The row to select once `removed` (trashed or deleted items) leave the list, so the user can carry on
    /// from there: the first remaining row below the last removed one, else the last remaining row above it.
    func rowAfterRemoving(_ removed: [URL]) -> URL? {
        Self.rowAfterRemoving(removed, from: Self.flattened(visibleItems, expanded: expanded))
    }

    /// `rowAfterRemoving` on explicit `rows`. A removed folder takes its expanded children with it.
    nonisolated static func rowAfterRemoving(_ removed: [URL], from rows: [FileItem]) -> URL? {
        let paths = removed.map(\.standardizedFileURL.path)
        func isRemoved(_ item: FileItem) -> Bool {
            let path = item.url.standardizedFileURL.path
            return paths.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
        guard let last = rows.lastIndex(where: isRemoved) else { return nil }
        return (rows[(last + 1)...].first { !isRemoved($0) } ?? rows[..<last].last { !isRemoved($0) })?.url
    }

    /// `items` whose name matches `filter`; all of them for an empty filter. Plain text matches name
    /// substrings case- and diacritic-insensitively. Text starting with "/" (never part of a file name)
    /// is a case-insensitive regular expression, closing "/" optional (`/^img_\d+\.jpe?g$/`); an invalid
    /// one matches nothing.
    nonisolated static func filtered(_ items: [FileItem], by filter: String) -> [FileItem] {
        guard !filter.isEmpty else { return items }
        guard filter.hasPrefix("/") else { return items.filter { $0.name.localizedStandardContains(filter) } }
        guard let regex = filterRegex(filter) else { return [] }
        return items.filter { $0.name.contains(regex) }
    }

    /// The case-insensitive regex of a "/…" filter; nil for plain text or an invalid pattern.
    nonisolated static func filterRegex(_ filter: String) -> Regex<AnyRegexOutput>? {
        guard filter.hasPrefix("/") else { return nil }
        var pattern = filter.dropFirst()
        if pattern.hasSuffix("/") { pattern = pattern.dropLast() }
        return try? Regex(String(pattern)).ignoresCase()
    }

    /// A "/…" filter whose pattern doesn't compile (the field shows it in red).
    nonisolated static func isInvalidFilter(_ filter: String) -> Bool {
        filter.hasPrefix("/") && filterRegex(filter) == nil
    }

    /// The listed URLs `selection` refers to: exact matches, plus entries directly inside `folder` (as the pane
    /// spells it) matched by name, since a listing reports its folder's real path (`/tmp/x` lists as
    /// `/private/tmp/x/`) and the go-up child is built from the path the pane came from.
    nonisolated static func listedURLs(for selection: Set<URL>, in items: [FileItem], folder: URL?) -> Set<URL> {
        guard !selection.isEmpty else { return [] }
        let matcher = FileItemMatcher(selection)
        var kept = Set(items.indices.lazy.filter { matcher.contains(items[$0]) }.map { items[$0].url })
        let folderPath = folder?.standardizedFileURL.path
        let byName = Set(selection.subtracting(kept).lazy
            .filter { $0.deletingLastPathComponent().standardizedFileURL.path == folderPath }
            .map(\.lastPathComponent))
        if !byName.isEmpty { kept.formUnion(items.lazy.filter { byName.contains($0.name) }.map(\.url)) }
        return kept
    }

    /// `selection` with each entry that isn't in `items` but lies below one of them replaced by that item:
    /// a folder shows collapsed, so a selection made inside an expanded folder selects the folder.
    nonisolated static func listedAncestors(of selection: Set<URL>, in items: [FileItem]) -> Set<URL> {
        let matcher = FileItemMatcher(selection)
        let unlisted = selection.subtracting(items.indices.lazy.filter { matcher.contains(items[$0]) }.map { items[$0].url })
        guard !unlisted.isEmpty else { return selection }
        let byPath = Dictionary(items.lazy.map { ($0.url.standardizedFileURL.path, $0.url) }, uniquingKeysWith: { first, _ in first })
        return selection.subtracting(unlisted).union(unlisted.lazy.map { url in
            var path = url.standardizedFileURL.path
            while path != "/", !path.isEmpty {
                path = (path as NSString).deletingLastPathComponent
                if let ancestor = byPath[path] { return ancestor }
            }
            return url
        })
    }

    /// The child of `ancestor` on the path down to `folder` (`/a`, `/a/b/c` → `/a/b/`); nil unless `ancestor`
    /// is a strict ancestor of `folder`.
    nonisolated static func child(of ancestor: URL, toward folder: URL) -> URL? {
        let ancestorPath = ancestor.standardizedFileURL.pathComponents, path = folder.standardizedFileURL.pathComponents
        guard path.count > ancestorPath.count, path.starts(with: ancestorPath) else { return nil }
        return ancestor.appending(path: path[ancestorPath.count], directoryHint: .isDirectory)
    }

    /// The closest ancestor of `url` (excluding `url` itself) for which `isFolder(path)` holds;
    /// `/` if none does. Covers deleted folders and paths on ejected volumes.
    nonisolated static func nearestExistingFolder(to url: URL, isFolder: (String) -> Bool) -> URL {
        var candidate = url.standardizedFileURL
        while candidate.path != "/" {
            candidate = candidate.deletingLastPathComponent()
            if isFolder(candidate.path) { return candidate }
        }
        return candidate
    }
}

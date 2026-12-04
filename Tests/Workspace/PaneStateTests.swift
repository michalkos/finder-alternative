import Foundation
import Testing
@testable import Pairpane

@MainActor
struct PaneStateTests {
    let dir: TempDirectory
    let a: URL, b: URL, c: URL

    init() throws {
        dir = try TempDirectory()
        a = try dir.folder("a")
        b = try dir.folder("b")
        c = try dir.folder("c")
        try dir.file("a/one.txt")
    }

    private func paths(_ locations: [PaneLocation]) -> [String?] { locations.map(\.folderURL?.path) }
    private func paths(_ urls: [URL]) -> [String?] { urls.map(\.path) }

    @Test func navigateBackAndForward() {
        let pane = PaneState(url: a)
        pane.navigate(to: b)
        pane.navigate(to: c)
        #expect(paths(pane.backStack) == paths([a, b]))

        pane.goBack()
        pane.goBack()
        #expect(pane.currentURL?.path == a.path)
        #expect(paths(pane.forwardStack) == paths([c, b]))

        pane.goForward()
        #expect(pane.currentURL?.path == b.path)
        #expect(paths(pane.backStack) == paths([a]))
        #expect(paths(pane.forwardStack) == paths([c]))
    }

    @Test func newNavigationClearsForwardStack() {
        let pane = PaneState(url: a)
        pane.navigate(to: b)
        pane.goBack()
        #expect(pane.canGoForward)

        pane.navigate(to: c)
        #expect(pane.forwardStack.isEmpty)
        #expect(paths(pane.backStack) == paths([a]))
    }

    @Test func backForwardUpAreNoOpsAtEnds() {
        let pane = PaneState(url: URL(filePath: "/"))
        pane.goBack()
        pane.goForward()
        pane.goUp()
        #expect(pane.currentURL?.path == "/")
        #expect(pane.backStack.isEmpty && pane.forwardStack.isEmpty)
    }

    @Test func navigatingToCurrentFolderAddsNoHistory() {
        let pane = PaneState(url: a)
        pane.navigate(to: URL(filePath: a.path)) // same folder, no trailing slash
        #expect(pane.backStack.isEmpty)
    }

    @Test func goUpNavigatesToParentAsHistoryEntry() {
        let pane = PaneState(url: a)
        pane.goUp()
        #expect(pane.currentURL?.path == dir.url.path)
        #expect(paths(pane.backStack) == paths([a]))
    }

    /// The temp dir is listed under `/private/var` while the pane spells it `/var`; the child must still match.
    @Test func goingUpSelectsTheFolderYouCameFrom() async throws {
        let deep = try dir.folder("a/x/y")
        let pane = PaneState(url: deep)
        pane.goUp()
        await pane.loadTask?.value
        #expect(pane.selection.map(\.lastPathComponent) == ["y"])
        #expect(pane.selection.isSubset(of: pane.items.map(\.url)))

        pane.navigate(to: dir.url) // breadcrumb click on an ancestor
        await pane.loadTask?.value
        #expect(pane.selection.map(\.lastPathComponent) == ["a"])

        pane.navigate(to: b) // not an ancestor
        await pane.loadTask?.value
        #expect(pane.selection.isEmpty)
    }

    @Test func backAndForwardRestoreTheSelectionLeftBehind() async throws {
        try dir.file("b/two.txt")
        let pane = PaneState(url: a)
        await pane.loadTask?.value
        pane.selection = Set(pane.items.map(\.url))
        pane.navigate(to: b)
        await pane.loadTask?.value
        #expect(pane.selection.isEmpty)
        pane.selection = Set(pane.items.map(\.url))

        pane.goBack()
        await pane.loadTask?.value
        #expect(pane.selection.map(\.lastPathComponent) == ["one.txt"])

        pane.goForward()
        await pane.loadTask?.value
        #expect(pane.selection.map(\.lastPathComponent) == ["two.txt"])
    }

    @Test func restoredSelectionDropsItemsThatAreGone() async throws {
        let pane = PaneState(url: a)
        await pane.loadTask?.value
        pane.selection = Set(pane.items.map(\.url))
        pane.navigate(to: b)
        try FileManager.default.removeItem(at: dir.url.appending(path: "a/one.txt"))

        pane.goBack()
        await pane.loadTask?.value
        #expect(pane.selection.isEmpty)
    }

    @Test func restoredSelectionKeepsItemsThatRemain() async throws {
        try dir.file("a/keep.txt")
        let pane = PaneState(url: a)
        await pane.loadTask?.value
        pane.selection = Set(pane.items.map(\.url))
        pane.navigate(to: b)
        try FileManager.default.removeItem(at: dir.url.appending(path: "a/one.txt"))

        pane.goBack()
        await pane.loadTask?.value
        #expect(pane.selection.map(\.lastPathComponent) == ["keep.txt"])
    }

    @Test func tagLocationIsAHistoryEntryWithoutAFolder() {
        let pane = PaneState(url: a)
        pane.navigate(to: .tag("Red"))
        #expect(pane.currentURL == nil)
        #expect(!pane.canGoUp)
        pane.navigate(to: .tag("Red")) // same tag: no history
        #expect(paths(pane.backStack) == paths([a]))

        pane.navigate(to: b)
        #expect(pane.backStack.last == .tag("Red"))
        pane.goBack()
        pane.goBack()
        #expect(pane.currentURL?.path == a.path)
        #expect(pane.forwardStack == [.folder(b), .tag("Red")])
    }

    @Test func itemsFollowLatestNavigationAndSort() async {
        let pane = PaneState(url: dir.url)
        pane.navigate(to: a) // supersedes the initial load
        await pane.loadTask?.value
        #expect(pane.items.map(\.name) == ["one.txt"])

        pane.navigate(to: dir.url)
        await pane.loadTask?.value
        #expect(pane.items.map(\.name) == ["a", "b", "c"])
        pane.sort.ascending = false
        await pane.sortTask?.value
        #expect(pane.items.map(\.name) == ["c", "b", "a"])
    }

    @Test func rapidSortChangesCancelSupersededTasksAndKeepLatestOrder() async throws {
        try dir.file("a/two.txt", contents: "longer")
        let pane = PaneState(url: dir.url)
        await pane.waitForLoads()
        let a = try listed("a", in: pane)
        pane.expand(a)
        await pane.waitForLoads()

        pane.sort = FileSortDescriptor(key: .name, ascending: false)
        let first = try #require(pane.sortTask)
        pane.sort = FileSortDescriptor(key: .size, ascending: true)
        let second = try #require(pane.sortTask)
        pane.sort = FileSortDescriptor(key: .name, ascending: false)

        #expect(first.isCancelled)
        #expect(second.isCancelled)
        await pane.waitForLoads()
        #expect(pane.items.map(\.name) == ["c", "b", "a"])
        #expect(childNames(pane, a) == ["two.txt", "one.txt"])
    }

    @Test func navigatingCancelsInFlightSort() async throws {
        try dir.file("b/two.txt")
        let pane = PaneState(url: dir.url)
        await pane.waitForLoads()

        pane.sort.ascending = false
        let inFlightSort = try #require(pane.sortTask)
        pane.navigate(to: b)

        #expect(inFlightSort.isCancelled)
        await pane.waitForLoads()
        #expect(pane.items.map(\.name) == ["two.txt"])
    }

    @Test func collapsingExpandedFolderMidSortDoesNotReviveIt() async throws {
        try dir.file("a/two.txt")
        let pane = PaneState(url: dir.url)
        await pane.waitForLoads()
        let a = try listed("a", in: pane)
        pane.expand(a)
        await pane.waitForLoads()

        pane.sort.ascending = false
        pane.collapse(a)
        await pane.waitForLoads()
        #expect(pane.expanded.isEmpty)
        #expect(pane.items.map(\.name) == ["c", "b", "a"])
    }

    @Test func loadFailureSetsError() async {
        let pane = PaneState(url: dir.url.appending(path: "missing"))
        await pane.loadTask?.value
        #expect(pane.loadError == .notFound)
        #expect(pane.items.isEmpty)
    }

    // MARK: Filter

    @Test(arguments: [
        ("", ["Readme.md", "café.txt", "notes", ".env"]),
        ("e", ["Readme.md", "café.txt", "notes", ".env"]),
        ("READ", ["Readme.md"]),
        ("cafe", ["café.txt"]), // diacritics ignored
        (".", ["Readme.md", "café.txt", ".env"]),
        ("xyz", []),
    ])
    func filterMatchesNameSubstringsCaseInsensitively(filter: String, expected: [String]) {
        let items = ["Readme.md", "café.txt", "notes", ".env"].map { name in
            FileItem(
                url: URL(filePath: "/x/\(name)"), name: name, isDirectory: false, isPackage: false,
                size: 0, modificationDate: nil, isHidden: false, kind: "Document"
            )
        }
        #expect(PaneState.filtered(items, by: filter).map(\.name) == expected)
    }

    @Test(arguments: [
        ("/", ["Readme.md", "café.txt", "notes", ".env"]),
        ("/^read", ["Readme.md"]),
        ("/\\.(md|txt)$/", ["Readme.md", "café.txt"]),
        ("/^[a-z]+$/", ["notes"]),
        ("/(", []), // invalid pattern
    ])
    func filterStartingWithSlashIsCaseInsensitiveRegex(filter: String, expected: [String]) {
        let items = ["Readme.md", "café.txt", "notes", ".env"].map { name in
            FileItem(
                url: URL(filePath: "/x/\(name)"), name: name, isDirectory: false, isPackage: false,
                size: 0, modificationDate: nil, isHidden: false, kind: "Document"
            )
        }
        #expect(PaneState.filtered(items, by: filter).map(\.name) == expected)
        #expect(PaneState.isInvalidFilter(filter) == (filter == "/("))
    }

    @Test func filterNarrowsVisibleItemsAndClearsOnNavigation() async {
        let pane = PaneState(url: dir.url)
        await pane.loadTask?.value
        pane.filter = "B"
        #expect(pane.visibleItems.map(\.name) == ["b"])
        #expect(pane.items.count == 3)

        pane.navigate(to: a)
        #expect(pane.filter.isEmpty)
    }

    // MARK: Recursive search

    @Test func searchIsOneHistoryEntryRefinedInPlace() {
        let pane = PaneState(url: dir.url)
        pane.search("")
        #expect(pane.backStack.isEmpty) // empty query: nothing to search

        pane.search("on")
        pane.search("one")
        #expect(pane.location == .search(query: "one", root: dir.url))
        #expect(pane.currentURL == nil)
        #expect(paths(pane.backStack) == paths([dir.url]))

        pane.search("") // clearing returns to the root, leaving the search as a forward entry
        #expect(pane.currentURL?.path == dir.url.path)
        #expect(pane.backStack.isEmpty)
        #expect(pane.forwardStack == [.search(query: "one", root: dir.url)])
    }

    @Test func searchIsIgnoredInTagViews() {
        let pane = PaneState(location: .tag("Red"))
        pane.search("x")
        #expect(pane.location == .tag("Red"))
    }

    @Test func searchListsMatchesFromSubfolders() async throws {
        try dir.file("b/deep/one-more.txt")
        let pane = PaneState(url: dir.url)
        pane.search("ONE")
        #expect(pane.isSearching)
        await pane.loadTask?.value
        #expect(!pane.isSearching)
        #expect(pane.items.map(\.name) == ["one-more.txt", "one.txt"])

        pane.search("") // a new location supersedes the search
        #expect(!pane.isSearching)
    }

    @Test func searchMergesBatchesInCurrentSortAndFollowsSortChanges() async throws {
        try dir.file("a/one-a.txt", contents: "1")
        try dir.file("b/deep/one-z.txt", contents: "12345")
        let pane = PaneState(url: dir.url)
        pane.sort = FileSortDescriptor(key: .name, ascending: false)
        pane.search("one")
        await pane.waitForLoads()
        #expect(pane.items.map(\.name) == ["one.txt", "one-z.txt", "one-a.txt"])

        pane.sort = FileSortDescriptor(key: .size, ascending: false)
        await pane.waitForLoads()
        #expect(pane.items.map(\.name) == ["one-z.txt", "one-a.txt", "one.txt"])
    }

    // MARK: Live updates

    /// Polls `condition` (the main actor keeps serving FSEvents meanwhile); false after `timeout`.
    private func eventually(timeout: Duration = .seconds(3), _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    @Test func liveUpdateKeepsSelection() async throws {
        let pane = PaneState(url: a)
        await pane.loadTask?.value
        pane.selection = Set(pane.items.map(\.url))

        try dir.file("a/two.txt")
        #expect(await eventually { pane.items.map(\.name) == ["one.txt", "two.txt"] })
        #expect(pane.selection.map(\.lastPathComponent) == ["one.txt"])
    }

    @Test func liveUpdateDescribesItsChangeForTheViews() async throws {
        try dir.file("a/three.txt")
        let pane = PaneState(url: a)
        await pane.loadTask?.value
        #expect(pane.lastUpdate == nil) // a navigation, not a live reload
        let before = pane.items

        try FileManager.default.moveItem(at: a.appending(path: "one.txt"), to: a.appending(path: "two.txt")) // one change
        #expect(await eventually { pane.items.map(\.name) == ["three.txt", "two.txt"] })
        let update = try #require(pane.lastUpdate)
        #expect(update.from == before && update.to == pane.items)
        #expect(update.rows.removed == [0] && update.rows.inserted == [1] && update.rows.changed.isEmpty)

        pane.goUp()
        #expect(pane.lastUpdate == nil) // navigating drops it at once
    }

    @Test func deletedFolderWalksUpToNearestExistingParent() async throws {
        let deep = try dir.folder("a/x/y")
        let pane = PaneState(url: deep)
        await pane.loadTask?.value
        try FileManager.default.removeItem(at: a.appending(path: "x"))
        #expect(await eventually { pane.currentURL?.standardizedFileURL.path == a.standardizedFileURL.path })
        #expect(pane.loadError == nil)
    }

    // MARK: Expanded folders (list outline)

    /// The listed URL of the top-level item named `name` (expansion is keyed by listed URLs).
    private func listed(_ name: String, in pane: PaneState) throws -> URL {
        try #require(pane.items.first { $0.name == name }).url
    }

    private func childNames(_ pane: PaneState, _ folder: URL) -> [String]? {
        pane.expanded[folder]?.map(\.name)
    }

    @Test func selectedFilesSizeAddsUpSelectedFilesOnly() async throws {
        let x = try dir.file("x.txt", contents: "abc"), y = try dir.file("y.txt", contents: "hello")
        let pane = PaneState(url: dir.url)
        await pane.waitForLoads()
        #expect(pane.selectedFilesSize == nil)
        pane.selection = [try listed("a", in: pane)]
        #expect(pane.selectedFilesSize == nil)
        pane.selection = [try listed("a", in: pane), try listed(x.lastPathComponent, in: pane), try listed(y.lastPathComponent, in: pane)]
        #expect(pane.selectedFilesSize == 8)
    }

    @Test func calculatesFolderSizesInTheBackgroundWhenOn() async throws {
        try dir.file("a/two.txt", contents: "hello")
        try dir.file("b/sub/deep.txt", contents: "abc")
        let pane = PaneState(url: dir.url)
        await pane.waitForLoads()
        #expect(pane.folderSizes.isEmpty && pane.sizeTask == nil)

        pane.calculatesFolderSizes = true
        await pane.sizeTask?.value
        let sizes = Dictionary(uniqueKeysWithValues: pane.folderSizes.map { ($0.key.name, $0.value) })
        #expect(sizes == ["a": 5, "b": 3, "c": 0])

        // A folder whose contents changed is measured again with the new listing.
        try dir.file("c/new.txt", contents: "1234")
        pane.reload()
        await pane.waitForLoads()
        await pane.sizeTask?.value
        #expect(pane.folderSizes[try #require(pane.items.first { $0.name == "c" })] == 4)

        pane.calculatesFolderSizes = false
        #expect(pane.folderSizes.isEmpty)
    }

    @Test func expandLoadsChildrenLazilySortedAndCollapseDropsThem() async throws {
        try dir.file("a/two.txt")
        let pane = PaneState(url: dir.url)
        await pane.waitForLoads()
        #expect(pane.expanded.isEmpty)
        let a = try listed("a", in: pane)

        pane.expand(a)
        #expect(childNames(pane, a) == []) // expanded at once, children still loading
        await pane.waitForLoads()
        #expect(childNames(pane, a) == ["one.txt", "two.txt"])
        pane.sort = FileSortDescriptor(key: .name, ascending: false)
        await pane.sortTask?.value
        #expect(childNames(pane, a) == ["two.txt", "one.txt"])

        pane.collapse(a)
        #expect(pane.expanded.isEmpty)
    }

    @Test func expandingRecursivelyExpandsEveryLevelAndCollapsingDropsDescendants() async throws {
        try dir.file("a/x/y/deep.txt")
        let pane = PaneState(url: dir.url)
        await pane.waitForLoads()
        let a = try listed("a", in: pane)

        pane.expand(a, recursively: true)
        await pane.waitForLoads()
        #expect(Set(pane.expanded.keys.map(\.lastPathComponent)) == ["a", "x", "y"])
        #expect(pane.allItems.map(\.name) == ["a", "x", "y", "deep.txt", "one.txt", "b", "c"])

        pane.collapse(a)
        #expect(pane.expanded.isEmpty)
        #expect(pane.allItems.map(\.name) == ["a", "b", "c"])
    }

    @Test func flattenedListsExpandedChildrenAfterTheirFolder() {
        func item(_ path: String, folder: Bool = false) -> FileItem {
            FileItem(
                url: URL(filePath: path, directoryHint: folder ? .isDirectory : .notDirectory), name: (path as NSString).lastPathComponent,
                isDirectory: folder, isPackage: false, size: nil, modificationDate: nil, isHidden: false, kind: ""
            )
        }
        let a = item("/r/a", folder: true), ax = item("/r/a/x", folder: true), axf = item("/r/a/x/f"), ag = item("/r/a/g")
        let b = item("/r/b", folder: true), z = item("/r/z")
        let rows = PaneState.flattened([a, b, z], expanded: [a.url: [ax, ag], ax.url: [axf], URL(filePath: "/elsewhere/"): [z]])
        #expect(rows.map(\.url.path) == ["/r/a", "/r/a/x", "/r/a/x/f", "/r/a/g", "/r/b", "/r/z"])
    }

    @Test func rowAfterRemovingIsTheNextRowBelowElseAbove() {
        func item(_ path: String, folder: Bool = false) -> FileItem {
            FileItem(
                url: URL(filePath: path, directoryHint: folder ? .isDirectory : .notDirectory), name: (path as NSString).lastPathComponent,
                isDirectory: folder, isPackage: false, size: nil, modificationDate: nil, isHidden: false, kind: ""
            )
        }
        let rows = [item("/r/a", folder: true), item("/r/a/x"), item("/r/b"), item("/r/c"), item("/r/d")]
        func next(_ paths: String...) -> String? {
            PaneState.rowAfterRemoving(paths.map { URL(filePath: $0) }, from: rows)?.path
        }
        #expect(next("/r/b") == "/r/c")
        #expect(next("/r/b", "/r/d") == "/r/c") // after the last removed row there's none: the nearest above
        #expect(next("/r/a") == "/r/b") // the folder's expanded children go with it
        #expect(next("/r/a/x") == "/r/b")
        #expect(next("/r/d") == "/r/c")
        #expect(next("/r/a", "/r/b", "/r/c", "/r/d") == nil)
    }

    @Test func selectionAcrossLevelsSurvivesReloadsAndCollapseDropsHiddenOnes() async throws {
        let pane = PaneState(url: dir.url)
        await pane.waitForLoads()
        let a = try listed("a", in: pane), b = try listed("b", in: pane)
        pane.expand(a)
        await pane.waitForLoads()
        let one = try #require(pane.expanded[a]?.first).url
        pane.selection = [one, b]

        pane.reload()
        await pane.waitForLoads()
        #expect(pane.selection == [one, b])

        pane.collapse(a)
        #expect(pane.selection == [b])
    }

    @Test func expandedFolderReloadsLiveAndNavigationCollapsesEverything() async throws {
        let pane = PaneState(url: dir.url)
        await pane.waitForLoads()
        let a = try listed("a", in: pane)
        pane.expand(a)
        await pane.waitForLoads()

        try dir.file("a/two.txt")
        #expect(await eventually { childNames(pane, a) == ["one.txt", "two.txt"] })

        pane.navigate(to: self.b)
        #expect(pane.expanded.isEmpty)
        pane.goBack()
        await pane.waitForLoads()
        #expect(pane.expanded.isEmpty)
    }

    @Test func backSelectsTheTopLevelFolderOfANestedSelection() async throws {
        let x = try dir.folder("a/x")
        let pane = PaneState(url: dir.url)
        await pane.waitForLoads()
        let a = try listed("a", in: pane), b = try listed("b", in: pane)
        pane.expand(a)
        await pane.waitForLoads()
        let nested = try #require(pane.expanded[a]?.first { $0.name == "x" }).url
        pane.selection = [nested, b]

        pane.navigate(to: x)
        await pane.waitForLoads()
        pane.goBack()
        await pane.waitForLoads()
        #expect(pane.expanded.isEmpty)
        #expect(pane.selection == [a, b])
    }

    @Test func deletedExpandedFolderCollapsesWithItsSubfolders() async throws {
        try dir.folder("a/x")
        let pane = PaneState(url: dir.url)
        await pane.waitForLoads()
        pane.expand(try listed("a", in: pane), recursively: true)
        await pane.waitForLoads()
        #expect(pane.expanded.count == 2)

        try FileManager.default.removeItem(at: a)
        #expect(await eventually { pane.expanded.isEmpty && pane.items.map(\.name) == ["b", "c"] })
    }

    @Test func switchingToIconsCollapsesEverythingAndSelectsTheTopLevelFolder() async throws {
        let pane = PaneState(url: dir.url)
        await pane.waitForLoads()
        let a = try listed("a", in: pane), b = try listed("b", in: pane)
        pane.expand(a)
        await pane.waitForLoads()
        pane.selection = [try #require(pane.expanded[a]?.first).url, b]

        pane.viewMode = .icons
        #expect(pane.expanded.isEmpty)
        #expect(pane.selection == [a, b])
    }

    @Test func viewModeIsPartOfTheSnapshot() {
        let pane = PaneState(url: a)
        pane.viewMode = .icons
        #expect(pane.snapshot.viewMode == .icons)
        #expect(PaneState(snapshot: pane.snapshot).viewMode == .icons)
    }

    @Test func virtualFoldersDontExpand() async throws {
        let pane = PaneState(url: dir.url)
        pane.search("a")
        await pane.waitForLoads()
        pane.expand(try listed("a", in: pane))
        #expect(pane.expanded.isEmpty)
    }

    @Test(arguments: [
        ("/Users/me/gone", ["/Users/me"], "/Users/me"),
        ("/Users/me/a/b/c", ["/Users/me"], "/Users/me"),
        ("/Volumes/USB/Photos", ["/Volumes"], "/Volumes"), // ejected volume
        ("/nowhere/at/all", [], "/"),
        ("/", [], "/"),
    ])
    func nearestExistingFolder(path: String, existing: [String], expected: String) {
        let result = PaneState.nearestExistingFolder(to: URL(filePath: path)) { existing.contains($0) }
        #expect(result.path == expected)
    }
}

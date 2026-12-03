import Foundation
import Testing
@testable import Pairpane

@MainActor
struct WorkspaceStateTests {
    let dir: TempDirectory
    let a: URL, b: URL, c: URL
    let workspace: WorkspaceState

    init() throws {
        dir = try TempDirectory()
        a = try dir.folder("a")
        b = try dir.folder("b")
        c = try dir.folder("c")
        workspace = WorkspaceState(left: PaneState(url: a), right: PaneState(url: b))
    }

    @Test func togglingLayoutKeepsRightPaneState() {
        workspace.setLayout(.dual)
        let right = workspace.right
        right.navigate(to: c)
        right.selection = [c.appending(path: "x")]
        workspace.splitRatio = 0.3

        workspace.toggleLayout()
        #expect(workspace.layout == .single)
        workspace.toggleLayout()

        #expect(workspace.right === right)
        #expect(right.currentURL?.path == c.path)
        #expect(right.backStack == [.folder(b)])
        #expect(right.selection == [c.appending(path: "x")])
        #expect(workspace.splitRatio == 0.3)
    }

    @Test func collapsingMakesLeftActiveAndRightCannotActivateInSingle() {
        workspace.setLayout(.dual)
        workspace.activate(.right)
        #expect(workspace.activePane === workspace.right)

        workspace.setLayout(.single)
        #expect(workspace.activeSide == .left)

        workspace.activate(.right)
        #expect(workspace.activeSide == .left)
    }

    @Test func splitRatioIsClamped() {
        workspace.splitRatio = 0.99
        #expect(workspace.splitRatio == 0.9)
        workspace.splitRatio = -1
        #expect(workspace.splitRatio == 0.1)
    }

    @Test func matchInactivePaneOnlyInDual() {
        workspace.matchInactivePaneToActive()
        #expect(workspace.right.currentURL?.path == b.path)

        workspace.setLayout(.dual)
        workspace.activate(.right)
        workspace.matchInactivePaneToActive()
        #expect(workspace.left.currentURL?.path == b.path)
        #expect(workspace.activeSide == .right)
    }

    @Test func swapPanesTradesLocationsHistoriesAndSettingsOnlyInDual() async {
        workspace.left.navigate(to: c)
        workspace.left.sort = FileSortDescriptor(key: .size, ascending: false)
        workspace.right.viewMode = .icons
        workspace.right.showHidden = true
        workspace.swapPanes()
        #expect(workspace.left.currentURL?.path == c.path)

        workspace.setLayout(.dual)
        workspace.activate(.right)
        workspace.swapPanes()
        let (left, right) = (workspace.left, workspace.right)
        #expect(left.currentURL?.path == b.path && left.backStack.isEmpty)
        #expect(left.viewMode == .icons && left.showHidden && left.sort == FileSortDescriptor())
        #expect(right.currentURL?.path == c.path && right.backStack == [.folder(a)])
        #expect(right.viewMode == .list && !right.showHidden && right.sort == FileSortDescriptor(key: .size, ascending: false))
        #expect(workspace.activeSide == .right)

        right.goBack()
        #expect(right.currentURL?.path == a.path)
        await left.waitForLoads()
        await right.waitForLoads()
        #expect(left.loadError == nil && right.loadError == nil)
    }

    @Test func swapPanesKeepsSelectionsInsideExpandedFoldersAndKeepsSizingFolders() async throws {
        try dir.file("a/x/child.txt", contents: "12")
        try dir.file("b/sub/f.txt", contents: "1234")
        workspace.setLayout(.dual)
        let (left, right) = (workspace.left, workspace.right)
        left.reload()
        right.reload()
        await left.waitForLoads()
        await right.waitForLoads()
        let x = try #require(left.items.first { $0.name == "x" }).url
        left.expand(x)
        await left.waitForLoads()
        left.selection = [try #require(left.expanded[x]?.first).url]
        right.viewMode = .icons // the left pane turns to icons with a folder expanded
        left.calculatesFolderSizes = true
        right.calculatesFolderSizes = true

        workspace.swapPanes() // while both are still sizing
        await left.waitForLoads()
        await right.waitForLoads()
        await left.sizeTask?.value
        await right.sizeTask?.value
        #expect(right.selection.map(\.lastPathComponent) == ["x"])
        #expect(left.viewMode == .icons && left.expanded.isEmpty)
        #expect(right.folderSizes.map { [$0.key.name: $0.value] } == [["x": 2]])
        #expect(left.folderSizes.map { [$0.key.name: $0.value] } == [["sub": 4]])
    }

    @Test func openInInactivePaneExpandsAndKeepsFocus() {
        workspace.openInInactivePane(.folder(c))
        #expect(workspace.layout == .dual)
        #expect(workspace.activeSide == .left)
        #expect(workspace.right.currentURL?.path == c.path)
        #expect(workspace.left.currentURL?.path == a.path)
    }

    @Test func snapshotRestoresWorkspaceAndSelectionSurvivesFirstLoad() async throws {
        try dir.file("a/keep.txt")
        workspace.left.reload()
        await workspace.left.loadTask?.value
        let file = try #require(workspace.left.items.first { $0.name == "keep.txt" }?.url)
        workspace.setLayout(.dual)
        workspace.activate(.right)
        workspace.splitRatio = 0.3
        workspace.right.navigate(to: c)
        workspace.left.sort = FileSortDescriptor(key: .size, ascending: false)
        workspace.left.selection = [file, a.appending(path: "gone.txt")]
        let snapshot = workspace.snapshot

        let restored = WorkspaceState(snapshot: snapshot)
        #expect(restored.snapshot == snapshot)
        #expect(restored.activeSide == .right)

        await restored.left.loadTask?.value
        #expect(restored.left.selection == [file])
    }
}

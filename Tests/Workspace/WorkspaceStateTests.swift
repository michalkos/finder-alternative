import Foundation
import Testing
@testable import FinderAlt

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

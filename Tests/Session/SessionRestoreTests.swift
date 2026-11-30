import Foundation
import Testing
@testable import FinderAlt

struct SessionRestoreTests {
    let home = URL(filePath: "/Users/me", directoryHint: .isDirectory)

    func url(_ path: String) -> URL { URL(filePath: path, directoryHint: .isDirectory) }

    func snapshot(left: String, back: [String] = [], forward: [String] = [], right: String = "/Users/me") -> SessionSnapshot {
        func pane(_ path: String, back: [String] = [], forward: [String] = []) -> PaneSnapshot {
            PaneSnapshot(
                location: .folder(url(path)), backStack: back.map { .folder(url($0)) }, forwardStack: forward.map { .folder(url($0)) },
                sort: FileSortDescriptor(), showHidden: false, selection: [URL(filePath: "\(path)/file")]
            )
        }
        return SessionSnapshot(
            window: WindowSnapshot(),
            workspace: WorkspaceSnapshot(left: pane(left, back: back, forward: forward), right: pane(right), layout: .dual, activeSide: .left, splitRatio: 0.5),
            sidebar: SidebarSnapshot()
        )
    }

    func validate(_ snapshot: SessionSnapshot, existing: Set<String>) -> (snapshot: SessionSnapshot, fallbacks: [PathFallback]) {
        SessionRestore.validated(snapshot, home: home) { existing.contains($0) }
    }

    @Test func existingPathsAreUnchanged() {
        let original = snapshot(left: "/Users/me/a", back: ["/Users/me"])
        let result = validate(original, existing: ["/", "/Users", "/Users/me", "/Users/me/a"])
        #expect(result.snapshot == original)
        #expect(result.fallbacks.isEmpty)
    }

    @Test func deletedFolderWalksUpToNearestAncestor() {
        let result = validate(snapshot(left: "/Users/me/a/b/c"), existing: ["/", "/Users", "/Users/me", "/Users/me/a"])
        let left = result.snapshot.workspace.left
        #expect(left.location == .folder(url("/Users/me/a")))
        #expect(left.selection.isEmpty)
        #expect(result.snapshot.workspace.right.selection == [URL(filePath: "/Users/me/file")])
        #expect(result.fallbacks == [PathFallback(side: .left, requested: url("/Users/me/a/b/c"), shown: url("/Users/me/a"))])
    }

    @Test func unmountedVolumeFallsBackToHome() {
        let result = validate(snapshot(left: "/Volumes/Backup/Photos"), existing: ["/", "/Volumes", "/Users", "/Users/me"])
        #expect(result.snapshot.workspace.left.location == .folder(home))
        #expect(result.fallbacks.map(\.side) == [.left])
    }

    @Test func everythingMissingFallsBackToHomeForBothPanes() {
        let result = validate(snapshot(left: "/gone/a", right: "/gone/b"), existing: [])
        #expect(result.snapshot.workspace.left.location == .folder(home))
        #expect(result.snapshot.workspace.right.location == .folder(home))
        #expect(result.fallbacks.map(\.side) == [.left, .right])
    }

    @Test func tagLocationsAreKept() {
        var original = snapshot(left: "/Users/me", back: ["/gone"])
        original.workspace.left.backStack.append(.tag("Red"))
        original.workspace.right.location = .tag("Work")
        let result = validate(original, existing: ["/", "/Users", "/Users/me"])
        #expect(result.snapshot.workspace.left.backStack == [.tag("Red")])
        #expect(result.snapshot.workspace.right.location == .tag("Work"))
        #expect(result.fallbacks.isEmpty)
    }

    @Test func missingHistoryEntriesAreDropped() {
        let result = validate(
            snapshot(left: "/Users/me", back: ["/gone", "/Users", "/Users/me/gone"], forward: ["/Volumes/X", "/"]),
            existing: ["/", "/Users", "/Users/me"]
        )
        let left = result.snapshot.workspace.left
        #expect(left.backStack == [.folder(url("/Users"))])
        #expect(left.forwardStack == [.folder(url("/"))])
        #expect(result.fallbacks.isEmpty)
    }

    @Test func searchesWithMissingRootsFallBack() {
        var original = snapshot(left: "/Users/me")
        original.workspace.left.backStack = [.search(query: "a", root: url("/gone")), .search(query: "b", root: home)]
        original.workspace.right.location = .search(query: "x", root: url("/Users/me/gone"))
        let result = validate(original, existing: ["/", "/Users", "/Users/me"])
        #expect(result.snapshot.workspace.left.backStack == [.search(query: "b", root: home)])
        #expect(result.snapshot.workspace.right.location == .folder(home))
        #expect(result.fallbacks == [PathFallback(side: .right, requested: url("/Users/me/gone"), shown: home)])
    }

    @Test func fallbackInBackgroundTabBelongsToThatTab() throws {
        var session = snapshot(left: "/Users/me/selected")
        let background = WorkspaceTabsSnapshot.Tab(workspace: snapshot(left: "/Volumes/Gone/work", back: ["/gone", "/Users/me"]).workspace)
        let selected = WorkspaceTabsSnapshot.Tab(workspace: session.workspace)
        session.workspaceTabs = WorkspaceTabsSnapshot(tabs: [background, selected], selectedID: selected.id)

        let result = validate(session, existing: ["/", "/Volumes", "/Users/me", "/Users/me/selected"])
        let tabs = try #require(result.snapshot.workspaceTabs)
        #expect(tabs.tabs.map(\.id) == [background.id, selected.id])
        #expect(tabs.selectedID == selected.id)
        #expect(tabs.tabs[0].workspace.left.location == .folder(home))
        #expect(tabs.tabs[0].workspace.left.backStack == [.folder(home)])
        #expect(result.snapshot.workspace == selected.workspace)
        #expect(result.fallbacks == [PathFallback(side: .left, requested: url("/Volumes/Gone/work"), shown: home, tabID: background.id)])
    }
}

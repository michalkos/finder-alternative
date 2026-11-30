import Foundation
import Testing
@testable import FinderAlt

@MainActor
struct SessionStoreTests {
    let dir: TempDirectory
    let store: SessionStore

    init() throws {
        dir = try TempDirectory()
        store = SessionStore(directory: dir.url.appending(path: "Support", directoryHint: .isDirectory), debounce: .seconds(3600))
    }

    static func sample(path: String = "/tmp/a") -> SessionSnapshot {
        var groups = CustomGroups()
        let id = groups.addGroup(named: "Projects")
        groups.pin([URL(filePath: "/tmp/p", directoryHint: .isDirectory)], in: id)
        var recents = RecentFolders()
        recents.record(URL(filePath: "/tmp/r", directoryHint: .isDirectory))
        let left = PaneSnapshot(
            location: .folder(URL(filePath: path, directoryHint: .isDirectory)),
            backStack: [.folder(URL(filePath: "/tmp", directoryHint: .isDirectory)), .tag("Red")],
            forwardStack: [.folder(URL(filePath: "/tmp/b", directoryHint: .isDirectory))],
            sort: FileSortDescriptor(key: .size, ascending: false),
            showHidden: true,
            selection: [URL(filePath: "\(path)/x.txt")],
            viewMode: .icons
        )
        let right = PaneSnapshot(location: .tag("Work"), backStack: [], forwardStack: [], sort: FileSortDescriptor(), showHidden: false)
        return SessionSnapshot(
            window: WindowSnapshot(frame: CGRect(x: 10, y: 20, width: 900, height: 600), sidebarVisible: false, sidebarWidth: 240),
            workspace: WorkspaceSnapshot(left: left, right: right, layout: .dual, activeSide: .right, splitRatio: 0.3),
            sidebar: SidebarSnapshot(customGroups: groups, collapsedSections: [.favorites, .group(id)], recentFolders: recents)
        )
    }

    @Test func missingFileLoadsNil() {
        #expect(store.load() == nil)
    }

    @Test func versionTwoSessionWithoutTabsStillLoads() throws {
        let snapshot = Self.sample()
        try store.save(snapshot)
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL)) as? [String: Any])
        #expect(json["workspaceTabs"] == nil)
        #expect(store.load() == snapshot)
    }

    /// Panes saved before view modes existed show the list; no version bump needed.
    @Test func paneWithoutViewModeLoadsAsList() throws {
        let saved = try JSONEncoder().encode(Self.sample().workspace.left)
        var json = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        #expect(json.removeValue(forKey: "viewMode") as? String == "icons")
        let pane = try JSONDecoder().decode(PaneSnapshot.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(pane.viewMode == .list)
        #expect(pane.location == Self.sample().workspace.left.location)
    }

    @Test func roundTripsOrderedTabsAndSelection() throws {
        var snapshot = Self.sample()
        let first = WorkspaceTabsSnapshot.Tab(workspace: Self.sample(path: "/tmp/one").workspace)
        let selected = WorkspaceTabsSnapshot.Tab(workspace: snapshot.workspace)
        let last = WorkspaceTabsSnapshot.Tab(workspace: Self.sample(path: "/tmp/three").workspace)
        snapshot.workspaceTabs = WorkspaceTabsSnapshot(tabs: [first, selected, last], selectedID: selected.id)
        try store.save(snapshot)
        #expect(store.load() == snapshot)
    }

    @Test func corruptFileIsBackedUpAndLoadsNil() throws {
        try FileManager.default.createDirectory(at: store.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: store.fileURL)

        #expect(store.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        #expect(try String(contentsOf: store.backupURL, encoding: .utf8) == "{ not json")
    }

    @Test func otherVersionIsBackedUpAndLoadsNil() throws {
        var snapshot = Self.sample()
        snapshot.version = SessionSnapshot.currentVersion + 1
        try store.save(snapshot)
        try Data("old backup".utf8).write(to: store.backupURL)

        #expect(store.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        let backup = try JSONDecoder().decode(SessionSnapshot.self, from: Data(contentsOf: store.backupURL))
        #expect(backup.version == SessionSnapshot.currentVersion + 1)
    }

    @Test func scheduledSavesCoalesceUntilFlush() {
        store.scheduleSave(Self.sample(path: "/tmp/1"))
        store.scheduleSave(Self.sample(path: "/tmp/2"))
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))

        store.flush()
        #expect(store.load()?.workspace == Self.sample(path: "/tmp/2").workspace)

        // Nothing pending any more: a second flush doesn't rewrite the file.
        try? FileManager.default.removeItem(at: store.fileURL)
        store.flush()
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    @Test func debouncedSaveWritesLatestAfterDelay() async {
        let store = SessionStore(directory: dir.url, debounce: .milliseconds(10))
        store.scheduleSave(Self.sample(path: "/tmp/1"))
        store.scheduleSave(Self.sample(path: "/tmp/2"))
        await store.saveTask?.value
        #expect(store.load()?.workspace == Self.sample(path: "/tmp/2").workspace)
    }
}

struct WindowSnapshotTests {
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)

    @Test func frameOnAScreenIsRestored() {
        let frame = CGRect(x: 1300, y: 100, width: 900, height: 600) // mostly off the right edge, still grabbable
        #expect(WindowSnapshot(frame: frame).restorableFrame(on: [screen]) == frame)
    }

    @Test func frameOnAMissingDisplayFallsBackToDefault() {
        let external = CGRect(x: 1440, y: 0, width: 900, height: 600)
        #expect(WindowSnapshot(frame: external).restorableFrame(on: [screen]) == nil)
        #expect(WindowSnapshot(frame: CGRect(x: 1420, y: 0, width: 900, height: 600)).restorableFrame(on: [screen]) == nil)
        #expect(WindowSnapshot(frame: nil).restorableFrame(on: [screen]) == nil)
    }
}

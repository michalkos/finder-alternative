import AppKit
import Testing
@testable import Pairpane

@MainActor
struct WorkspaceTabsTests {
    let dir: TempDirectory
    let tabs: WorkspaceTabs

    init() throws {
        dir = try TempDirectory()
        let pane = PaneSnapshot(location: .folder(dir.url), backStack: [], forwardStack: [], sort: FileSortDescriptor(), showHidden: false)
        let initial = WorkspaceSnapshot(left: pane, right: pane, layout: .dual, activeSide: .right, splitRatio: 0.35)
        tabs = WorkspaceTabs(restoring: nil, initial: initial, columns: FileListColumns())
    }

    @Test func newTabStartsAtFoldersAndKeepsEachWorkspacesHistoryAndLayoutSeparate() throws {
        let original = tabs.selected
        let folder = try dir.folder("original")
        let external = try dir.folder("external")
        original.workspace.right.navigate(to: folder)
        original.workspace.left.viewMode = .icons

        tabs.add(home: dir.url, opening: .folder(external), columns: FileListColumns())
        let added = tabs.selected
        #expect(added.workspace.left.currentURL == dir.url)
        #expect(added.workspace.right.currentURL == external)
        #expect(added.workspace.right.backStack.isEmpty)
        #expect(added.workspace.activeSide == .right)
        #expect(added.workspace.layout == .dual)
        #expect(added.workspace.splitRatio == 0.35)
        #expect(added.workspace.left.viewMode == .icons && added.workspace.right.viewMode == .list)
        added.workspace.setLayout(.single)

        tabs.select(original.id)
        #expect(tabs.selected.workspace === original.workspace)
        #expect(original.workspace.right.currentURL == folder)
        #expect(original.workspace.right.backStack == [.folder(dir.url)])
        #expect(original.workspace.layout == .dual)
        #expect(original.workspace.activeSide == .right)
        #expect(added.workspace.layout == .single)
    }

    @Test func newTabCanOpenATagViewAndSeedsTheOtherPaneWithAFolder() {
        tabs.selected.workspace.left.navigate(to: .search(query: "x", root: dir.url))
        tabs.add(home: dir.url, opening: .tag("Red"), columns: FileListColumns())
        let added = tabs.selected.workspace
        #expect(added.right.location == .tag("Red")) // the active pane
        #expect(added.left.location == .folder(dir.url)) // the search's root
    }

    @Test func closingAndCyclingKeepAValidSelection() {
        let first = tabs.selected.id
        tabs.add(home: dir.url, columns: FileListColumns())
        let middle = tabs.selected.id
        tabs.add(home: dir.url, columns: FileListColumns())
        let last = tabs.selected.id

        tabs.cycle(backwards: false)
        #expect(tabs.selected.id == first)
        tabs.cycle(backwards: true)
        #expect(tabs.selected.id == last)
        tabs.select(middle)
        tabs.close(middle)
        #expect(tabs.tabs.map(\.id) == [first, last])
        #expect(tabs.selected.id == last)
        tabs.close(last)
        tabs.close(first)
        #expect(tabs.tabs.map(\.id) == [first])
        #expect(tabs.selected.id == first)
    }

    @Test func reopeningClosedTabsRestoresTheirStateAndPositionMostRecentFirst() throws {
        let first = tabs.selected.id
        let folder = try dir.folder("sub")
        tabs.add(home: dir.url, opening: .folder(folder), columns: FileListColumns())
        tabs.selected.workspace.left.viewMode = .icons
        let second = tabs.selected.workspace.snapshot
        tabs.add(home: dir.url, columns: FileListColumns())
        let third = tabs.selected.workspace.snapshot
        #expect(!tabs.canReopenClosedTab)

        tabs.closeOthers(first)
        #expect(tabs.tabs.map(\.id) == [first])
        tabs.reopenClosedTab(columns: FileListColumns())
        tabs.reopenClosedTab(columns: FileListColumns())
        #expect(!tabs.canReopenClosedTab)
        #expect(tabs.tabs.count == 3 && tabs.tabs[0].id == first)
        #expect(tabs.tabs[1].workspace.snapshot == second)
        #expect(tabs.tabs[2].workspace.snapshot == third)
        #expect(tabs.selected.id == tabs.tabs[1].id)
    }

    @Test func movingATabReordersThemAndKeepsTheSelection() {
        let first = tabs.selected.id
        tabs.add(home: dir.url, columns: FileListColumns())
        let second = tabs.selected.id
        tabs.add(home: dir.url, columns: FileListColumns())
        let third = tabs.selected.id
        tabs.select(second)

        tabs.move(first, to: 5) // clamped to the end
        #expect(tabs.tabs.map(\.id) == [second, third, first])
        tabs.move(third, to: 0)
        #expect(tabs.tabs.map(\.id) == [third, second, first])
        #expect(tabs.selected.id == second)
        #expect(tabs.snapshot.tabs.map(\.id) == [third, second, first])
        tabs.move(first, to: -1) // clamped to the start
        #expect(tabs.tabs.map(\.id) == [first, third, second])
    }

    @Test func duplicateCopiesTheTabsHistoryAndInsertsItAfterIt() throws {
        let original = tabs.selected
        original.workspace.right.navigate(to: try dir.folder("sub"))
        tabs.add(home: dir.url, columns: FileListColumns())

        tabs.duplicate(original.id, columns: FileListColumns())
        let copy = tabs.selected
        #expect(tabs.tabs.map(\.id).prefix(2) == [original.id, copy.id])
        #expect(copy.workspace !== original.workspace)
        #expect(copy.workspace.snapshot == original.workspace.snapshot)
        #expect(copy.workspace.right.backStack == [.folder(dir.url)])
    }

    @Test func restoringStartsOnlySelectedTabAndRefreshesBackgroundResultsOnSelection() async throws {
        tabs.add(home: dir.url, columns: FileListColumns())
        let snapshot = tabs.snapshot
        let restored = WorkspaceTabs(restoring: snapshot, initial: snapshot.tabs[0].workspace, columns: FileListColumns())
        let background = try #require(restored.tabs.first)
        let foreground = restored.selected
        #expect(restored.snapshot == snapshot)
        #expect(background.id != foreground.id)
        #expect(background.workspace.left.loadTask == nil)
        #expect(background.workspace.right.loadTask == nil)

        let result = try dir.file("new.txt")
        await background.workspace.left.selectOperationResults([result])
        #expect(background.workspace.left.loadTask == nil)
        #expect(foreground.workspace.left.selection.isEmpty)

        restored.select(background.id)
        await background.workspace.left.waitForLoads()
        #expect(background.workspace.left.selection.map(\.standardizedFileURL) == [result.standardizedFileURL])
        #expect(foreground.workspace.left.loadTask == nil)
        #expect(foreground.workspace.left.selection.isEmpty)
    }

    @Test func switchingReusesTheTabsSplitControllerAndMountsOnlyTheSelectedOne() throws {
        let host = WorkspaceTabsViewController(tabs: tabs) { tab in
            WorkspaceSplitViewController(workspace: tab.workspace, performOperation: { _ in }, addToGroupItem: { _ in NSMenuItem() })
        }
        host.view.frame.size = NSSize(width: 640, height: 480)
        host.view.layoutSubtreeIfNeeded()
        let bar = try #require(try tabScrollView(in: host).superview)
        #expect(bar.isHidden)
        #expect(bar.frame.height == 0)
        let originalID = tabs.selected.id
        let original = host.workspace
        #expect(host.children == [original])

        tabs.add(home: dir.url, columns: FileListColumns())
        host.showSelection()
        host.view.layoutSubtreeIfNeeded()
        #expect(!bar.isHidden)
        #expect(bar.frame.height > 0)
        let addedID = tabs.selected.id
        let added = host.workspace
        #expect(added !== original)
        #expect(host.children == [added])
        #expect(original.view.superview == nil)

        tabs.select(originalID)
        host.showSelection()
        #expect(host.workspace === original)
        #expect(host.children == [original])
        #expect(original.view.superview != nil)

        tabs.close(addedID)
        host.showSelection()
        host.view.layoutSubtreeIfNeeded()
        #expect(bar.isHidden)
        #expect(bar.frame.height == 0)
        #expect(host.children == [original])
    }

    @Test func narrowingTheTabStripKeepsTheSelectedTabInView() throws {
        for _ in 0..<4 { tabs.add(home: dir.url, columns: FileListColumns()) }
        let host = WorkspaceTabsViewController(tabs: tabs) { tab in
            WorkspaceSplitViewController(workspace: tab.workspace, performOperation: { _ in }, addToGroupItem: { _ in NSMenuItem() })
        }
        host.view.frame.size = NSSize(width: 960, height: 480)
        host.view.layoutSubtreeIfNeeded()
        let scroll = try tabScrollView(in: host)
        let strip = try #require(scroll.documentView)
        #expect(strip.bounds.width == scroll.documentVisibleRect.width)

        host.view.frame.size.width = 460
        host.view.layoutSubtreeIfNeeded()
        let selectedFrame = try #require(strip.subviews.last?.frame)
        #expect(strip.bounds.width > scroll.documentVisibleRect.width)
        #expect(scroll.documentVisibleRect.minX <= selectedFrame.minX)
        #expect(scroll.documentVisibleRect.maxX >= selectedFrame.maxX)
    }

    @Test func wideDualPaneTabFitsBothFolderNamesIncludingTheirTextInsets() throws {
        let workspace = tabs.selected.workspace
        workspace.left.navigate(to: try dir.folder("lobster"))
        workspace.right.navigate(to: try dir.folder("czub"))
        tabs.add(home: dir.url, columns: FileListColumns())
        let host = WorkspaceTabsViewController(tabs: tabs) { tab in
            WorkspaceSplitViewController(workspace: tab.workspace, performOperation: { _ in }, addToGroupItem: { _ in NSMenuItem() })
        }
        host.view.frame.size = NSSize(width: 960, height: 480)
        host.view.layoutSubtreeIfNeeded()
        let scroll = try tabScrollView(in: host)
        let selectedTab = try #require(scroll.documentView?.subviews.last)
        let labels = selectedTab.subviews.compactMap { $0 as? NSTextField }
        #expect(labels.map(\.stringValue) == ["lobster", "czub"])
        for label in labels {
            let cell = try #require(label.cell)
            #expect(label.frame.width >= cell.cellSize.width)
        }
    }

    private func tabScrollView(in host: WorkspaceTabsViewController) throws -> NSScrollView {
        try #require(host.view.subviews.lazy.flatMap(\.subviews).compactMap { $0 as? NSScrollView }.first)
    }
}

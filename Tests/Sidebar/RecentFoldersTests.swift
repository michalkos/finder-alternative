import Foundation
import Testing
@testable import FinderAlt

struct RecentFoldersTests {
    private func folder(_ path: String) -> URL { URL(filePath: path, directoryHint: .isDirectory) }

    @Test func mostRecentFirst() {
        var recents = RecentFolders()
        recents.record(folder("/a"))
        recents.record(folder("/b"))
        recents.record(folder("/c"))
        #expect(recents.urls.map(\.path) == ["/c", "/b", "/a"])
    }

    @Test func revisitMovesToFrontWithoutDuplicating() {
        var recents = RecentFolders()
        for path in ["/a", "/b", "/c"] { recents.record(folder(path)) }
        recents.record(URL(filePath: "/a/")) // same folder, different spelling
        #expect(recents.urls.map(\.path) == ["/a", "/c", "/b"])
        recents.record(folder("/tmp/x/../a/."))
        #expect(recents.urls.map(\.path) == ["/tmp/a", "/a", "/c", "/b"])
    }

    @Test func dropsOldestBeyondCapacity() {
        var recents = RecentFolders()
        for index in 0...RecentFolders.capacity { recents.record(folder("/f\(index)")) }
        #expect(recents.urls.count == RecentFolders.capacity)
        #expect(recents.urls.first?.path == "/f\(RecentFolders.capacity)")
        #expect(recents.urls.last?.path == "/f1")
    }
}

@MainActor
struct SidebarRecentsTests {
    @Test func recentsSectionAppearsAfterFirstVisitBeforeFavoritesAndIsCollapsedByDefault() {
        let home = SidebarItem(location: .folder(URL(filePath: "/Users/test", directoryHint: .isDirectory)), title: "test", symbolName: "house")
        let store = SidebarStore(favorites: [home])
        #expect(store.sections.map(\.id) == [.devices, .tags, .favorites])
        #expect(store.collapsedSections == [.recents])

        store.recordVisit(URL(filePath: "/Users/test/Projects", directoryHint: .isDirectory))
        #expect(store.sections.map(\.id) == [.devices, .recents, .tags, .favorites])
        #expect(store.sections[1].items.map(\.title) == ["Projects"])
        #expect(store.snapshot.recentFolders.urls.map(\.path) == ["/Users/test/Projects"])
    }

    @Test func highlightPrefersOtherSectionsOverRecents() {
        let url = URL(filePath: "/Users/test", directoryHint: .isDirectory)
        var recents = RecentFolders()
        recents.record(url)
        let sections = [
            SidebarStore.section(for: recents),
            SidebarSection(id: .favorites, title: "Favorites", items: [SidebarItem(location: .folder(url), title: "Home", symbolName: "house")]),
        ]
        #expect(SidebarStore.item(matching: .folder(url), in: sections)?.title == "Home")
        #expect(SidebarStore.item(matching: .folder(url), in: [sections[0]])?.title == "test")
    }
}

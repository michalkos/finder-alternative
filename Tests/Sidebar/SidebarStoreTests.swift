import Foundation
import Testing
@testable import Pairpane

struct SidebarFavoritesTests {
    private let home = URL(filePath: "/Users/test", directoryHint: .isDirectory)

    @Test func optionalFavoritesAppearOnlyWhenTheyExist() {
        let without = SidebarStore.favorites(home: home, exists: { _ in false }).map(\.title)
        #expect(without == ["test", "Desktop", "Documents", "Downloads", "Applications", "Trash"])

        let with = SidebarStore.favorites(home: home, exists: { _ in true }).map(\.title)
        #expect(with == ["test", "Desktop", "Documents", "Developer", "Downloads", "Applications", "iCloud Drive", "Trash"])
    }

    @Test func favoritesPointAtExpectedLocations() {
        let paths = SidebarStore.favorites(home: home, exists: { _ in true }).map(\.url?.path)
        #expect(paths == [
            "/Users/test", "/Users/test/Desktop", "/Users/test/Documents", "/Users/test/Developer",
            "/Users/test/Downloads", "/Applications", "/Users/test/Library/Mobile Documents/com~apple~CloudDocs", "/Users/test/.Trash",
        ])
    }
}

struct SidebarDevicesTests {
    private func volume(_ path: String, _ name: String, configure: (inout VolumeInfo) -> Void = { _ in }) -> VolumeInfo {
        var info = VolumeInfo(url: URL(filePath: path, directoryHint: .isDirectory), name: name)
        configure(&info)
        return info
    }

    @Test func skipsNonBrowsableAndSystemVolumesAndPutsStartupDiskFirst() {
        let items = SidebarStore.devices(from: [
            volume("/Volumes/Zeta", "Zeta"),
            volume("/System/Volumes/Data", "Data"),
            volume("/Volumes/Recovery", "Recovery") { $0.isBrowsable = false },
            volume("/", "Macintosh HD") { $0.isRootFileSystem = true; $0.isInternal = true },
            volume("/Volumes/alpha", "alpha"),
        ])
        #expect(items.map(\.title) == ["Macintosh HD", "alpha", "Zeta"])
    }

    @Test func ejectAndIconFollowVolumeKind() {
        let items = SidebarStore.devices(from: [
            volume("/", "Macintosh HD") { $0.isRootFileSystem = true; $0.isInternal = true; $0.isEjectable = true },
            volume("/Volumes/USB", "USB") { $0.isRemovable = true; $0.availableCapacity = 42 },
            volume("/Volumes/Share", "Share") { $0.isLocal = false },
            // USB SSDs report neither ejectable nor removable, only not internal.
            volume("/Volumes/T5", "T5"),
            volume("/Volumes/Data", "Data") { $0.isInternal = true },
        ])
        #expect(items.map(\.title) == ["Macintosh HD", "Data", "Share", "T5", "USB"])
        #expect(items.map(\.isEjectable) == [false, false, true, true, true])
        #expect(items.map(\.symbolName) == ["internaldrive", "internaldrive", "network", "externaldrive", "externaldrive"])
        #expect(items.last?.availableCapacity == 42)
    }

    @Test func ejectableDeviceIsTheVolumeContainingTheURL() {
        let items = SidebarStore.devices(from: [
            volume("/", "Macintosh HD") { $0.isRootFileSystem = true; $0.isInternal = true },
            volume("/Volumes/USB", "USB"),
            volume("/Volumes/USB 2", "USB 2"),
        ])
        func eject(_ path: String) -> String? {
            SidebarStore.ejectableDevice(containing: URL(filePath: path), in: items)?.title
        }
        #expect(eject("/Volumes/USB") == "USB")
        #expect(eject("/Volumes/USB/Photos/a.jpg") == "USB")
        #expect(eject("/Volumes/USB 2/x") == "USB 2")
        #expect(eject("/Users/me") == nil)
        #expect(eject("/Volumes") == nil)
    }
}

struct SidebarHighlightTests {
    private let sections = [
        SidebarSection(id: .devices, title: "Devices", items: [
            SidebarItem(location: .folder(URL(filePath: "/", directoryHint: .isDirectory)), title: "Macintosh HD", symbolName: "internaldrive"),
        ]),
        SidebarSection(id: .favorites, title: "Favorites", items: SidebarStore.favorites(
            home: URL(filePath: "/Users/test", directoryHint: .isDirectory), exists: { _ in true }
        )),
    ]

    private func match(_ path: String) -> String? {
        SidebarStore.item(matching: .folder(URL(filePath: path)), in: sections)?.title
    }

    @Test func matchesExactFolderRegardlessOfTrailingSlash() {
        #expect(match("/Users/test/Documents") == "Documents")
        #expect(match("/Users/test/Documents/") == "Documents")
        #expect(match("/Users/test/Documents/../Downloads") == "Downloads")
        #expect(match("/") == "Macintosh HD")
    }

    @Test func subfoldersAndUnknownFoldersMatchNothing() {
        #expect(match("/Users/test/Documents/Notes") == nil)
        #expect(match("/Users") == nil)
    }
}

@MainActor
struct SidebarSessionTests {
    @Test func snapshotRestoresGroupsAndCollapsedSections() {
        var groups = CustomGroups()
        let id = groups.addGroup(named: "Projects")
        let saved = SidebarSnapshot(customGroups: groups, collapsedSections: [.favorites, .group(id)])
        let store = SidebarStore(favorites: [], restoring: saved)
        #expect(store.snapshot == saved)
    }

    @Test func collapseChangesAreTrackedAndDeletedGroupsDropped() {
        let store = SidebarStore(favorites: [])
        let id = store.updateGroups { $0.addGroup(named: "Temp") }
        store.setCollapsed(.group(id), true)
        store.setCollapsed(.devices, true)
        store.setCollapsed(.devices, false)
        #expect(store.snapshot.collapsedSections == [.recents, .group(id)])

        store.updateGroups { $0.removeGroup(id) }
        #expect(store.snapshot.collapsedSections == [.recents])
    }
}

@MainActor
struct SidebarHiddenSectionsTests {
    @Test func hiddenSectionsAreLeftOutButKeepTheirState() {
        let store = SidebarStore(favorites: [])
        store.recordVisit(URL(filePath: "/tmp", directoryHint: .isDirectory))
        #expect(store.sections.map(\.id) == [.devices, .recents, .tags, .favorites])

        store.hiddenSections = [.recents, .tags]
        #expect(store.sections.map(\.id) == [.devices, .favorites])
        #expect(!store.snapshot.recentFolders.urls.isEmpty)
    }

    @Test func trashIsListedOnlyWhenShown() {
        let store = SidebarStore(favorites: SidebarStore.favorites(exists: { _ in false }))
        func favorites() -> [String] { store.sections.first { $0.id == .favorites }!.items.map(\.title) }
        #expect(!favorites().contains("Trash"))

        store.showsTrash = true
        #expect(favorites().last == "Trash")
    }

    @Test func builtInSectionsFollowSectionOrderBeforeCustomGroups() {
        let store = SidebarStore(favorites: [])
        store.updateGroups { $0.addGroup(named: "Work") }
        let group = store.sections.last!.id

        store.sectionOrder = [.favorites, .tags, .recents, .devices]
        #expect(store.sections.map(\.id) == [.favorites, .tags, .devices, group])  // no recents yet

        store.recordVisit(URL(filePath: "/tmp", directoryHint: .isDirectory))
        #expect(store.sections.map(\.id) == [.favorites, .tags, .recents, .devices, group])
    }
}

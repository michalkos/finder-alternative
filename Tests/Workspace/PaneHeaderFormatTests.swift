import Foundation
import Testing
@testable import Pairpane

struct PaneHeaderFormatTests {
    @Test func ancestorsAreRootFirstAndIncludeTheFolder() {
        let paths = PaneHeaderFormat.ancestors(of: URL(filePath: "/Users/me/Documents/"), home: URL(filePath: "/Users/you")).map(\.path)
        #expect(paths == ["/", "/Users", "/Users/me", "/Users/me/Documents"])
    }

    @Test func ancestorsStartAtHomeInsideIt() {
        let home = URL(filePath: "/Users/me")
        #expect(PaneHeaderFormat.ancestors(of: URL(filePath: "/Users/me/Downloads/"), home: home).map(\.path) == ["/Users/me", "/Users/me/Downloads"])
        #expect(PaneHeaderFormat.ancestors(of: home, home: home).map(\.path) == ["/Users/me"])
        #expect(PaneHeaderFormat.ancestors(of: URL(filePath: "/Users"), home: home).map(\.path) == ["/", "/Users"])
    }

    @Test func rootHasOnlyItself() {
        #expect(PaneHeaderFormat.ancestors(of: URL(filePath: "/")).map(\.path) == ["/"])
    }

    @Test func summaryPluralizesAndAddsFreeSpace() {
        #expect(PaneHeaderFormat.summary(itemCount: 1, availableCapacity: nil) == "1 item")
        #expect(PaneHeaderFormat.summary(itemCount: 0, availableCapacity: nil) == "0 items")
        let free = ByteCountFormatter.string(fromByteCount: 1_500_000_000, countStyle: .file)
        #expect(PaneHeaderFormat.summary(itemCount: 3, availableCapacity: 1_500_000_000) == "3 items, \(free) available")
    }

    @Test func summaryShowsFilteredCount() {
        #expect(PaneHeaderFormat.summary(itemCount: 12, shownCount: 3, availableCapacity: nil) == "3 of 12 items")
    }

    @Test func summaryShowsSelectionOfSeveralItems() {
        #expect(PaneHeaderFormat.summary(itemCount: 12, selectedCount: 1, availableCapacity: nil) == "12 items")
        #expect(PaneHeaderFormat.summary(itemCount: 12, selectedCount: 2, availableCapacity: nil) == "2 of 12 items selected")
        #expect(PaneHeaderFormat.summary(itemCount: 12, shownCount: 5, selectedCount: 3, availableCapacity: nil) == "3 of 5 items selected")
    }

    @Test func summaryShowsSizeOfSeveralSelectedItems() {
        let size = ByteCountFormatter.string(fromByteCount: 14_200_000, countStyle: .file)
        let free = ByteCountFormatter.string(fromByteCount: 1_500_000_000, countStyle: .file)
        #expect(
            PaneHeaderFormat.summary(itemCount: 42, selectedCount: 3, selectedSize: 14_200_000, availableCapacity: 1_500_000_000)
                == "3 of 42 items selected (\(size)), \(free) available"
        )
        // Only with several selected (a single item's size is in its row).
        #expect(PaneHeaderFormat.summary(itemCount: 42, selectedCount: 1, selectedSize: 100, availableCapacity: nil) == "42 items")
    }

    @Test func trashExplainsMissingFullDiskAccess() {
        #expect(PaneHeaderFormat.message(for: .permissionDenied) == "You don't have permission to view this folder")
        #expect(PaneHeaderFormat.message(for: .permissionDenied, inTrash: true) == "Pairpane needs Full Disk Access to show the Trash")
        #expect(PaneHeaderFormat.message(for: .notFound, inTrash: true) == "Folder not found")
    }

    @Test func searchSummaryShowsProgressAndLimit() {
        #expect(PaneHeaderFormat.searchSummary("3 items", itemCount: 3, isSearching: true) == "3 items, searching…")
        #expect(PaneHeaderFormat.searchSummary("3 items", itemCount: 3, isSearching: false) == "3 items")
        let limit = PaneState.searchResultLimit
        #expect(PaneHeaderFormat.searchSummary("N items", itemCount: limit, isSearching: false) == "N items (limit reached)")
    }
}

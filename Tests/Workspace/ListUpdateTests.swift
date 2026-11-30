import Foundation
import Testing
@testable import FinderAlt

struct ListUpdateTests {
    private static func item(_ name: String, size: Int = 0) -> FileItem {
        FileItem(
            url: URL(filePath: "/x/\(name)"), name: name, isDirectory: false, isPackage: false, size: size,
            modificationDate: nil, isHidden: false, kind: "Document"
        )
    }

    private static func items(_ names: String...) -> [FileItem] { names.map { item($0) } }

    @Test func removalsAndInsertionsAreIndexedInTheirOwnList() throws {
        let update = try #require(ListUpdate(from: Self.items("a", "b", "c", "d"), to: Self.items("a", "a2", "c", "e")))
        #expect(update.removed == [1, 3])
        #expect(update.inserted == [1, 3])
        #expect(update.changed.isEmpty)
    }

    @Test func keptRowsWithNewValuesAreChanged() throws {
        let update = try #require(ListUpdate(from: [Self.item("a"), Self.item("b")], to: [Self.item("a"), Self.item("b", size: 9)]))
        #expect(update.changed == [1])
        #expect(update.removed.isEmpty && update.inserted.isEmpty)
    }

    @Test func sameListIsEmpty() throws {
        #expect(try #require(ListUpdate(from: Self.items("a", "b"), to: Self.items("a", "b"))).isEmpty)
    }

    @Test func reorderedRowsNeedAReload() {
        #expect(ListUpdate(from: Self.items("a", "b", "c"), to: Self.items("a", "c", "b")) == nil)
    }
}

import Foundation
import Testing
@testable import FinderAlt

struct FileListColumnsTests {
    @Test func defaultsShowFinderColumnsInDeclaredOrder() {
        let columns = FileListColumns()
        #expect(columns.columns.map(\.id) == FileColumn.allCases)
        #expect(columns.shown == [.name, .dateModified, .size, .kind])
        #expect(columns.extras.isEmpty)
    }

    @Test func normalizationKeepsNameFirstAndShown() {
        let saved: [FileListColumns.Column] = [
            .init(id: .size, isShown: true, width: 90),
            .init(id: .name, isShown: false, width: 300),
            .init(id: .size, isShown: false, width: 10), // duplicate: first wins
            .init(id: .tags, isShown: true, width: 120),
        ]
        let columns = FileListColumns(saved)
        #expect(columns.columns.prefix(3).map(\.id) == [.name, .size, .tags])
        #expect(columns.columns.first == .init(id: .name, isShown: true, width: 300))
        #expect(columns.columns[1].width == 90)
        // Missing columns follow with their defaults.
        #expect(Set(columns.columns.map(\.id)) == Set(FileColumn.allCases))
        #expect(columns.columns.count == FileColumn.allCases.count)
        #expect(columns.shown == [.name, .size, .tags, .dateModified, .kind])
    }

    @Test func decodingDropsUnknownIds() throws {
        let json = #"[{"id":"kind","isShown":true,"width":100},{"id":"colour","isShown":true,"width":50},{"id":"name","isShown":true,"width":200}]"#
        let columns = try JSONDecoder().decode(FileListColumns.self, from: Data(json.utf8))
        #expect(columns.columns.prefix(2).map(\.id) == [.name, .kind])
        #expect(columns.columns.count == FileColumn.allCases.count)
    }

    @Test func editsAndExtras() {
        var columns = FileListColumns()
        columns.setShown(false, for: .name) // ignored
        columns.setShown(true, for: .comment)
        columns.setShown(true, for: .dateAdded)
        columns.setShown(false, for: .size)
        columns.setWidth(222, for: .kind)
        #expect(columns.shown == [.name, .dateModified, .dateAdded, .kind, .comment])
        #expect(columns.extras == [.comment])
        #expect(columns.columns.first { $0.id == .kind }?.width == 222)

        columns.reorder([.kind, .name, .comment])  // the rest keep their order and state
        #expect(columns.shown == [.name, .kind, .comment, .dateModified, .dateAdded])
    }

    @Test func sortFallsBackToNameWhenItsColumnIsHidden() {
        var columns = FileListColumns()
        let bySize = FileSortDescriptor(key: .size, ascending: false)
        #expect(columns.applicableSort(bySize) == bySize)
        columns.setShown(false, for: .size)
        #expect(columns.applicableSort(bySize) == FileSortDescriptor())
        #expect(columns.applicableSort(FileSortDescriptor(key: .dateAdded)) == FileSortDescriptor())
    }

    @Test func sortKeysMapToTheirColumns() {
        for key in FileSortKey.allCases { #expect(key.column.sortKey == key) }
        #expect(FileColumn.tags.sortKey == nil)
    }
}

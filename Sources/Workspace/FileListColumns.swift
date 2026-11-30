import Foundation

/// A file list column. Name is always shown; the others are toggled from the header's context menu
/// or Settings ▸ Columns. Raw values are persisted (`FileListColumns`), never rename them.
enum FileColumn: String, Codable, CaseIterable, Sendable {
    case name, dateModified, dateCreated, dateAdded, lastOpenedDate, size, kind, version, tags, comment

    var title: String {
        switch self {
        case .name: "Name"
        case .dateModified: "Date Modified"
        case .dateCreated: "Date Created"
        case .dateAdded: "Date Added"
        case .lastOpenedDate: "Date Last Opened"
        case .size: "Size"
        case .kind: "Kind"
        case .version: "Version"
        case .tags: "Tags"
        case .comment: "Comments"
        }
    }

    var defaultWidth: Double {
        switch self {
        case .name: 280
        case .dateModified, .dateCreated, .dateAdded, .lastOpenedDate: 170
        case .size, .version: 80
        case .kind: 140
        case .tags: 120
        case .comment: 200
        }
    }

    var isShownByDefault: Bool { [.name, .dateModified, .size, .kind].contains(self) }

    /// Nil for columns the list can't be sorted by.
    var sortKey: FileSortKey? { FileSortKey.allCases.first { $0.column == self } }

    /// The costly `FileItem` field the column shows, loaded only while it's shown.
    var extra: FileItem.Extra? {
        switch self {
        case .lastOpenedDate: .lastOpenedDate
        case .version: .version
        case .comment: .comment
        case .name, .dateModified, .dateCreated, .dateAdded, .size, .kind, .tags: nil
        }
    }
}

/// Which file list columns show, in what order and how wide: one app-wide setting (`AppSettings`)
/// applied to both panes. Always lists every column exactly once, with Name first and shown;
/// `init` normalizes saved values to that (unknown ids are dropped when decoding).
struct FileListColumns: Codable, Equatable, Sendable {
    struct Column: Codable, Equatable, Sendable {
        var id: FileColumn
        var isShown: Bool
        var width: Double
    }

    private(set) var columns: [Column]

    /// Duplicates dropped, missing columns appended with their defaults, Name moved first and shown.
    init(_ saved: [Column] = []) {
        var columns: [Column] = []
        for column in saved where !columns.contains(where: { $0.id == column.id }) {
            columns.append(column)
        }
        for id in FileColumn.allCases where !columns.contains(where: { $0.id == id }) {
            columns.append(Column(id: id, isShown: id.isShownByDefault, width: id.defaultWidth))
        }
        let nameIndex = columns.firstIndex { $0.id == .name } ?? 0
        var name = columns.remove(at: nameIndex)
        name.isShown = true
        self.columns = [name] + columns
    }

    var shown: [FileColumn] { columns.filter(\.isShown).map(\.id) }

    func isShown(_ id: FileColumn) -> Bool { columns.contains { $0.id == id && $0.isShown } }

    /// The costly fields the shown columns need (`DirectoryLoader` reads only these).
    var extras: Set<FileItem.Extra> { Set(shown.compactMap(\.extra)) }

    /// Name can't be hidden.
    mutating func setShown(_ isShown: Bool, for id: FileColumn) {
        guard id != .name, let index = columns.firstIndex(where: { $0.id == id }) else { return }
        columns[index].isShown = isShown
    }

    mutating func setWidth(_ width: Double, for id: FileColumn) {
        guard let index = columns.firstIndex(where: { $0.id == id }) else { return }
        columns[index].width = width
    }

    /// Puts the columns in `order` (as the table shows them after a drag), normalized; columns
    /// missing from `order` follow in their current order, keeping their state.
    mutating func reorder(_ order: [FileColumn]) {
        self = FileListColumns(order.compactMap { id in columns.first { $0.id == id } } + columns)
    }

    /// `sort` if its column is shown, else by Name (a list can't stay sorted by a column it doesn't show).
    func applicableSort(_ sort: FileSortDescriptor) -> FileSortDescriptor {
        isShown(sort.key.column) ? sort : FileSortDescriptor()
    }

    // Saved as the plain column array; entries with ids this version doesn't know are skipped.
    init(from decoder: any Decoder) throws {
        let saved = try decoder.singleValueContainer().decode([SavedColumn].self)
        self.init(saved.compactMap { saved in
            FileColumn(rawValue: saved.id).map { Column(id: $0, isShown: saved.isShown, width: saved.width) }
        })
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(columns)
    }

    private struct SavedColumn: Decodable {
        let id: String
        let isShown: Bool
        let width: Double
    }
}

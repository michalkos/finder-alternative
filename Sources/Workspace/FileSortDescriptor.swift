import Foundation

/// Column a pane is sorted by: the sortable `FileColumn`s (raw values are persisted in sessions).
enum FileSortKey: String, Codable, Sendable, CaseIterable {
    case name, dateModified, dateCreated, dateAdded, lastOpenedDate, size, kind

    var column: FileColumn {
        switch self {
        case .name: .name
        case .dateModified: .dateModified
        case .dateCreated: .dateCreated
        case .dateAdded: .dateAdded
        case .lastOpenedDate: .lastOpenedDate
        case .size: .size
        case .kind: .kind
        }
    }

    /// Sort By menu title (the column's).
    var title: String { column.title }
}

/// How a pane orders its items: folders always first (Finder's "keep folders on top"),
/// then by `key` in the given direction, ties broken by natural name order.
struct FileSortDescriptor: Codable, Hashable, Sendable {
    var key: FileSortKey = .name
    var ascending = true

    /// `items` in this order. Names are compared with `NaturalOrder` (Finder's order without
    /// `localizedStandardCompare`'s per-call bridging and locale lookup) and kinds by their rank among
    /// the (few) distinct kinds. (Sorting on several cores doesn't help: name comparisons serialize on
    /// the locale's collator.)
    func sorted(_ items: some Collection<FileItem>) -> [FileItem] {
        let items = Array(items)
        guard items.count > 1 else { return items }
        let isBefore = comparator(for: items)
        return items.indices.sorted(by: isBefore).map { items[$0] }
    }

    /// Merges `additions` into `existing` (already sorted by `self`), returning all items in `self`'s order.
    /// Equivalent to `sorted(existing + additions)` (preserving relative order on ties), but only sorts
    /// `additions` and merges in linear time.
    func merging(_ additions: [FileItem], into existing: [FileItem]) -> [FileItem] {
        guard !existing.isEmpty else { return sorted(additions) }
        guard !additions.isEmpty else { return existing }
        let split = existing.count
        var combined: [FileItem] = []
        combined.reserveCapacity(split + additions.count)
        combined.append(contentsOf: existing)
        combined.append(contentsOf: additions)
        let isBefore = comparator(for: combined)
        let tail = (split..<combined.count).sorted(by: isBefore)
        var merged: [FileItem] = []
        merged.reserveCapacity(combined.count)
        var i = 0, j = 0
        while i < split, j < tail.count {
            if isBefore(tail[j], i) {
                merged.append(combined[tail[j]])
                j += 1
            } else {
                merged.append(combined[i])
                i += 1
            }
        }
        while i < split {
            merged.append(combined[i])
            i += 1
        }
        while j < tail.count {
            merged.append(combined[tail[j]])
            j += 1
        }
        return merged
    }

    /// `sorted(_:)` off the main actor.
    @concurrent func sortedInBackground(_ items: [FileItem]) async -> [FileItem] {
        sorted(items)
    }

    /// Strict weak ordering over indices of `items` for `self`.
    private func comparator(for items: [FileItem]) -> (Int, Int) -> Bool {
        let natural = NaturalOrder(items.map { $0.name })
        let primary: (Int, Int) -> ComparisonResult
        switch key {
        case .name: primary = natural.compare
        case .kind:
            let kindRank = Self.kindRanks(of: items)
            primary = { Self.compare(kindRank[$0], kindRank[$1]) }
        case .dateModified: primary = { Self.compare(items[$0].modificationDate, items[$1].modificationDate) }
        case .dateCreated: primary = { Self.compare(items[$0].creationDate, items[$1].creationDate) }
        case .dateAdded: primary = { Self.compare(items[$0].dateAdded, items[$1].dateAdded) }
        case .lastOpenedDate: primary = { Self.compare(items[$0].lastOpenedDate, items[$1].lastOpenedDate) }
        case .size: primary = { Self.compare(items[$0].size, items[$1].size) }
        }
        let increasing: ComparisonResult = ascending ? .orderedAscending : .orderedDescending
        let isFolder = items.map { $0.isFolder }
        return { a, b in
            if isFolder[a] != isFolder[b] { return isFolder[a] }
            let result = primary(a, b)
            if result != .orderedSame { return result == increasing }
            return key != .name && natural.compare(a, b) == .orderedAscending
        }
    }

    /// Each item's kind's position among the distinct kinds in natural order.
    private static func kindRanks(of items: [FileItem]) -> [Int] {
        let kinds = Set(items.lazy.map(\.kind)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let rank = Dictionary(uniqueKeysWithValues: kinds.enumerated().map { ($1, $0) })
        return items.map { rank[$0.kind] ?? 0 }
    }

    /// Missing values sort before present ones.
    private static func compare<T: Comparable>(_ a: T?, _ b: T?) -> ComparisonResult {
        switch (a, b) {
        case let (a?, b?): a < b ? .orderedAscending : (a > b ? .orderedDescending : .orderedSame)
        case (nil, nil): .orderedSame
        case (nil, _): .orderedAscending
        case (_, nil): .orderedDescending
        }
    }
}

/// Natural (Finder) order of a list of names, compared by index: `localizedStandardCompare`'s comparison
/// (the same CFString options and current locale), with each name converted to a `CFString` once and the
/// locale looked up once. Bridging and the locale lookup are most of what a `localizedStandardCompare`
/// call costs, and sorting 50k names makes ~800k of them.
struct NaturalOrder {
    private let names: [CFString]
    private let locale = CFLocaleCopyCurrent()
    private static let options: CFStringCompareFlags = [
        .compareCaseInsensitive, .compareNonliteral, .compareLocalized, .compareNumerically, .compareWidthInsensitive,
        .compareForcedOrdering,
    ]

    init(_ names: [String]) {
        // A native CFString (not a bridged Swift string) keeps CF on its fast path.
        self.names = names.map { $0.withCString { CFStringCreateWithCString(nil, $0, CFStringBuiltInEncodings.UTF8.rawValue) } ?? "" as CFString }
    }

    func compare(_ a: Int, _ b: Int) -> ComparisonResult {
        let result = CFStringCompareWithOptionsAndLocale(names[a], names[b], CFRange(location: 0, length: CFStringGetLength(names[a])), Self.options, locale)
        return ComparisonResult(rawValue: result.rawValue) ?? .orderedSame
    }
}

extension Collection<FileItem> {
    func sorted(by descriptor: FileSortDescriptor) -> [FileItem] {
        descriptor.sorted(self)
    }
}

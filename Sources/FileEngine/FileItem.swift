import Foundation

/// One entry of a directory listing, captured once by `DirectoryLoader` so UI code never does per-row I/O.
struct FileItem: Sendable, Hashable, Identifiable {
    let url: URL
    let name: String
    /// True for any directory on disk, including packages (`.app`, `.bundle`, …).
    let isDirectory: Bool
    let isPackage: Bool
    /// Logical file size in bytes; `nil` for directories.
    let size: Int?
    let modificationDate: Date?
    let isHidden: Bool
    /// Localized type description, e.g. "Folder", "PDF document".
    let kind: String
    var isSymbolicLink = false
    var creationDate: Date? = nil
    /// When the item was put into its folder.
    var dateAdded: Date? = nil
    var tags: [String] = []
    // Extras: only filled when the loader was asked for them (see `Extra`).
    var lastOpenedDate: Date? = nil
    var version: String? = nil
    /// Spotlight (Finder) comment.
    var comment: String? = nil

    var id: URL { url }

    /// The synthesized comparison, but with the URL last and compared as `NSURL`: Swift's `URL ==` bridges
    /// both URLs' strings on every call (~0.7µs), and listings of 50k items are compared on every live
    /// update. Keep it in sync with the stored properties.
    static func == (a: FileItem, b: FileItem) -> Bool {
        a.name == b.name && a.isDirectory == b.isDirectory && a.isPackage == b.isPackage && a.size == b.size
            && a.modificationDate == b.modificationDate && a.isHidden == b.isHidden && a.kind == b.kind
            && a.isSymbolicLink == b.isSymbolicLink
            && a.creationDate == b.creationDate && a.dateAdded == b.dateAdded && a.tags == b.tags
            && a.lastOpenedDate == b.lastOpenedDate && a.version == b.version && a.comment == b.comment
            && (a.url as NSURL).isEqual(b.url as NSURL)
    }

    /// True for a directory entry that can be browsed directly. Packages behave like files.
    var isFolder: Bool { isDirectory && !isPackage }

    /// Resolves links at open time so retargeted links follow their current destination.
    /// Broken and circular links have no open target.
    @concurrent
    static func resolveOpenTargets(_ items: [FileItem]) async -> [(url: URL, isFolder: Bool)] {
        items.compactMap { item in
            guard item.isSymbolicLink else { return (item.url, item.isFolder) }
            guard let path = realpath(item.url.path, nil) else { return nil }
            defer { free(path) }
            let url = URL(filePath: String(cString: path))
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) else { return nil }
            return (url, values.isDirectory == true && values.isPackage != true)
        }
    }

    /// Fields that cost a Spotlight lookup per item, so
    /// `DirectoryLoader` reads them only when asked, i.e. while their file list column is shown.
    enum Extra: CaseIterable, Sendable {
        case lastOpenedDate, version, comment
    }
}

/// Tests items for membership in a set of URLs (a selection) cheaply: names rule out almost every item
/// before a URL is hashed, which costs far more. Selections are matched against every listed item (50k in a
/// big folder) on each live update.
struct FileItemMatcher {
    let urls: Set<URL>
    /// Few names are compared directly: cheaper than hashing each item's name.
    private let fewNames: [String]?
    private let names: Set<String>

    init(_ urls: Set<URL>) {
        self.urls = urls
        // Native strings: a bridged one is compared through Foundation, ~50x slower.
        let names = urls.map { var name = $0.lastPathComponent; name.makeContiguousUTF8(); return name }
        fewNames = names.count <= 8 ? names : nil
        self.names = fewNames == nil ? Set(names) : []
    }

    func contains(_ item: FileItem) -> Bool {
        (fewNames?.contains(item.name) ?? names.contains(item.name)) && urls.contains(item.url)
    }
}

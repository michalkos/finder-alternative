import Foundation

/// Where an external open request (`open -a FinderAlt <paths>`, Dock drops, other apps) lands in
/// the active pane.
///
/// Rule: the first existing URL decides. A folder is opened (unless `revealingFolders`, as for
/// "Show in Finder"). A file or package is revealed: its parent is opened and every requested item
/// in that same parent is selected. Other URLs (in other folders, missing, non-file) are ignored.
struct OpenRequest: Equatable {
    enum ItemKind { case folder, package, file }

    var folder: URL
    var selection: Set<URL>

    /// Folder opens carry no selected items. A reveal always selects at least its first usable URL.
    var opensFolder: Bool { selection.isEmpty }

    /// `kind` returns nil for items that don't exist. Nil when no URL is usable.
    init?(urls: [URL], revealingFolders: Bool = false, kind: (URL) -> ItemKind?) {
        let items = urls.filter(\.isFileURL).compactMap { url in
            kind(url).map { (url: url, kind: $0) }
        }
        guard let first = items.first else { return nil }
        guard first.kind != .folder || revealingFolders else {
            self.init(folder: first.url, selection: [])
            return
        }
        let parent = first.url.deletingLastPathComponent()
        // Rebuilt from the parent so they equal the URLs the directory listing produces
        // (directories, including packages, carry a trailing slash there).
        let selection = items
            .filter { $0.url.deletingLastPathComponent().path == parent.path }
            .map { parent.appending(path: $0.url.lastPathComponent, directoryHint: $0.kind == .file ? .notDirectory : .isDirectory) }
        self.init(folder: parent, selection: Set(selection))
    }

    init(folder: URL, selection: Set<URL>) {
        self.folder = folder
        self.selection = selection
    }

    /// `url` with its parent folder's symlinks and `..` resolved (`/tmp/x` → `/private/tmp/x`), keeping the
    /// item itself as given. Directory listings report canonical parents, so the selection
    /// only matches the listed URLs after this. (`standardizedFileURL` would strip `/private` again.)
    static func resolvingParentSymlinks(_ url: URL) -> URL {
        guard url.isFileURL, url.path != "/", let real = realpath(url.deletingLastPathComponent().path, nil) else { return url }
        defer { free(real) }
        return URL(filePath: String(cString: real), directoryHint: .isDirectory)
            .appending(path: url.lastPathComponent, directoryHint: url.hasDirectoryPath ? .isDirectory : .notDirectory)
    }

    /// The file URL for a path typed into Go to Folder: trims whitespace and surrounding quotes, expands
    /// `~`, accepts `file://` URLs, resolves relative paths against `base` (`..` and `.` included).
    /// Nil for empty input. Doesn't check that the item exists.
    static func typedURL(_ input: String, relativeTo base: URL) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count >= 2, let first = text.first, first == text.last, first == "\"" || first == "'" {
            text = String(text.dropFirst().dropLast())
        }
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("file://") { return URL(string: text)?.standardizedFileURL }
        let path = (text as NSString).expandingTildeInPath
        return URL(filePath: path, relativeTo: path.hasPrefix("/") ? nil : base).absoluteURL.standardizedFileURL
    }

    /// Reads the item's kind from disk; nil if it doesn't exist.
    static func diskKind(of url: URL) -> ItemKind? {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) else { return nil }
        if values.isPackage == true { return .package }
        return values.isDirectory == true ? .folder : .file
    }

    /// The file URLs in the direct object of an Apple Event: one file descriptor or a list of them
    /// (aliases, bookmarks and file URLs all coerce). Used for the reveal event ('misc'/'mvis')
    /// that "Show in Finder" sends to the default file viewer.
    static func fileURLs(inDirectObjectOf event: NSAppleEventDescriptor) -> [URL] {
        guard let object = event.paramDescriptor(forKeyword: keyDirectObject) else { return [] }
        guard object.descriptorType == typeAEList else { return object.fileURLValue.map { [$0] } ?? [] }
        return (0..<object.numberOfItems).compactMap { object.atIndex($0 + 1)?.fileURLValue }
    }
}

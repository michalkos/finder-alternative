import Foundation

/// What a pane shows: a folder on disk, or a virtual folder: every file with a Finder tag, or the
/// recursive name-search results under a folder. Virtual folders are read-only (nothing can be
/// created, pasted or dropped into them); their items are ordinary files, so operations on them still work.
enum PaneLocation: Hashable, Codable, Sendable {
    case folder(URL)
    case tag(String)
    /// Items under `root` (at any depth) whose name contains `query`.
    case search(query: String, root: URL)

    /// The folder on disk; nil for virtual folders.
    var folderURL: URL? {
        if case .folder(let url) = self { url } else { nil }
    }

    /// The on-disk folder the location depends on: the folder itself or a search's root; nil for tags.
    var baseFolder: URL? {
        switch self {
        case .folder(let url), .search(_, let url): url
        case .tag: nil
        }
    }

    /// Same place: folders compare by standardized path (so a trailing slash doesn't matter), tags by
    /// name, searches by query and root path.
    func isSame(as other: PaneLocation) -> Bool {
        switch (self, other) {
        case (.folder(let a), .folder(let b)): a.standardizedFileURL.path == b.standardizedFileURL.path
        case (.tag(let a), .tag(let b)): a == b
        case (.search(let q1, let a), .search(let q2, let b)): q1 == q2 && a.standardizedFileURL.path == b.standardizedFileURL.path
        default: false
        }
    }
}

import Foundation

/// The last `capacity` distinct folders visited in either pane, most recent first: the sidebar's
/// Recent Folders section. A plain value so it's tested without UI; `SidebarStore` owns it and the
/// session persists it.
struct RecentFolders: Codable, Equatable, Sendable {
    static let capacity = 15

    private(set) var urls: [URL] = []

    /// Puts `url` first. A folder already listed (same standardized path) moves to the front
    /// instead of appearing twice; beyond `capacity` the oldest entry drops off.
    mutating func record(_ url: URL) {
        let url = URL(filePath: url.standardizedFileURL.path, directoryHint: .isDirectory)
        urls.removeAll { $0.path == url.path }
        urls.insert(url, at: 0)
        if urls.count > Self.capacity { urls.removeLast(urls.count - Self.capacity) }
    }
}

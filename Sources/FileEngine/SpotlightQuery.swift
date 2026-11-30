import Foundation

/// A live Spotlight (`NSMetadataQuery`) search of the local computer, run on the main run loop
/// (Spotlight gathers in the background). `onChange` gets the query after the initial gather and
/// after every live update, with updates paused while it reads `results` / `valueLists`.
/// The query stops when this object is deallocated.
@MainActor
final class SpotlightQuery {
    private let query = NSMetadataQuery()
    private var observers: [any NSObjectProtocol] = []

    /// `valueListAttributes`: attributes whose distinct values (with counts) `query.valueLists` collects.
    init(
        predicate: NSPredicate, valueListAttributes: [String] = [],
        onChange: @escaping @MainActor (NSMetadataQuery) -> Void
    ) {
        query.predicate = predicate
        query.searchScopes = [NSMetadataQueryLocalComputerScope]
        query.valueListAttributes = valueListAttributes
        observers = [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate].map { name in
            NotificationCenter.default.addObserver(forName: name, object: query, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let query = self?.query else { return }
                    query.disableUpdates()
                    onChange(query)
                    query.enableUpdates()
                }
            }
        }
        query.start()
    }

    isolated deinit {
        query.stop()
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    /// The Spotlight attribute holding a file's Finder tag names (no colors).
    static let userTagsAttribute = "kMDItemUserTags"

    /// Files carrying the tag `name` (exact name).
    static func files(taggedWith name: String) -> NSPredicate {
        NSPredicate(format: "%K == %@", userTagsAttribute, name)
    }

    /// Files carrying any tag.
    static func anyTaggedFile() -> NSPredicate {
        NSPredicate(format: "%K LIKE '*'", userTagsAttribute)
    }

    /// File URLs of the query's current results.
    static func fileURLs(of query: NSMetadataQuery) -> [URL] {
        query.results.compactMap { result in
            ((result as? NSMetadataItem)?.value(forAttribute: NSMetadataItemPathKey) as? String).map { URL(filePath: $0) }
        }
    }
}

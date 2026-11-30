import CoreServices
import Foundation

/// Why a folder couldn't be listed.
enum DirectoryLoadError: Error, Equatable {
    case notFound
    case permissionDenied
    case notADirectory
    case other(String)
}

/// Lists a folder's immediate children (or reads given URLs, `items(at:)`, or searches a folder tree,
/// `search(_:in:includeHidden:limit:)`) off the main actor.
///
/// Throws `DirectoryLoadError` for filesystem failures and `CancellationError` when the calling
/// task is cancelled (e.g. a pane navigated elsewhere before the load finished).
/// `extras` picks the costly `FileItem` fields to read too (Spotlight's last opened date, version and
/// comment); the others, tags included (the list shows their colors), are always filled.
struct DirectoryLoader: Sendable {
    private static let keys: Set<URLResourceKey> = [
        .nameKey, .isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey,
        .creationDateKey, .addedToDirectoryDateKey, .isHiddenKey, .isAliasFileKey, .isSymbolicLinkKey, .isVolumeKey,
        .tagNamesKey,
    ]

    @concurrent
    func load(_ folder: URL, includeHidden: Bool = false, extras: Set<FileItem.Extra> = []) async throws -> [FileItem] {
        try Task.checkCancellation()
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: Array(Self.keys),
                options: includeHidden ? [] : [.skipsHiddenFiles]
            )
        } catch {
            throw Self.loadError(from: error)
        }
        return try Self.items(at: urls, extras: extras)
    }

    /// `FileItem`s for arbitrary file URLs (e.g. Spotlight results), in the given order. Entries that
    /// can't be read (vanished since) are skipped.
    @concurrent
    func items(at urls: [URL], extras: Set<FileItem.Extra> = []) async throws -> [FileItem] {
        try Self.items(at: urls, extras: extras)
    }

    /// Big lists are read in chunks on all cores (reading 50k prefetched entries takes ~300ms on one).
    private static func items(at urls: [URL], extras: Set<FileItem.Extra>) throws -> [FileItem] {
        try Task.checkCancellation()
        let chunkCount = urls.count < 2000 ? 1 : min(ProcessInfo.processInfo.activeProcessorCount, 8)
        // Each chunk writes only its own slot.
        nonisolated(unsafe) let chunks = UnsafeMutableBufferPointer<[FileItem]>.allocate(capacity: chunkCount)
        chunks.initialize(repeating: [])
        defer {
            _ = chunks.deinitialize()
            chunks.deallocate()
        }
        DispatchQueue.concurrentPerform(iterations: chunkCount) { chunk in
            var kinds = KindCache()
            var items: [FileItem] = []
            let range = (chunk * urls.count / chunkCount)..<((chunk + 1) * urls.count / chunkCount)
            items.reserveCapacity(range.count)
            for url in urls[range] {
                // Prefetched by contentsOfDirectory for listings; an entry that vanished mid-listing is skipped.
                if let item = item(at: url, extras: extras, kinds: &kinds) { items.append(item) }
            }
            chunks[chunk] = items
        }
        try Task.checkCancellation()
        return Array(chunks.joined())
    }

    /// What `search` needs per entry to decide whether to descend into it.
    private static let walkKeys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey]

    private static func item(at url: URL, extras: Set<FileItem.Extra>, kinds: inout KindCache) -> FileItem? {
        guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
        let isDirectory = values.isDirectory ?? false
        let isPackage = values.isPackage ?? false
        let isSymbolicLink = values.isSymbolicLink ?? false
        let isSpecial = isSymbolicLink || values.isAliasFile == true || values.isVolume == true
        // Native, not a bridged `NSString`: names are hashed and compared over whole listings (sorts, updates).
        var name = values.name ?? url.lastPathComponent
        name.makeContiguousUTF8()
        var item = FileItem(
            url: url,
            name: name,
            isDirectory: isDirectory,
            isPackage: isPackage,
            size: isDirectory ? nil : values.fileSize,
            modificationDate: values.contentModificationDate,
            isHidden: values.isHidden ?? false,
            kind: kinds.kind(of: url, isDirectory: isDirectory, isPackage: isPackage, isSpecial: isSpecial),
            isSymbolicLink: isSymbolicLink,
            creationDate: values.creationDate,
            dateAdded: values.addedToDirectoryDate,
            tags: values.tagNames ?? []
        )
        // One Spotlight lookup per item, only when a Spotlight-backed field is wanted (nil on unindexed volumes).
        if !extras.isDisjoint(with: [.lastOpenedDate, .version, .comment]), let metadata = MDItemCreateWithURL(nil, url as CFURL) {
            func value<T>(_ key: CFString, _ extra: FileItem.Extra) -> T? {
                extras.contains(extra) ? MDItemCopyAttribute(metadata, key) as? T : nil
            }
            item.lastOpenedDate = value(kMDItemLastUsedDate, .lastOpenedDate)
            item.version = value(kMDItemVersion, .version)
            item.comment = value(kMDItemFinderComment, .comment)
        }
        return item
    }

    /// Recursive name search: every item under `root` (any depth, `root` excluded) whose name contains
    /// `query` case- and diacritic-insensitively (like the inline filter), streamed in batches as the
    /// tree is walked breadth-first (the folder's own matches first, as an immediate batch; then at most
    /// one batch per `batchInterval`), stopping after `limit` matches.
    /// Package contents aren't searched; hidden items and everything inside hidden folders only with
    /// `includeHidden`; unreadable subfolders and symlinked folders are skipped. Fails with
    /// `DirectoryLoadError` if `root` can't be read. Cancelling the consuming task stops the walk.
    func search(
        _ query: String, in root: URL, includeHidden: Bool = false, extras: Set<FileItem.Extra> = [], limit: Int = .max,
        batchInterval: Duration = .milliseconds(100)
    ) -> AsyncThrowingStream<[FileItem], any Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: [FileItem].self)
        let walk = Task.detached(priority: .userInitiated) {
            do {
                try Self.walk(
                    root, matching: query, includeHidden: includeHidden, extras: extras, limit: limit, batchInterval: batchInterval
                ) {
                    continuation.yield($0)
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in walk.cancel() }
        return stream
    }

    /// Synchronous body of `search`, run on a detached task (blocking filesystem calls throughout).
    private static func walk(
        _ root: URL, matching query: String, includeHidden: Bool, extras: Set<FileItem.Extra>, limit: Int, batchInterval: Duration,
        yield: ([FileItem]) -> Void
    ) throws {
        // Follows a symlinked root like `load` does (e.g. a pane at /tmp or a symlinked folder);
        // resource values don't.
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory) else { throw DirectoryLoadError.notFound }
        guard isDirectory.boolValue else { throw DirectoryLoadError.notADirectory }
        let root = root.resolvingSymlinksInPath()
        let options: FileManager.DirectoryEnumerationOptions = includeHidden ? [] : [.skipsHiddenFiles]
        var kinds = KindCache()

        let clock = ContinuousClock()
        var batch: [FileItem] = []
        var found = 0
        var lastYield = clock.now
        func flush() {
            guard !batch.isEmpty else { return }
            yield(batch)
            batch.removeAll()
            lastYield = clock.now
        }

        // Breadth-first, one depth level at a time, so the folder's own matches (and then shallower
        // ones) arrive first; memory is bounded by the widest level, not the whole tree.
        var level = [root]
        var isRootLevel = true
        while !level.isEmpty {
            var nextLevel: [URL] = []
            for folder in level {
                try Task.checkCancellation()
                let children: [URL]
                do {
                    children = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(walkKeys), options: options)
                } catch {
                    if isRootLevel { throw loadError(from: error) }
                    continue // skip unreadable subfolders
                }
                for url in children {
                    if url.lastPathComponent.localizedStandardContains(query), let item = item(at: url, extras: extras, kinds: &kinds) {
                        batch.append(item)
                        found += 1
                        if found >= limit { return flush() }
                    }
                    // Symlinks report isDirectory false, so symlinked folders aren't followed.
                    let values = try? url.resourceValues(forKeys: walkKeys)
                    if values?.isDirectory == true, values?.isPackage != true { nextLevel.append(url) }
                    if !batch.isEmpty, clock.now - lastYield >= batchInterval { flush() }
                }
            }
            if isRootLevel { flush() } // the folder's own matches show right away
            isRootLevel = false
            level = nextLevel
        }
        try Task.checkCancellation()
        flush()
    }

    /// Kind strings ("Folder", "PDF document") for one listing. LaunchServices' per-file lookup
    /// (`localizedTypeDescriptionKey`) is most of a big folder's listing time (≈1.9 of 2.2s for 50k files),
    /// and the kind follows from the extension (and folder/package/file) for all but extensionless files,
    /// aliases, symlinks and volumes (`isSpecial`), so it's looked up once per extension and reused for the
    /// rest; those others are looked up each.
    struct KindCache {
        private var kinds: [String: String] = [:]
        /// Lookups done (tests check the cache is used).
        private(set) var lookups = 0

        mutating func kind(of url: URL, isDirectory: Bool, isPackage: Bool, isSpecial: Bool) -> String {
            let ext = url.pathExtension.lowercased()
            guard !isSpecial, isDirectory || !ext.isEmpty else { return lookUp(url) }
            let key = "\(isPackage ? "p" : isDirectory ? "d" : "f").\(ext)"
            if let kind = kinds[key] { return kind }
            let kind = lookUp(url)
            kinds[key] = kind
            return kind
        }

        private mutating func lookUp(_ url: URL) -> String {
            lookups += 1
            var kind = (try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey]))?.localizedTypeDescription ?? ""
            kind.makeContiguousUTF8()
            return kind
        }
    }

    private static func loadError(from error: any Error) -> DirectoryLoadError {
        let nsError = error as NSError
        let posix = (nsError.userInfo[NSUnderlyingErrorKey] as? NSError)
            .flatMap { $0.domain == NSPOSIXErrorDomain ? POSIXErrorCode(rawValue: Int32($0.code)) : nil }
        switch posix {
        case .ENOENT: return .notFound
        case .EACCES, .EPERM: return .permissionDenied
        case .ENOTDIR: return .notADirectory
        default:
            switch nsError.code {
            case NSFileReadNoSuchFileError: return .notFound
            case NSFileReadNoPermissionError: return .permissionDenied
            default: return .other(nsError.localizedDescription)
            }
        }
    }
}

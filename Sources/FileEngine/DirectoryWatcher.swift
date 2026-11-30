import AppKit
import CoreServices
import Foundation

/// Calls `onChange` on the main actor with the watched folders whose direct contents changed: the
/// folder it was created for, plus any subfolders added with `watch(_:)` (a list's expanded folders,
/// served by the same recursive stream). The main folder also counts as changed when it (or one of
/// its ancestors) is moved, deleted or unmounted. FSEvents coalesces bursts (`latency`), so a
/// `git checkout` produces a handful of calls, not thousands. FSEvents doesn't tell a stream rooted
/// inside a volume that the volume was unmounted, so any unmount reports every watched folder (the
/// pane then finds its folder missing and walks up).
///
/// Watching stops when the watcher is deallocated.
@MainActor
final class DirectoryWatcher {
    /// Canonical path → the URL it was watched as (reported back to `onChange` as given).
    private var folders: [String: URL]
    private let onChange: @MainActor (Set<URL>) -> Void
    private var stream: FSEventStreamRef?
    private var unmountObserver: (any NSObjectProtocol)?

    init(url: URL, latency: TimeInterval = 0.15, onChange: @escaping @MainActor (Set<URL>) -> Void) {
        let path = Self.canonicalPath(of: url)
        folders = [path: url]
        self.onChange = onChange

        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            let watcher = Unmanaged<DirectoryWatcher>.fromOpaque(info!).takeUnretainedValue()
            let paths = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            let flags = Array(UnsafeBufferPointer(start: flags, count: count))
            MainActor.assumeIsolated {
                var changed = Set<URL>()
                for (path, flags) in zip(paths, flags) {
                    changed.formUnion(DirectoryWatcher.changedFolders(path: path, flags: flags, in: watcher.folders))
                }
                if !changed.isEmpty { watcher.onChange(changed) }
            }
        }
        stream = FSEventStreamCreate(
            nil, callback, &context, [path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
        )
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            FSEventStreamStart(stream)
        }
        unmountObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.onChange(Set(self.folders.values))
            }
        }
    }

    isolated deinit {
        if let unmountObserver { NSWorkspace.shared.notificationCenter.removeObserver(unmountObserver) }
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    /// Also reports changes to `subfolder`, a folder inside the watched one.
    func watch(_ subfolder: URL) {
        folders[Self.canonicalPath(of: subfolder)] = subfolder
    }

    func unwatch(_ subfolder: URL) {
        guard let index = folders.firstIndex(where: { $0.value == subfolder }) else { return }
        folders.remove(at: index)
    }

    /// The watched folders (canonical path → URL) an event reports as changed. FSEvents watches
    /// recursively; directory-level events name the folder whose entries changed, so only events for
    /// a watched folder itself count. Root changes (the folder or an ancestor moved/deleted), unmounts
    /// and dropped-event rescans count for all of them.
    nonisolated static func changedFolders(path: String, flags: FSEventStreamEventFlags, in folders: [String: URL]) -> [URL] {
        let always = kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagUnmount | kFSEventStreamEventFlagMustScanSubDirs
        if flags & FSEventStreamEventFlags(always) != 0 { return Array(folders.values) }
        return folders[normalized(path)].map { [$0] } ?? []
    }

    /// FSEvents reports canonical paths (`/private/tmp`, not `/tmp`). `realpath`, unlike
    /// `resolvingSymlinksInPath`, keeps the `/private` prefix.
    private nonisolated static func canonicalPath(of url: URL) -> String {
        normalized(realpath(url.path, nil).map { resolved in
            defer { free(resolved) }
            return String(cString: resolved)
        } ?? url.path)
    }

    private nonisolated static func normalized(_ path: String) -> String {
        path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}

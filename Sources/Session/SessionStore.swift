import Foundation
import os

/// Reads and writes the `SessionSnapshot` as JSON in `directory` (default: Application Support/<bundle id>).
///
/// Usage: `load()` once at launch; `scheduleSave(_:)` on every state change (debounced, the latest
/// snapshot wins); `flush()` in `applicationWillTerminate` to write a pending save synchronously.
/// The file is tiny, so encoding and the atomic write run on the main actor.
@MainActor
final class SessionStore {
    let fileURL: URL
    var backupURL: URL { fileURL.appendingPathExtension("bak") }

    private let debounce: Duration
    private var pending: SessionSnapshot?
    /// The scheduled debounced write; exposed so tests can await it.
    private(set) var saveTask: Task<Void, Never>?

    init(directory: URL = SessionStore.defaultDirectory, debounce: Duration = .seconds(1)) {
        fileURL = directory.appending(path: "session.json")
        self.debounce = debounce
    }

    nonisolated static var defaultDirectory: URL {
        URL.applicationSupportDirectory.appending(
            path: Bundle.main.bundleIdentifier ?? "com.finderalt.FinderAlt", directoryHint: .isDirectory
        )
    }

    /// The saved session, or nil if there is none. A corrupt file, or one with a different
    /// `version`, is moved to `session.json.bak` (replacing an older backup) and nil is returned.
    func load() -> SessionSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        if let probe = try? decoder.decode(VersionProbe.self, from: data), probe.version == SessionSnapshot.currentVersion,
           let snapshot = try? decoder.decode(SessionSnapshot.self, from: data) {
            return snapshot
        }
        backUpUnreadableFile()
        return nil
    }

    /// Saves `snapshot` after the debounce interval; a newer call replaces it and restarts the wait.
    func scheduleSave(_ snapshot: SessionSnapshot) {
        pending = snapshot
        saveTask?.cancel()
        saveTask = Task { [weak self, debounce] in
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Writes the pending snapshot (if any) now and cancels the scheduled write.
    func flush() {
        saveTask?.cancel()
        guard let snapshot = pending else { return }
        pending = nil
        do {
            try save(snapshot)
        } catch {
            Self.log.error("Saving session failed: \(error.localizedDescription)")
        }
    }

    /// Writes `snapshot` immediately (atomically), creating the directory if needed.
    func save(_ snapshot: SessionSnapshot) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }

    private func backUpUnreadableFile() {
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: backupURL)
        do {
            try fileManager.moveItem(at: fileURL, to: backupURL)
        } catch {
            Self.log.error("Backing up unreadable session failed: \(error.localizedDescription)")
        }
    }

    private struct VersionProbe: Decodable { var version: Int }

    private static let log = Logger(subsystem: "com.finderalt.FinderAlt", category: "Session")
}

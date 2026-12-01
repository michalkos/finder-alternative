import Foundation

/// The user's Trash. Finder shows one Trash, but each volume has its own folder: `~/.Trash` on the
/// startup disk, `.Trashes/<uid>` at the root of other volumes. Panes show `home`; Empty Trash empties
/// them all. macOS protects `~/.Trash` (TCC): listing it, reading its Put Back records and emptying it
/// need Full Disk Access, otherwise they fail with a permission error.
enum Trash {
    /// `~/.Trash`, the startup disk's Trash.
    static let home = URL.homeDirectory.appending(path: ".Trash", directoryHint: .isDirectory)

    /// System Settings ▸ Privacy & Security ▸ Full Disk Access.
    static let fullDiskAccessSettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    /// Whether `folder` is a Trash folder: `home` or a volume's `.Trashes/<uid>`.
    static func isTrash(_ folder: URL, home: URL = Trash.home, uid: uid_t = getuid()) -> Bool {
        let folder = folder.standardizedFileURL
        return folder.path == home.standardizedFileURL.path
            || folder.lastPathComponent == String(uid) && folder.deletingLastPathComponent().lastPathComponent == ".Trashes"
    }

    /// Everything in the Trash folders that exist (what Empty Trash deletes; not their `.DS_Store`).
    /// Throws `DirectoryLoadError.permissionDenied` without Full Disk Access.
    @concurrent
    static func contents() async throws -> [URL] {
        let uid = String(getuid())
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        let folders = [home] + volumes.map { $0.appending(path: ".Trashes/\(uid)", directoryHint: .isDirectory) }
        var contents: [URL] = []
        for folder in folders {
            do {
                contents += try await DirectoryLoader().load(folder, includeHidden: true).map(\.url).filter { $0.lastPathComponent != ".DS_Store" }
            } catch DirectoryLoadError.notFound {
                continue // most volumes have no Trash folder until something is trashed there
            }
        }
        return contents
    }

    /// Where each of `items` (inside Trash folders) was trashed from, for those whose Trash recorded it:
    /// Finder and `FileManager.trashItem` write Put Back records into the Trash folder's `.DS_Store`.
    @concurrent
    static func originalLocations(of items: [URL]) async -> [URL: URL] {
        var locations: [URL: URL] = [:]
        for (folder, trashed) in Dictionary(grouping: items, by: { $0.deletingLastPathComponent() }) {
            guard let data = try? Data(contentsOf: folder.appending(path: ".DS_Store")),
                  let records = try? DSStore.stringRecords(in: data) else { continue }
            let volume = (try? folder.resourceValues(forKeys: [.volumeURLKey]).volume) ?? URL(filePath: "/", directoryHint: .isDirectory)
            let byName = originalLocations(in: records, volume: volume)
            for item in trashed { locations[item] = byName[item.lastPathComponent] }
        }
        return locations
    }

    /// Trashed item name → original location, from its `ptbL` (original folder, relative to the volume's
    /// root) and `ptbN` (original name; the item may have been renamed to fit in the Trash) records.
    static func originalLocations(in records: [DSStore.Record], volume: URL) -> [String: URL] {
        var folders: [String: String] = [:], names: [String: String] = [:]
        for record in records {
            switch record.code {
            case "ptbL": folders[record.name] = record.value
            case "ptbN": names[record.name] = record.value
            default: break
            }
        }
        return folders.reduce(into: [:]) { locations, entry in
            let folder = volume.appending(path: String(entry.value.trimmingPrefix("/")), directoryHint: .isDirectory)
            locations[entry.key] = folder.appending(path: names[entry.key] ?? entry.key)
        }
    }
}

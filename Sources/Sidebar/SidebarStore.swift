import AppKit
import Observation

/// One clickable sidebar row: a location plus how it is displayed.
struct SidebarItem: Hashable, Sendable {
    let location: PaneLocation
    let title: String
    /// SF Symbol name, rendered as a monochrome template image.
    let symbolName: String
    /// Free space shown right-aligned (Devices only).
    var availableCapacity: Int64? = nil
    /// Shows an inline eject button and allows Eject (non-startup external, removable and network Devices).
    var isEjectable = false
    /// The `PinnedFolder` id for custom-group rows; nil for built-in sections.
    var pinID: UUID? = nil
    /// Custom-group rows whose folder can't be found (deleted, moved, unmounted): shown dimmed.
    var isMissing = false
    /// Tints the symbol (Tags rows of the color tags).
    var tagColor: TagColor? = nil

    /// The row's folder; nil for Tags rows.
    var url: URL? { location.folderURL }
}

/// Mounted-volume metadata as read from URL resource values; injected in tests.
struct VolumeInfo: Equatable, Sendable {
    var url: URL
    var name: String
    var isBrowsable = true
    var isRootFileSystem = false
    var isInternal = false
    var isLocal = true
    var isEjectable = false
    var isRemovable = false
    var availableCapacity: Int64? = nil
}

/// A collapsible, titled group of sidebar rows.
struct SidebarSection: Identifiable, Sendable {
    enum ID: Hashable, Codable, Sendable {
        case devices
        case recents
        case tags
        case favorites
        case group(UUID)

        /// The built-in sections in their default order (Settings can reorder and hide them).
        static let builtIn: [ID] = [.devices, .recents, .tags, .favorites]
    }

    let id: ID
    let title: String
    var items: [SidebarItem]
}

/// Source of truth for the sidebar's ordered sections: the built-in ones (Devices, Recent Folders
/// once there are any, Tags, Favorites; plan §4.4) in `sectionOrder`, then the custom groups, minus
/// those hidden in Settings. No AppKit view code (only `NSWorkspace` notifications);
/// the list-building logic is static and tested with injected inputs. Custom groups, recent folders
/// and collapsed sections are saved with the session (`snapshot`, restored through
/// `init(favorites:restoring:)`).
@Observable @MainActor
final class SidebarStore {
    private(set) var customGroups: CustomGroups
    /// Folders visited in either pane; the window controller reports visits through `recordVisit`.
    private(set) var recentFolders: RecentFolders
    /// Sections the user collapsed; the outline view reports changes through `setCollapsed`.
    private(set) var collapsedSections: Set<SidebarSection.ID>
    /// Pinned entries whose folder was not found at the last check (see `refreshMissingPins`).
    private(set) var missingPins: Set<UUID> = []
    /// Color tags plus every tag in use (the Tags section's list, even when that section is hidden):
    /// suggestions for tag fields.
    private(set) var availableTags = FinderTag.sidebarTags(labels: NSWorkspace.shared.fileLabels, used: [])
    /// Sections turned off in Settings (`AppSettings.hiddenSidebarSections`); left out of `sections`.
    var hiddenSections: Set<SidebarSection.ID> = []
    /// Order of the built-in sections (`AppSettings.sidebarSectionOrder`); custom groups follow them.
    var sectionOrder: [SidebarSection.ID] = SidebarSection.ID.builtIn
    /// Whether Favorites lists the Trash (`AppSettings.showsTrashInSidebar`).
    var showsTrash = false
    /// Devices, Tags, Favorites (Recent Folders is built from `recentFolders`).
    private var builtInSections: [SidebarSection]

    var sections: [SidebarSection] {
        let builtIn = sectionOrder.compactMap { id -> SidebarSection? in
            id == .recents
                ? (recentFolders.urls.isEmpty ? nil : Self.section(for: recentFolders))
                : builtInSections.first { $0.id == id }.map { section in
                    var section = section
                    if !showsTrash { section.items.removeAll { $0.url.map { Trash.isTrash($0) } == true } }
                    return section
                }
        }
        return (builtIn + customGroups.groups.map { Self.section(for: $0, missing: missingPins) })
            .filter { !hiddenSections.contains($0.id) }
    }

    @ObservationIgnored private var devicesTask: Task<Void, Never>?
    @ObservationIgnored private var tagsQuery: SpotlightQuery?
    @ObservationIgnored private var labelsObserver: (any NSObjectProtocol)?
    /// Tags on indexed files, as last reported by `tagsQuery`.
    @ObservationIgnored private var usedTags: [String] = []
    @ObservationIgnored private var missingTask: Task<Void, Never>?
    @ObservationIgnored private var monitoring: [any NSObjectProtocol] = []
    @ObservationIgnored private var periodicRefresh: Task<Void, Never>?

    init(favorites: [SidebarItem] = SidebarStore.favorites(), restoring snapshot: SidebarSnapshot = SidebarSnapshot()) {
        builtInSections = [
            SidebarSection(id: .devices, title: "Devices", items: []),
            SidebarSection(id: .tags, title: "Tags", items: Self.tagItems(FinderTag.sidebarTags(labels: NSWorkspace.shared.fileLabels, used: []))),
            SidebarSection(id: .favorites, title: "Favorites", items: favorites),
        ]
        customGroups = snapshot.customGroups
        recentFolders = snapshot.recentFolders
        collapsedSections = snapshot.collapsedSections
    }

    /// The persisted part of the sidebar. Collapse entries of deleted groups are dropped. Reads only
    /// groups, recents and collapse state (not Devices), so observing it doesn't fire on free-space refreshes.
    var snapshot: SidebarSnapshot {
        let ids = Set(SidebarSection.ID.builtIn).union(customGroups.groups.map { .group($0.id) })
        return SidebarSnapshot(
            customGroups: customGroups, collapsedSections: collapsedSections.intersection(ids), recentFolders: recentFolders
        )
    }

    func setCollapsed(_ id: SidebarSection.ID, _ collapsed: Bool) {
        guard collapsedSections.contains(id) != collapsed else { return }
        if collapsed { collapsedSections.insert(id) } else { collapsedSections.remove(id) }
    }

    /// Moves `url` to the front of Recent Folders (see `RecentFolders.record`).
    func recordVisit(_ url: URL) {
        recentFolders.record(url)
    }

    // MARK: Devices

    /// Rescans mounted volumes (off the main actor) and replaces the Devices section, and rechecks
    /// pinned folders (a mount change can bring them back or take them away).
    /// A newer refresh supersedes one still in flight.
    func refreshDevices() {
        refreshMissingPins()
        devicesTask?.cancel()
        devicesTask = Task {
            let volumes = await Self.mountedVolumes()
            guard !Task.isCancelled else { return }
            setItems(Self.devices(from: volumes), in: .devices)
        }
    }

    /// Keeps Devices live: refreshes now and on mount/unmount/rename; free space is polled while
    /// the sidebar is on screen (`setOnScreen`).
    func startMonitoringDevices() {
        guard monitoring.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification,
        ]
        monitoring = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshDevices() }
            }
        }
        refreshDevices()
    }

    /// Runs the 60s free-space / missing-pin poll only while the sidebar is on screen; the window
    /// controller reports occlusion changes (hidden, minimized, covered, other Space). Coming back on
    /// screen refreshes at once. Mount/unmount/rename notifications work either way.
    func setOnScreen(_ onScreen: Bool) {
        guard onScreen != (periodicRefresh != nil) else { return }
        periodicRefresh?.cancel()
        periodicRefresh = nil
        guard onScreen else { return }
        refreshDevices()
        periodicRefresh = Task { [weak self] in
            // Sleep throws on cancellation, which ends the loop without a final refresh.
            while (try? await Task.sleep(for: .seconds(60))) != nil {
                self?.refreshDevices()
            }
        }
    }

    /// The Devices rows (kept up to date even while the section is hidden).
    var devices: [SidebarItem] { builtInSections.first { $0.id == .devices }?.items ?? [] }

    /// The ejectable Devices row whose volume is `url` or contains it, or nil. Drives File ▸ Eject.
    nonisolated static func ejectableDevice(containing url: URL, in devices: [SidebarItem]) -> SidebarItem? {
        let path = url.standardizedFileURL.pathComponents
        return devices.first { item in
            guard item.isEjectable, let volume = item.url?.standardizedFileURL.pathComponents else { return false }
            return path.starts(with: volume)
        }
    }

    /// Unmounts the volume and ejects its disk (all partitions); a network volume is just unmounted.
    /// The unmount notification then refreshes Devices; errors are for the caller to present.
    func eject(_ volumeURL: URL) async throws {
        let isLocal = (try? volumeURL.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) ?? true
        try await FileManager.default.unmountVolume(at: volumeURL, options: isLocal ? [.allPartitionsAndEjectDisk] : [])
    }

    /// Devices rows for the user-visible volumes: browsable, not under `/System/Volumes`,
    /// startup disk first, then by name. Every volume except internal ones gets an eject button, as
    /// in Finder: many external drives (e.g. USB SSDs) report themselves as neither ejectable nor removable.
    nonisolated static func devices(from volumes: [VolumeInfo]) -> [SidebarItem] {
        volumes
            .filter { $0.isBrowsable && !$0.url.path.hasPrefix("/System/Volumes/") }
            .sorted {
                if $0.isRootFileSystem != $1.isRootFileSystem { return $0.isRootFileSystem }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            .map { volume in
                SidebarItem(
                    location: .folder(volume.url),
                    title: volume.name,
                    symbolName: !volume.isLocal ? "network" : volume.isInternal ? "internaldrive" : "externaldrive",
                    availableCapacity: volume.availableCapacity,
                    isEjectable: !volume.isRootFileSystem
                        && (volume.isEjectable || volume.isRemovable || !volume.isInternal || !volume.isLocal)
                )
            }
    }

    /// Reads metadata for every mounted, non-hidden volume. Runs off the main actor.
    @concurrent
    nonisolated static func mountedVolumes() async -> [VolumeInfo] {
        let keys: [URLResourceKey] = [
            .volumeLocalizedNameKey, .volumeIsBrowsableKey, .volumeIsRootFileSystemKey, .volumeIsInternalKey,
            .volumeIsLocalKey, .volumeIsEjectableKey, .volumeIsRemovableKey,
        ] + VolumeCapacity.keys
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return VolumeInfo(
                url: url,
                name: values.volumeLocalizedName ?? url.lastPathComponent,
                isBrowsable: values.volumeIsBrowsable ?? false,
                isRootFileSystem: values.volumeIsRootFileSystem ?? false,
                isInternal: values.volumeIsInternal ?? false,
                isLocal: values.volumeIsLocal ?? true,
                isEjectable: values.volumeIsEjectable ?? false,
                isRemovable: values.volumeIsRemovable ?? false,
                availableCapacity: VolumeCapacity.available(in: values)
            )
        }
    }

    /// The first row (in display order) pointing exactly at `location`, or nil. Used to highlight the
    /// entry for the active pane's location; ancestors and symlink aliases deliberately don't match.
    /// Recent Folders rows come last: the active folder is always the first recent, so they would
    /// otherwise shadow its Favorites or pinned row.
    nonisolated static func item(matching location: PaneLocation, in sections: [SidebarSection]) -> SidebarItem? {
        let ordered = sections.filter { $0.id != .recents } + sections.filter { $0.id == .recents }
        return ordered.lazy.flatMap(\.items).first { $0.location.isSame(as: location) }
    }

    private func setItems(_ items: [SidebarItem], in id: SidebarSection.ID) {
        guard let index = builtInSections.firstIndex(where: { $0.id == id }), builtInSections[index].items != items else { return }
        builtInSections[index].items = items
    }

    // MARK: Tags

    /// Keeps Tags live: a Spotlight query collects the tags in use (updating as files are tagged),
    /// merged with the color tags, whose names follow Finder's label settings.
    func startMonitoringTags() {
        guard tagsQuery == nil else { return }
        let attribute = SpotlightQuery.userTagsAttribute
        tagsQuery = SpotlightQuery(predicate: SpotlightQuery.anyTaggedFile(), valueListAttributes: [attribute]) { [weak self] query in
            self?.usedTags = (query.valueLists[attribute] ?? []).compactMap { $0.value as? String }
            self?.refreshTags()
        }
        labelsObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didChangeFileLabelsNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshTags() }
        }
    }

    private func refreshTags() {
        availableTags = FinderTag.sidebarTags(labels: NSWorkspace.shared.fileLabels, used: usedTags)
        setItems(Self.tagItems(availableTags), in: .tags)
    }

    /// Tags rows: a filled circle in the tag's color, an outlined one for tags without a color.
    nonisolated static func tagItems(_ tags: [FinderTag]) -> [SidebarItem] {
        tags.map { tag in
            SidebarItem(location: .tag(tag.name), title: tag.name, symbolName: tag.color == nil ? "circle" : "circle.fill", tagColor: tag.color)
        }
    }

    // MARK: Custom groups

    /// Applies a change to the custom groups, then rechecks which pinned folders are missing.
    @discardableResult
    func updateGroups<Result>(_ change: (inout CustomGroups) -> Result) -> Result {
        let result = change(&customGroups)
        refreshMissingPins()
        return result
    }

    /// Rechecks (off the main actor) which pinned folders exist. Runs after every group change and
    /// with each Devices refresh (mount changes, every 60s). Missing entries are dimmed, never removed.
    func refreshMissingPins() {
        missingTask?.cancel()
        let entries = customGroups.groups.flatMap(\.entries)
        missingTask = Task {
            let missing = await Self.missingFolders(in: entries)
            guard !Task.isCancelled, missing != missingPins else { return }
            missingPins = missing
        }
    }

    @concurrent
    nonisolated private static func missingFolders(in entries: [PinnedFolder]) async -> Set<UUID> {
        Set(entries.filter { entry in
            var isDirectory: ObjCBool = false
            return !FileManager.default.fileExists(atPath: entry.url.path, isDirectory: &isDirectory) || !isDirectory.boolValue
        }.map(\.id))
    }

    /// The sidebar section showing `group`: alias (or folder name) and symbol (default "folder") per entry.
    nonisolated static func section(for group: SidebarGroup, missing: Set<UUID>) -> SidebarSection {
        SidebarSection(id: .group(group.id), title: group.name, items: group.displayedEntries.map { entry in
            SidebarItem(
                location: .folder(entry.url),
                title: entry.title,
                symbolName: entry.symbolName ?? "folder",
                pinID: entry.id,
                isMissing: missing.contains(entry.id)
            )
        })
    }

    /// The Recent Folders section: one plain folder row per entry, titled by the folder's name.
    nonisolated static func section(for recents: RecentFolders) -> SidebarSection {
        SidebarSection(id: .recents, title: "Recent Folders", items: recents.urls.map { url in
            SidebarItem(location: .folder(url), title: url.lastPathComponent, symbolName: "folder")
        })
    }

    // MARK: Favorites

    /// Built-in Favorites in display order, Trash last (`sections` leaves it out unless `showsTrash`). Developer and iCloud Drive are listed only if they exist.
    nonisolated static func favorites(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> [SidebarItem] {
        func inHome(_ path: String) -> URL { home.appending(path: path, directoryHint: .isDirectory) }
        let iCloudDrive = inHome("Library/Mobile Documents/com~apple~CloudDocs")
        let candidates: [(item: SidebarItem, optional: Bool)] = [
            (SidebarItem(location: .folder(home), title: FileManager.default.displayName(atPath: home.path), symbolName: "house"), false),
            (SidebarItem(location: .folder(inHome("Desktop")), title: "Desktop", symbolName: "menubar.dock.rectangle"), false),
            (SidebarItem(location: .folder(inHome("Documents")), title: "Documents", symbolName: "doc"), false),
            (SidebarItem(location: .folder(inHome("Developer")), title: "Developer", symbolName: "hammer"), true),
            (SidebarItem(location: .folder(inHome("Downloads")), title: "Downloads", symbolName: "arrow.down.circle"), false),
            (SidebarItem(location: .folder(URL(filePath: "/Applications", directoryHint: .isDirectory)), title: "Applications", symbolName: "app.grid"), false),
            (SidebarItem(location: .folder(iCloudDrive), title: "iCloud Drive", symbolName: "icloud"), true),
            (SidebarItem(location: .folder(inHome(".Trash")), title: "Trash", symbolName: "trash"), false),
        ]
        return candidates.filter { !$0.optional || $0.item.url.map(exists) == true }.map(\.item)
    }
}

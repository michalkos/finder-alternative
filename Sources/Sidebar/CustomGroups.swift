import Foundation

/// A folder pinned in a custom sidebar group. `alias` and `symbolName` override the defaults
/// (the folder's name and the "folder" symbol) when set.
struct PinnedFolder: Codable, Hashable, Sendable, Identifiable {
    let id: UUID
    var url: URL
    var alias: String?
    var symbolName: String?

    init(id: UUID = UUID(), url: URL, alias: String? = nil, symbolName: String? = nil) {
        self.id = id
        self.url = url
        self.alias = alias
        self.symbolName = symbolName
    }

    var title: String { alias ?? url.lastPathComponent }
}

/// A user-named sidebar section (e.g. "Projects") of pinned folders. `entries` is the custom
/// (drag) order, kept even while `sortsByName` shows them A–Z, so switching back restores it.
struct SidebarGroup: Codable, Hashable, Sendable, Identifiable {
    let id: UUID
    var name: String
    var entries: [PinnedFolder] = []
    var sortsByName = false

    /// Entries in display order: custom order, or by title (Finder-style) when `sortsByName`.
    var displayedEntries: [PinnedFolder] {
        sortsByName ? entries.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending } : entries
    }
}

extension SidebarGroup {
    /// Tolerates snapshots saved before `sortsByName` existed.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        entries = try container.decodeIfPresent([PinnedFolder].self, forKey: .entries) ?? []
        sortsByName = try container.decodeIfPresent(Bool.self, forKey: .sortsByName) ?? false
    }
}

/// The user's custom sidebar groups in display order, with every mutation the sidebar performs.
/// A plain value so it's tested without UI; `SidebarStore` owns it, SessionStore persists it (T3.3).
/// Mutations naming an unknown group or entry are no-ops.
struct CustomGroups: Codable, Hashable, Sendable {
    private(set) var groups: [SidebarGroup] = []

    func entry(_ id: UUID) -> PinnedFolder? {
        groups.lazy.flatMap(\.entries).first { $0.id == id }
    }

    /// The group containing entry `id`.
    func group(containing id: UUID) -> SidebarGroup? {
        groups.first { $0.entries.contains { $0.id == id } }
    }

    // MARK: Groups

    /// Appends a group and returns its id. A blank name becomes "Untitled Group".
    @discardableResult
    mutating func addGroup(named name: String) -> UUID {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let group = SidebarGroup(id: UUID(), name: trimmed.isEmpty ? "Untitled Group" : trimmed)
        groups.append(group)
        return group.id
    }

    /// Renames a group; a blank name is ignored.
    mutating func renameGroup(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[index].name = trimmed
    }

    /// Switches a group between custom order and A–Z by title.
    mutating func setSortsByName(_ sortsByName: Bool, for id: UUID) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[index].sortsByName = sortsByName
    }

    mutating func removeGroup(_ id: UUID) {
        groups.removeAll { $0.id == id }
    }

    // MARK: Entries

    /// Pins `urls` into the group at `index` (default: the end), in order. Folders already in that
    /// group (by standardized path) are skipped, so a folder appears at most once per group.
    mutating func pin(_ urls: [URL], in groupID: UUID, at index: Int? = nil) {
        guard let g = groups.firstIndex(where: { $0.id == groupID }) else { return }
        var seen = Set(groups[g].entries.map(\.url.standardizedFileURL.path))
        let new = urls.map(\.standardizedFileURL).filter { seen.insert($0.path).inserted }.map { PinnedFolder(url: $0) }
        let position = min(max(index ?? groups[g].entries.count, 0), groups[g].entries.count)
        groups[g].entries.insert(contentsOf: new, at: position)
    }

    /// Moves an entry to `index` in group `groupID` (same or another group). `index` counts positions
    /// in the destination as it is before the move, like an outline view's drop index. Moving into a
    /// different group that already pins the same folder just removes the moved entry.
    mutating func moveEntry(_ id: UUID, to groupID: UUID, at index: Int) {
        guard let source = groups.firstIndex(where: { $0.entries.contains { $0.id == id } }),
              let destination = groups.firstIndex(where: { $0.id == groupID }),
              let from = groups[source].entries.firstIndex(where: { $0.id == id }) else { return }
        var position = min(max(index, 0), groups[destination].entries.count)
        let entry = groups[source].entries.remove(at: from)
        if source == destination {
            if from < position { position -= 1 }
        } else if groups[destination].entries.contains(where: { $0.url.standardizedFileURL.path == entry.url.standardizedFileURL.path }) {
            return
        }
        groups[destination].entries.insert(entry, at: position)
    }

    mutating func removeEntry(_ id: UUID) {
        for g in groups.indices { groups[g].entries.removeAll { $0.id == id } }
    }

    /// Sets the display alias. A blank alias, or one equal to the folder's name, clears it.
    mutating func setAlias(_ alias: String?, for id: UUID) {
        updateEntry(id) { entry in
            let trimmed = alias?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            entry.alias = trimmed.isEmpty || trimmed == entry.url.lastPathComponent ? nil : trimmed
        }
    }

    /// Sets the SF Symbol name; nil restores the default folder symbol.
    mutating func setSymbol(_ symbolName: String?, for id: UUID) {
        updateEntry(id) { $0.symbolName = symbolName }
    }

    private mutating func updateEntry(_ id: UUID, _ change: (inout PinnedFolder) -> Void) {
        for g in groups.indices {
            if let e = groups[g].entries.firstIndex(where: { $0.id == id }) {
                return change(&groups[g].entries[e])
            }
        }
    }
}

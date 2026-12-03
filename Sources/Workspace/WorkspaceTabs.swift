import Foundation
import Observation

struct WorkspaceTabsSnapshot: Codable, Equatable, Sendable {
    struct Tab: Codable, Equatable, Identifiable, Sendable {
        var id = UUID()
        var workspace: WorkspaceSnapshot
    }

    var tabs: [Tab]
    var selectedID: UUID

    /// Recovers a usable selection from an empty list, duplicate IDs or a missing selected ID.
    func normalized() -> Self? {
        var seen = Set<UUID>()
        let unique = tabs.filter { seen.insert($0.id).inserted }
        guard let first = unique.first else { return nil }
        return Self(tabs: unique, selectedID: seen.contains(selectedID) ? selectedID : first.id)
    }
}

/// Ordered workspace tabs. Only the selected workspace performs live filesystem browsing.
/// Closed tabs are remembered (in memory only, most recent last) so they can be reopened.
@Observable @MainActor
final class WorkspaceTabs {
    struct Tab: Identifiable {
        let id: UUID
        let workspace: WorkspaceState
    }

    /// A closed tab's state and where it was in the strip.
    private struct ClosedTab {
        var workspace: WorkspaceSnapshot
        var index: Int
    }

    static let closedTabLimit = 20

    private(set) var tabs: [Tab]
    private var selectedIndex: Int
    private var closed: [ClosedTab] = []
    var selected: Tab { tabs[selectedIndex] }
    var canReopenClosedTab: Bool { !closed.isEmpty }

    init(restoring snapshot: WorkspaceTabsSnapshot?, initial: WorkspaceSnapshot, columns: FileListColumns) {
        let first = WorkspaceTabsSnapshot.Tab(workspace: initial)
        let saved = snapshot?.normalized() ?? WorkspaceTabsSnapshot(tabs: [first], selectedID: first.id)
        tabs = saved.tabs.map { tab in
            Tab(id: tab.id, workspace: Self.makeWorkspace(tab.workspace, columns: columns, isBrowsing: tab.id == saved.selectedID))
        }
        selectedIndex = saved.tabs.firstIndex { $0.id == saved.selectedID } ?? 0
    }

    var snapshot: WorkspaceTabsSnapshot {
        WorkspaceTabsSnapshot(tabs: tabs.map { .init(id: $0.id, workspace: $0.workspace.snapshot) }, selectedID: selected.id)
    }

    /// Inserts a tab after the selected one and selects it (see `WorkspaceSnapshot.newTab`).
    func add(home: URL, opening location: PaneLocation? = nil, columns: FileListColumns) {
        insert(selected.workspace.snapshot.newTab(home: home, opening: location), at: selectedIndex + 1, columns: columns)
    }

    /// Duplicate Tab: a copy of tab `id` (folders, histories, selection, layout) right after it, selected.
    func duplicate(_ id: UUID, columns: FileListColumns) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        insert(tabs[index].workspace.snapshot, at: index + 1, columns: columns)
    }

    /// ⇧⌘T: brings back the most recently closed tab where it was, selected.
    func reopenClosedTab(columns: FileListColumns) {
        guard let tab = closed.popLast() else { return }
        insert(tab.workspace, at: min(tab.index, tabs.count), columns: columns)
    }

    func select(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        select(at: index)
    }

    func cycle(backwards: Bool) {
        let offset = backwards ? -1 : 1
        select(at: (selectedIndex + offset + tabs.count) % tabs.count)
    }

    func close(_ id: UUID) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        if index == selectedIndex { select(at: index + 1 < tabs.count ? index + 1 : index - 1) }
        closed.append(ClosedTab(workspace: tabs[index].workspace.snapshot, index: index))
        if closed.count > Self.closedTabLimit { closed.removeFirst() }
        tabs.remove(at: index)
        if index < selectedIndex { selectedIndex -= 1 }
    }

    /// Drag-reordering: moves tab `id` to `index` (clamped); the selection stays on the same tab.
    func move(_ id: UUID, to index: Int) {
        guard let from = tabs.firstIndex(where: { $0.id == id }) else { return }
        let to = min(max(index, 0), tabs.count - 1)
        guard from != to else { return }
        let selectedID = selected.id
        tabs.insert(tabs.remove(at: from), at: to)
        selectedIndex = tabs.firstIndex { $0.id == selectedID } ?? 0
    }

    /// Close Other Tabs: selects tab `id` and closes the rest (each can be reopened, the rightmost first).
    func closeOthers(_ id: UUID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        select(id)
        for tab in tabs where tab.id != id { close(tab.id) }
    }

    private func insert(_ snapshot: WorkspaceSnapshot, at index: Int, columns: FileListColumns) {
        tabs.insert(Tab(id: UUID(), workspace: Self.makeWorkspace(snapshot, columns: columns, isBrowsing: false)), at: index)
        if index <= selectedIndex { selectedIndex += 1 }
        select(at: index)
    }

    private func select(at index: Int) {
        guard index != selectedIndex else { return }
        selected.workspace.setBrowsing(false)
        selectedIndex = index
        selected.workspace.setBrowsing(true)
    }

    private static func makeWorkspace(_ snapshot: WorkspaceSnapshot, columns: FileListColumns, isBrowsing: Bool) -> WorkspaceState {
        var snapshot = snapshot
        snapshot.left.sort = columns.applicableSort(snapshot.left.sort)
        snapshot.right.sort = columns.applicableSort(snapshot.right.sort)
        return WorkspaceState(snapshot: snapshot, extras: columns.extras, isBrowsing: isBrowsing)
    }
}

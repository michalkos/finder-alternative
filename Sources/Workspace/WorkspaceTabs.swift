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
@Observable @MainActor
final class WorkspaceTabs {
    struct Tab: Identifiable {
        let id: UUID
        let workspace: WorkspaceState
    }

    private(set) var tabs: [Tab]
    private var selectedIndex: Int
    var selected: Tab { tabs[selectedIndex] }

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
        let snapshot = selected.workspace.snapshot.newTab(home: home, opening: location)
        let tab = Tab(id: UUID(), workspace: Self.makeWorkspace(snapshot, columns: columns, isBrowsing: false))
        tabs.insert(tab, at: selectedIndex + 1)
        select(at: selectedIndex + 1)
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
        tabs.remove(at: index)
        if index < selectedIndex { selectedIndex -= 1 }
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

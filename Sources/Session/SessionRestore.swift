import Foundation

/// A pane whose saved folder was missing on restore; shown as a banner ("Folder X not found, showing Y").
struct PathFallback: Equatable, Sendable {
    var side: PaneSide
    var requested: URL
    var shown: URL
    var tabID: UUID? = nil
}

/// Missing-path handling for a restored session (plan §4.3 "Graceful Fallback for Missing Paths").
enum SessionRestore {
    /// Fixes `snapshot` so every pane folder and search root exists (tag locations are always valid):
    /// a pane whose folder or search root is missing shows its nearest existing ancestor instead, or
    /// `home` if that would only be `/` or `/Volumes` (deleted tree, unmounted volume).
    /// Missing history entries are dropped; a moved pane loses its selection. Pinned sidebar folders
    /// are left alone (they show dimmed). The app calls this once at launch, before the window shows.
    nonisolated static func validated(
        _ snapshot: SessionSnapshot,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        isFolder: (String) -> Bool = SessionRestore.isExistingFolder
    ) -> (snapshot: SessionSnapshot, fallbacks: [PathFallback]) {
        var fixed = snapshot
        var fallbacks: [PathFallback] = []
        var checkedPaths: [String: Bool] = [:]
        func exists(_ path: String) -> Bool {
            if let checked = checkedPaths[path] { return checked }
            let checked = isFolder(path)
            checkedPaths[path] = checked
            return checked
        }
        func validate(_ workspace: WorkspaceSnapshot, tabID: UUID?) -> WorkspaceSnapshot {
            var workspace = workspace
            func isMissing(_ location: PaneLocation) -> Bool { location.baseFolder.map { !exists($0.path) } ?? false }
            for side in [PaneSide.left, .right] {
                let keyPath: WritableKeyPath<WorkspaceSnapshot, PaneSnapshot> = side == .left ? \.left : \.right
                var pane = workspace[keyPath: keyPath]
                pane.backStack.removeAll(where: isMissing)
                pane.forwardStack.removeAll(where: isMissing)
                if let url = pane.location.baseFolder, !exists(url.path) {
                    let shown = fallbackFolder(for: url, home: home, isFolder: exists)
                    fallbacks.append(PathFallback(side: side, requested: url, shown: shown, tabID: tabID))
                    pane.location = .folder(shown)
                    pane.selection = []
                }
                workspace[keyPath: keyPath] = pane
            }
            return workspace
        }
        if var tabs = snapshot.workspaceTabs?.normalized() {
            for index in tabs.tabs.indices {
                let tab = tabs.tabs[index]
                let workspace = validate(tab.workspace, tabID: tab.id)
                tabs.tabs[index].workspace = workspace
                if tab.id == tabs.selectedID { fixed.workspace = workspace }
            }
            fixed.workspaceTabs = tabs
        } else {
            fixed.workspace = validate(snapshot.workspace, tabID: nil)
            fixed.workspaceTabs = nil
        }
        return (fixed, fallbacks)
    }

    /// Nearest existing ancestor of `url`, or `home` when that is only `/` or `/Volumes`.
    nonisolated static func fallbackFolder(for url: URL, home: URL, isFolder: (String) -> Bool) -> URL {
        let ancestor = PaneState.nearestExistingFolder(to: url, isFolder: isFolder)
        let useless = ancestor.path == "/" || ancestor.path == "/Volumes"
        return useless ? home : ancestor
    }

    nonisolated static func isExistingFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}

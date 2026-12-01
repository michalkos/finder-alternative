import Foundation

/// Everything restored on relaunch (plan §4.3 "Restored State Scope"), saved as `session.json` by
/// `SessionStore`. Bump `currentVersion` on any incompatible change: a file with another version is
/// backed up and the app starts fresh (no migrations).
struct SessionSnapshot: Codable, Equatable, Sendable {
    static let currentVersion = 2

    var version = SessionSnapshot.currentVersion
    var window: WindowSnapshot
    /// The selected workspace is also saved here for readers of the original version-2 file.
    var workspace: WorkspaceSnapshot
    var sidebar: SidebarSnapshot
    var workspaceTabs: WorkspaceTabsSnapshot?
    /// Connect to Server's recent addresses, most recent first (`ServerConnection.recording`); nil in older files.
    var recentServers: [String]?
}

/// Main window geometry and sidebar split.
struct WindowSnapshot: Codable, Equatable, Sendable {
    /// Window frame in screen coordinates; nil lets the window controller pick its default.
    var frame: CGRect?
    var sidebarVisible = true
    var sidebarWidth: Double?

    /// `frame` if enough of it is still on one of `screens` (their visible frames) to grab the
    /// window; nil (use the default placement) when it was saved on a display that's gone.
    func restorableFrame(on screens: [CGRect]) -> CGRect? {
        guard let frame, frame.width > 0, frame.height > 0 else { return nil }
        let onScreen = screens.contains { screen in
            let visible = screen.intersection(frame)
            return visible.width >= 80 && visible.height >= 40
        }
        return onScreen ? frame : nil
    }
}

/// Persisted sidebar state.
struct SidebarSnapshot: Codable, Equatable, Sendable {
    var customGroups = CustomGroups()
    /// Sections the user collapsed; every other section is expanded. Recent Folders starts collapsed.
    var collapsedSections: Set<SidebarSection.ID> = [.recents]
    var recentFolders = RecentFolders()
}

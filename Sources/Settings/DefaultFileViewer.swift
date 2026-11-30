import AppKit
import Observation
import UniformTypeIdentifiers

/// Settings ▸ Default Viewer: routes other apps' "Show in Finder" to FinderAlt, or back to Finder,
/// via `NSFileViewer` in the global defaults domain (`defaults write -g NSFileViewer <bundle id>`):
/// the app that `NSWorkspace.activateFileViewerSelecting` / `selectFile(_:inFileViewerRootedAtPath:)`
/// reveal in. Apps read it themselves, so already running ones may need a relaunch (or a logout).
///
/// The default app for opening folders is shown but not changed: `public.folder` is a protected
/// content type, and macOS rejects `NSWorkspace.setDefaultApplication(at:toOpen: .folder)` for any
/// app without a private entitlement (no confirmation prompt either), even to restore Finder.
@Observable @MainActor
final class DefaultFileViewer {
    static let fileViewerKey = "NSFileViewer"

    /// The bundle id in `NSFileViewer` as of the last `refresh` (nil = unset, i.e. Finder).
    private(set) var fileViewerID: String?
    /// Display names of the apps currently handling reveals and folder opens.
    private(set) var revealAppName = "Finder"
    private(set) var folderAppName = "Finder"

    /// "Show in Finder" reveals in FinderAlt.
    var revealsHere: Bool { fileViewerID == ownBundleID }

    /// Preferences domain holding `NSFileViewer`: the global domain; tests pass a scratch one.
    @ObservationIgnored private let domain: CFString
    @ObservationIgnored private let ownBundleID: String

    init(domain: CFString = kCFPreferencesAnyApplication, ownBundleID: String = Bundle.main.bundleIdentifier ?? "") {
        self.domain = domain
        self.ownBundleID = ownBundleID
        refresh()
    }

    /// Re-reads both handlers (they can change outside the app, e.g. another file manager).
    /// `NSFileViewer` is read from exactly `domain` for the current user on any host, like
    /// `defaults -g` (no fallback search through other domains).
    func refresh() {
        let workspace = NSWorkspace.shared
        fileViewerID = CFPreferencesCopyValue(Self.fileViewerKey as CFString, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String
        revealAppName = fileViewerID.map { workspace.urlForApplication(withBundleIdentifier: $0).map(Self.name(of:)) ?? $0 } ?? "Finder"
        folderAppName = workspace.urlForApplication(toOpen: .folder).map(Self.name(of:)) ?? "None"
    }

    private static func name(of app: URL) -> String { app.deletingPathExtension().lastPathComponent }

    /// Makes FinderAlt (true) the app that reveals files, or removes `NSFileViewer` (back to Finder).
    func makeDefault(_ finderAlt: Bool) {
        let value = finderAlt ? ownBundleID as CFString : nil
        CFPreferencesSetValue(Self.fileViewerKey as CFString, value, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        refresh()
    }
}

import AppKit

/// The apps behind File > Open in Terminal / Open in Editor (plan §3 power-user utilities).
/// Each choice is stored as a bundle identifier in UserDefaults (settings, not session state), so it
/// survives the app being moved or updated.
enum ExternalApp: String, Sendable {
    case terminal
    case editor

    /// UserDefaults key holding the chosen app's bundle identifier (written via `AppSettings`).
    var defaultsKey: String { "\(rawValue)AppBundleID" }

    /// Used while nothing is chosen or the chosen app is gone. The editor has none: its first use asks.
    var defaultBundleID: String? {
        switch self {
        case .terminal: "com.apple.Terminal"
        case .editor: nil
        }
    }

    /// The chosen app if it's installed, else the default; nil means the user must pick one.
    func appURL(in defaults: UserDefaults = .standard) -> URL? {
        [defaults.string(forKey: defaultsKey), defaultBundleID]
            .compactMap(\.self)
            .lazy
            .compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .first
    }

    /// Remembers the app at `appURL`; false (nothing stored) if it isn't a bundle with an identifier.
    @discardableResult
    func choose(_ appURL: URL, in defaults: UserDefaults = .standard) -> Bool {
        guard let bundleID = Bundle(url: appURL)?.bundleIdentifier else { return false }
        defaults.set(bundleID, forKey: defaultsKey)
        return true
    }

    /// Menu title naming the app, e.g. "Open in iTerm"; "Open in Editor…" while none is chosen (asks first).
    func menuTitle(in defaults: UserDefaults = .standard) -> String {
        guard let appURL = appURL(in: defaults) else { return "Open in \(rawValue.capitalized)…" }
        return "Open in \(appURL.deletingPathExtension().lastPathComponent)"
    }

    /// An open panel over /Applications for picking an app.
    @MainActor
    static func pickerPanel(message: String = "Choose the app to open folders in.", prompt: String = "Choose") -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.message = message
        panel.prompt = prompt
        panel.directoryURL = URL(filePath: "/Applications")
        panel.allowedContentTypes = [.application]
        return panel
    }

    /// The folder to open: the selection when it's exactly one folder, else the pane's own folder
    /// (nil in tag and search views, which have none).
    static func folder(selection: [FileItem], current: URL?) -> URL? {
        if selection.count == 1, let item = selection.first, item.isFolder { return item.url }
        return current
    }
}

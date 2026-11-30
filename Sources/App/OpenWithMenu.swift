import AppKit

/// A submenu for a snapshot of the selection. App lookup waits until the submenu is displayed.
@MainActor
final class OpenWithMenu: NSMenu, NSMenuDelegate {
    static let itemTitle = "Open With"

    struct Choice {
        let files: [URL]
        /// Nil means the user chose Other… and needs the app picker.
        let application: URL?
    }

    struct Application {
        let url: URL
        let name: String
        let isDefault: Bool
    }

    private let files: [URL]
    private var didLoadApplications = false

    static func make(for selection: [FileItem]) -> OpenWithMenu? {
        guard !selection.isEmpty, !selection.contains(where: \.isFolder) else { return nil }
        return OpenWithMenu(files: selection.map(\.url))
    }

    private init(files: [URL]) {
        self.files = files
        super.init(title: Self.itemTitle)
        addItem(choiceItem(title: "Other…", application: nil))
        delegate = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard !didLoadApplications else { return }
        didLoadApplications = true

        let workspace = NSWorkspace.shared
        let apps = Self.applications(
            for: files,
            handlers: workspace.urlsForApplications(toOpen:),
            defaultHandler: workspace.urlForApplication(toOpen:),
            name: { FileManager.default.displayName(atPath: $0.path) }
        )
        for (index, app) in apps.enumerated() {
            let title = app.isDefault ? "\(app.name) (default)" : app.name
            let item = choiceItem(title: title, application: app.url)
            if let icon = workspace.icon(forFile: app.url.path).copy() as? NSImage {
                icon.size = NSSize(width: 16, height: 16)
                item.image = icon
            }
            #if compiler(>=6.4)
            // Apps built with the macOS 27 SDK must opt in to showing menu item images.
            if #available(macOS 27.0, *) {
                item.preferredImageVisibility = .visible
            }
            #endif
            insertItem(item, at: index)
        }
        if !apps.isEmpty { insertItem(.separator(), at: apps.count) }
    }

    private func choiceItem(title: String, application: URL?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(MainWindowController.openWith(_:)), keyEquivalent: "")
        item.representedObject = Choice(files: files, application: application)
        return item
    }

    /// A listed app must handle the entire selection, and a default must be shared by every file.
    static func applications(
        for files: [URL],
        handlers: (URL) -> [URL],
        defaultHandler: (URL) -> URL?,
        name: (URL) -> String
    ) -> [Application] {
        guard let first = files.first else { return [] }
        var common = Set(handlers(first))
        guard !common.isEmpty else { return [] }
        var sharedDefault = defaultHandler(first)
        for file in files.dropFirst() {
            common.formIntersection(handlers(file))
            guard !common.isEmpty else { return [] }
            if let candidate = sharedDefault, defaultHandler(file) != candidate { sharedDefault = nil }
        }

        return common.map { Application(url: $0, name: name($0), isDefault: $0 == sharedDefault) }.sorted { left, right in
            if left.isDefault != right.isDefault { return left.isDefault }
            let order = left.name.localizedStandardCompare(right.name)
            return order == .orderedSame ? left.url.path < right.url.path : order == .orderedAscending
        }
    }
}

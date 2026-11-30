import AppKit
import SwiftUI

/// Get Info (⌘I): one small window per item, like Finder's. Showing an item that already has a
/// window brings that one forward. Windows are auxiliary (not the main browser window), not
/// restorable, and released when closed. Content: `InfoView`; data and edits: `InfoModel`.
@MainActor
final class InfoWindowController: NSWindowController, NSWindowDelegate {
    private static var open: [String: InfoWindowController] = [:]

    private let model: InfoModel
    private let key: String

    /// `availableTags`: suggestions for the Tags field, read as the user types.
    static func show(_ urls: [URL], availableTags: @escaping @MainActor () -> [FinderTag]) {
        var previous: NSWindow?
        for url in urls {
            let key = url.standardizedFileURL.path
            if let existing = open[key] {
                existing.window?.makeKeyAndOrderFront(nil)
                previous = existing.window
                continue
            }
            let controller = InfoWindowController(url: url, key: key, availableTags: availableTags)
            open[key] = controller
            controller.present(after: previous ?? open.values.lazy.compactMap(\.window).first { $0 != controller.window })
            previous = controller.window
        }
    }

    private init(url: URL, key: String, availableTags: @escaping @MainActor () -> [FinderTag]) {
        self.key = key
        model = InfoModel(url: url)
        model.availableTags = availableTags
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: InfoView.width, height: 240),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: true
        )
        window.title = url.lastPathComponent
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        let content = NSHostingController(rootView: InfoView(model: model) { [weak self] in self?.fit(contentHeight: $0) })
        content.sizingOptions = [] // the window follows the content height through `fit`
        window.contentViewController = content
        window.setContentSize(NSSize(width: InfoView.width, height: 240))
        model.didLoad = { [weak window] info in window?.title = info?.displayName ?? url.lastPathComponent }
        model.presentError = { [weak window] error in
            guard let window else { return }
            window.presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Places the window (cascaded from `previous`, another info window, else centered), then
    /// loads the item before showing it, so it opens at its content's height.
    private func present(after previous: NSWindow?) {
        guard let window else { return }
        if let previous {
            window.setFrameTopLeftPoint(previous.cascadeTopLeft(from: .zero))
        } else {
            window.center()
        }
        Task {
            await model.reload()
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(nil) // don't start in the tags field
        }
    }

    /// Sizes the window to the content (clamped to the screen; the content scrolls beyond that),
    /// keeping its top edge in place unless that would push it off the bottom of the screen.
    private func fit(contentHeight: CGFloat) {
        guard let window, let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        var frame = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: InfoView.width, height: contentHeight.rounded(.up)))
        frame.size.height = min(frame.height, visible.height)
        frame.origin = NSPoint(x: window.frame.minX, y: max(window.frame.maxY - frame.height, visible.minY))
        guard frame != window.frame else { return }
        window.setFrame(frame, display: true)
    }

    /// Esc closes the window (when no text field handles it).
    override func cancelOperation(_ sender: Any?) { window?.performClose(sender) }

    // MARK: NSWindowDelegate

    /// Picks up changes made elsewhere since the window was last used.
    func windowDidBecomeKey(_ notification: Notification) {
        Task { await model.reload() }
    }

    func windowWillClose(_ notification: Notification) {
        window?.makeFirstResponder(nil) // commits a comment being typed
        model.cancelTasks()
        Self.open[key] = nil
    }
}

/// One info window's state: the item's `FileInfo` (re-read after every edit) and the folder size
/// once calculated.
@Observable @MainActor
final class InfoModel {
    enum FolderSizeState: Equatable {
        case notCalculated, calculating, calculated(FileInfo.FolderSize)
    }

    /// Owner/Group choices, read once.
    static let users = AccountNames.users()
    static let groups = AccountNames.groups()

    let url: URL
    private(set) var info: FileInfo?
    private(set) var loadError: String?
    private(set) var folderSize = FolderSizeState.notCalculated

    /// Suggestions for the Tags field (`SidebarStore.availableTags`).
    @ObservationIgnored var availableTags: @MainActor () -> [FinderTag] = { [] }
    @ObservationIgnored var didLoad: (FileInfo?) -> Void = { _ in }
    @ObservationIgnored var presentError: (any Error) -> Void = { _ in }
    @ObservationIgnored private var sizeTask: Task<Void, Never>?

    init(url: URL) { self.url = url }

    func reload() async {
        do {
            info = try await FileInfo.read(url)
            loadError = nil
        } catch {
            info = nil
            loadError = error.localizedDescription
        }
        didLoad(info)
    }

    func apply(_ edit: FileInfo.Edit) {
        Task {
            do { try await edit.apply(to: url) } catch { presentError(error) }
            await reload()
        }
    }

    func calculateFolderSize() {
        folderSize = .calculating
        sizeTask = Task {
            do { folderSize = .calculated(try await FileInfo.folderSize(of: url)) } catch { folderSize = .notCalculated }
        }
    }

    func cancelTasks() { sizeTask?.cancel() }
}

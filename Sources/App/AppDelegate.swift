import AppKit

/// App lifecycle owner. Every way of reaching the app (launch, Dock click, ⌘Tab/Spotlight
/// activation, external open requests) shows the single `MainWindowController.shared` window
/// through `summon()`; closing it only hides it and never quits the app.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    /// Unit tests run inside the app (test host): skip the window so tests never show UI or take focus.
    private let isTestHost = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    /// Registered before launch finishes so a reveal that launches the app is handled too.
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleReveal(_:withReplyEvent:)),
            forEventClass: AEEventClass(kAEMiscStandards), andEventID: AEEventID(kAEMakeObjectsVisible)
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make()
        guard !isTestHost else { return }
        MainWindowController.shared.summon()
        AppUpdater.shared.start()
    }

    /// Dock click (or `open -a FinderAlt` without paths) while running.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainWindowController.shared.summon()
        return false
    }

    /// ⌘Tab, Spotlight, etc.: if the window is hidden (⌘W) or on another Space, bring it here.
    /// Minimized windows stay in the Dock, as in other apps.
    func applicationDidBecomeActive(_ notification: Notification) {
        guard !isTestHost, let window = MainWindowController.shared.window, !window.isMiniaturized else { return }
        if !window.isVisible || !window.isOnActiveSpace { MainWindowController.shared.summon() }
    }

    /// Folders and files from `open -a FinderAlt <paths>`, Dock drops and other apps. Can arrive
    /// before `applicationDidFinishLaunching`; `shared` is created on first use either way.
    func application(_ application: NSApplication, open urls: [URL]) {
        open(urls, revealingFolders: false)
    }

    /// The reveal ('misc'/'mvis') event "Show in Finder" sends to the default file viewer
    /// (`NSFileViewer`, Settings ▸ Default Viewer): every item, folders included, is selected in its parent.
    @objc private func handleReveal(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        open(OpenRequest.fileURLs(inDirectObjectOf: event), revealingFolders: true)
    }

    private func open(_ urls: [URL], revealingFolders: Bool) {
        let urls = urls.map(OpenRequest.resolvingParentSymlinks)
        guard let request = OpenRequest(urls: urls, revealingFolders: revealingFolders, kind: OpenRequest.diskKind(of:)) else {
            return MainWindowController.shared.summon()
        }
        MainWindowController.shared.open(request)
    }

    /// Writes the session synchronously (the debounced save may still be pending).
    func applicationWillTerminate(_ notification: Notification) {
        guard !isTestHost else { return }
        MainWindowController.shared.saveSessionNow()
    }

    /// App menu ▸ Settings… (⌘,); reached through the responder chain (the app delegate is in it).
    @objc func showSettings(_ sender: Any?) {
        SettingsWindowController.shared.show()
    }

    /// ⌘W closes a workspace tab in the main window, or uses the usual window close action.
    @objc func closeTabOrWindow(_ sender: Any?) {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        if let controller = window.windowController as? MainWindowController {
            controller.closeTabOrWindow(sender)
        } else {
            window.performClose(sender)
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard menuItem.action == #selector(closeTabOrWindow(_:)) else { return true }
        let window = NSApp.keyWindow ?? NSApp.mainWindow
        let controller = window?.windowController as? MainWindowController
        menuItem.title = controller?.hasMultipleWorkspaceTabs == true ? "Close Tab" : "Close Window"
        return window?.styleMask.contains(.closable) == true && window?.attachedSheet == nil
    }

    /// App menu ▸ Install Command-Line Tool… (also in Settings ▸ General).
    @objc func installCommandLineTool(_ sender: Any?) {
        Task { await CommandLineTool.installShowingResult() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

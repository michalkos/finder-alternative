import AppKit

/// How the main window is brought forward when it lives on another Space (plan §4.2).
enum SummonMode: String, CaseIterable, Sendable {
    /// Pull the existing window onto the current Space (default).
    case summonToCurrentSpace
    /// Leave the window where it is and let macOS switch to its Space.
    case switchToWindowSpace

    /// UserDefaults key; Settings writes it through `AppSettings.summonMode`.
    static let defaultsKey = "summonMode"

    /// The user's choice; missing or unknown values fall back to `.summonToCurrentSpace`.
    static func current(in defaults: UserDefaults = .standard) -> SummonMode {
        defaults.string(forKey: defaultsKey).flatMap(SummonMode.init(rawValue:)) ?? .summonToCurrentSpace
    }

    /// The collection behavior to apply while summoning, or nil to leave `original` untouched.
    /// `.canJoinAllSpaces` is dropped because AppKit rejects it combined with `.moveToActiveSpace`.
    func summoningBehavior(from original: NSWindow.CollectionBehavior) -> NSWindow.CollectionBehavior? {
        switch self {
        case .summonToCurrentSpace: original.subtracting(.canJoinAllSpaces).union(.moveToActiveSpace)
        case .switchToWindowSpace: nil
        }
    }
}

/// Brings the app's single main window to the front. Every entry point (launch, Dock reopen,
/// activation without a visible window, external open requests) goes through `summon()`.
@MainActor
final class WindowSummoner {
    private let window: NSWindow
    /// Behavior to restore after a summon; set while `.moveToActiveSpace` is temporarily applied.
    private var pendingRestore: NSWindow.CollectionBehavior?
    private var activationObserver: (any NSObjectProtocol)?

    init(window: NSWindow) {
        self.window = window
    }

    func summon(mode: SummonMode = .current()) {
        let original = pendingRestore ?? window.collectionBehavior
        if let behavior = mode.summoningBehavior(from: original) {
            window.collectionBehavior = behavior
            pendingRestore = original
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        if pendingRestore != nil { restoreAfterActivation() }
    }

    /// Restores the normal behavior once the move has happened, so later manual Space switches
    /// leave the window on its Space. Activation is asynchronous, so wait for it if needed.
    private func restoreAfterActivation() {
        guard activationObserver == nil else { return }
        guard !NSApp.isActive else { return restoreOnNextRunLoop() }
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restoreOnNextRunLoop() }
        }
    }

    private func restoreOnNextRunLoop() {
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        activationObserver = nil
        DispatchQueue.main.async { [weak self] in
            guard let self, let original = pendingRestore else { return }
            window.collectionBehavior = original
            pendingRestore = nil
        }
    }
}

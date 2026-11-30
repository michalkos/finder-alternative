import AppKit
import Sparkle

/// Sparkle auto-updates. The feed URL and EdDSA public key come from Info.plist (`SUFeedURL`,
/// `SUPublicEDKey`; see docs/RELEASING.md). `AppDelegate` calls `start()` at launch; until then,
/// and in builds that still carry the placeholder key, App menu ▸ Check for Updates… is disabled.
@MainActor
final class AppUpdater: NSObject, NSMenuItemValidation {
    static let shared = AppUpdater()

    private var controller: SPUStandardUpdaterController?

    private override init() {}

    /// Starts Sparkle (scheduled background checks, per Sparkle's settings) if the build has a real key.
    /// Sparkle would show a "failed to start" alert for the placeholder, so such builds skip it.
    func start() {
        guard controller == nil, Self.hasPublicKey(Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey")) else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }

    /// App menu ▸ Check for Updates…
    @objc func checkForUpdates(_ sender: Any?) {
        controller?.checkForUpdates(sender)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        controller?.updater.canCheckForUpdates ?? false
    }

    /// An Ed25519 public key is 32 bytes, base64-encoded.
    nonisolated static func hasPublicKey(_ value: Any?) -> Bool {
        guard let string = value as? String, let data = Data(base64Encoded: string) else { return false }
        return data.count == 32
    }
}

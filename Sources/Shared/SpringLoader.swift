import AppKit

/// Spring-loaded folders: hovering a drag over the same folder for the system spring-loading delay
/// opens it. Feed it the hovered folder on every drag update (nil when not over one) and `cancel()`
/// when the drag exits or drops.
@MainActor
final class SpringLoader {
    private var target: URL?
    private var timer: Task<Void, Never>?

    func hover(_ folder: URL?, open: @escaping (URL) -> Void) {
        guard folder != target else { return }
        timer?.cancel()
        target = folder
        guard let folder, Self.isEnabled else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.delay))
            guard !Task.isCancelled else { return }
            self?.target = nil // hovering on in the opened folder springs again
            open(folder)
        }
    }

    func cancel() {
        timer?.cancel()
        target = nil
    }

    /// System Settings › Accessibility › Pointer Control › Spring-loading (global defaults).
    private static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "com.apple.springing.enabled") as? Bool ?? true
    }

    private static var delay: Double {
        let value = UserDefaults.standard.double(forKey: "com.apple.springing.delay")
        return value > 0 ? value : 0.5
    }
}

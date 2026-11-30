import Foundation

/// Frees `value` on a background thread instead of where its last reference goes away. Freeing a big
/// folder's listing (50k `FileItem`s, or a list's row objects holding them) takes 50–100ms, too long for
/// the main thread on every live update. Call it when the caller's other references are about to go (a local
/// at the end of its scope; after a table let go of it), and only for values nothing uses any more:
/// main-actor objects (row nodes) are fine as long as their deinit doesn't need the main thread.
func releaseInBackground<T>(_ value: T) {
    let box = ReleaseBox(value)
    Task.detached(priority: .utility) { box.value = nil }
}

/// Holds the value for the task (whose `nil` frees it, being its last reference by then).
private final class ReleaseBox<T>: @unchecked Sendable {
    var value: T?

    init(_ value: T) {
        self.value = value
    }
}

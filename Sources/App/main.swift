import AppKit

// Manual entry point (no SwiftUI `App` / no main nib): AppCore needs full control
// over window creation to enforce the single-window policy.
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()

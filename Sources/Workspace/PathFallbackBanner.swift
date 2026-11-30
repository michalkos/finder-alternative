import SwiftUI

/// Restore notice floating over the top of a pane whose saved folder was missing (T3.4):
/// "Folder “X” not found — showing “Y”". Hosted by `PaneViewController`, which removes it on
/// `onDismiss`: after a few seconds, when the pane navigates elsewhere, or when clicked.
struct PathFallbackBanner: View {
    let fallback: PathFallback
    let pane: PaneState
    let onDismiss: () -> Void

    var body: some View {
        Label(Self.message(for: fallback), systemImage: "exclamationmark.triangle")
            .font(.callout)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: .capsule)
            .shadow(color: .black.opacity(0.15), radius: 4, y: 1)
            .contentShape(.capsule)
            .onTapGesture(perform: onDismiss)
            .onChange(of: pane.location) { onDismiss() }
            .task {
                try? await Task.sleep(for: .seconds(6))
                if !Task.isCancelled { onDismiss() }
            }
    }

    static func message(for fallback: PathFallback) -> String {
        let fileManager = FileManager.default
        let requested = fileManager.displayName(atPath: fallback.requested.path)
        let shown = fileManager.displayName(atPath: fallback.shown.path)
        return "Folder “\(requested)” not found — showing “\(shown)”"
    }
}

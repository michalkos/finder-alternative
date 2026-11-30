import AppKit

/// Finder's seven color tags. Raw values are the legacy Finder label numbers, which index
/// `NSWorkspace.fileLabels` (the user's names for them) and `NSWorkspace.fileLabelColors`.
enum TagColor: Int, Sendable {
    case gray = 1, green, purple, blue, yellow, red, orange

    /// The order Finder's sidebar lists them in.
    static let finderOrder: [TagColor] = [.red, .orange, .yellow, .green, .blue, .purple, .gray]

    /// The color tag named `name` (Finder's name for it, e.g. "Red", or the user's); nil for other tags.
    init?(tagName name: String) {
        guard let index = NSWorkspace.shared.fileLabels.firstIndex(of: name) else { return nil }
        self.init(rawValue: index)
    }

    var color: NSColor? {
        let colors = NSWorkspace.shared.fileLabelColors
        return colors.indices.contains(rawValue) ? colors[rawValue] : nil
    }
}

/// A Finder tag as listed in the sidebar's Tags section.
struct FinderTag: Hashable, Sendable {
    let name: String
    /// Nil for tags other than the seven color tags (Spotlight doesn't report custom tags' colors).
    let color: TagColor?

    /// The Tags section's list: the color tags named from `labels` (`NSWorkspace.fileLabels`, index =
    /// label number) in Finder's order, then every other tag in `used` (tags on indexed files) by name.
    static func sidebarTags(labels: [String], used: some Sequence<String>) -> [FinderTag] {
        let colorTags = TagColor.finderOrder.compactMap { color in
            labels.indices.contains(color.rawValue) ? FinderTag(name: labels[color.rawValue], color: color) : nil
        }
        let colorNames = Set(colorTags.map(\.name))
        let others = Set(used).subtracting(colorNames).filter { !$0.isEmpty }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { FinderTag(name: $0, color: nil) }
        return colorTags + others
    }

    /// Tags offered while typing `draft` (comma-separated; the part after the last comma is matched)
    /// into a tag field: those in `available` whose name contains it, prefix matches first, minus
    /// `excluding` (the item's tags and the ones already typed). An empty part offers them all.
    static func suggestions(for draft: String, from available: [FinderTag], excluding: [String]) -> [FinderTag] {
        let parts = draft.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        let query = parts.last ?? ""
        let taken = Set((excluding + parts.dropLast()).map { $0.lowercased() })
        let matches = available.filter {
            !taken.contains($0.name.lowercased()) && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query))
        }
        let prefixed = matches.filter { $0.name.lowercased().hasPrefix(query.lowercased()) }
        return prefixed + matches.filter { !prefixed.contains($0) }
    }
}

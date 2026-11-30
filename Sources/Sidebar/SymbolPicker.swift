import SwiftUI

/// Searchable grid of a curated SF Symbol list, shown in a popover to pick a pinned folder's icon.
/// `onPick(nil)` means "use the default folder symbol".
struct SymbolPicker: View {
    let selected: String?
    let onPick: @MainActor (String?) -> Void
    @State private var query = ""

    /// Folder-ish symbols that read well at sidebar size. Names are checked by a unit test.
    nonisolated static let symbols = [
        "folder", "folder.fill", "folder.badge.gearshape", "folder.badge.person.crop", "archivebox", "tray",
        "tray.full", "externaldrive", "internaldrive", "server.rack", "icloud", "network", "globe",
        "house", "building.2", "briefcase", "case", "bag", "cart", "creditcard", "banknote", "chart.bar",
        "chart.pie", "doc", "doc.text", "doc.richtext", "book", "books.vertical", "bookmark", "newspaper",
        "note.text", "list.bullet", "checklist", "calendar", "clock", "tag", "flag", "star", "heart",
        "bolt", "flame", "leaf", "sun.max", "moon", "cloud", "snowflake", "drop", "hammer",
        "wrench.and.screwdriver", "gearshape", "terminal", "chevron.left.forwardslash.chevron.right",
        "curlybraces", "cpu", "memorychip", "shippingbox", "cube", "puzzlepiece", "ladybug", "ant",
        "testtube.2", "flask", "atom", "function", "photo", "camera", "film", "video", "music.note",
        "headphones", "mic", "paintbrush", "paintpalette", "pencil", "scissors", "graduationcap",
        "person", "person.2", "envelope", "paperplane", "bubble.left", "phone", "gamecontroller",
        "airplane", "car", "map", "mappin", "lock", "key", "shield", "trash", "square.grid.2x2",
        "circle.grid.3x3", "sparkles", "lightbulb", "wand.and.stars", "app", "macwindow", "display",
        "laptopcomputer", "iphone",
    ]

    /// Symbols whose name contains every word of `query` (case-insensitive; "." counts as a space).
    nonisolated static func matching(_ query: String) -> [String] {
        let words = query.lowercased().split(whereSeparator: { $0 == " " || $0 == "." })
        return symbols.filter { name in words.allSatisfy { name.contains($0) } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Search Symbols", text: $query)
                .textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: 4), count: 8), spacing: 4) {
                    ForEach(Self.matching(query), id: \.self) { name in
                        Button { onPick(name) } label: {
                            Image(systemName: name)
                                .font(.system(size: 15))
                                .frame(width: 32, height: 32)
                                .background(name == selected ? Color.accentColor.opacity(0.25) : .clear, in: .rect(cornerRadius: 6))
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .help(name)
                    }
                }
            }
            Button("Use Default Icon") { onPick(nil) }
        }
        .padding(12)
        .frame(width: 300, height: 320)
    }
}

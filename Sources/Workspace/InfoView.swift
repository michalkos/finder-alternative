import AppKit
import SwiftUI

/// The Get Info window's content: a large icon, then collapsible General, Permissions, More Info,
/// Tags and Comments sections. Controls apply their change right away (`InfoModel.apply`).
/// Reports its natural height through `onContentHeight`, so the window can fit it.
struct InfoView: View {
    static let width: CGFloat = 360

    let model: InfoModel
    let onContentHeight: (CGFloat) -> Void

    var body: some View {
        ScrollView {
            Group {
                if let info = model.info {
                    InfoContent(info: info, model: model)
                } else if let error = model.loadError {
                    Text(error)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(32)
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(32)
                }
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { onContentHeight($0) }
        }
        .frame(width: Self.width)
        .scrollBounceBehavior(.basedOnSize)
    }
}

private struct InfoContent: View {
    let info: FileInfo
    let model: InfoModel

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: info.url.path))
                .resizable()
                .frame(width: 128, height: 128)
                .padding(.vertical, 20)
            Divider()

            InfoSection("General") {
                if !info.kind.isEmpty { InfoRow("Kind") { Text(info.kind) } }
                InfoRow("Path") {
                    Text(info.url.path)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                        .help(info.url.path)
                }
                InfoRow("Size") { size }
                if let date = info.modified { InfoRow("Modified") { Text(date.formatted(date: .numeric, time: .shortened)) } }
                if let date = info.created { InfoRow("Created") { Text(date.formatted(date: .numeric, time: .shortened)) } }
                if let date = info.added { InfoRow("Added") { Text(date.formatted(date: .numeric, time: .shortened)) } }
                InfoRow("Hide Extension") { checkbox(info.hasHiddenExtension) { .hiddenExtension($0) } }
                InfoRow("Hidden") { checkbox(info.isHidden) { .hidden($0) } }
            }

            InfoSection("Permissions") {
                HStack(spacing: 0) {
                    Spacer()
                    ForEach(Permissions.Access.allCases, id: \.self) { access in
                        Text(access.letter).frame(width: Self.accessColumn)
                    }
                }
                .padding(.vertical, 7)
                ForEach(Permissions.Who.allCases, id: \.self) { who in
                    InfoRow(who.title) {
                        HStack(spacing: 0) {
                            ForEach(Permissions.Access.allCases, id: \.self) { access in
                                checkbox(info.permissions[who, access]) { isOn in
                                    var permissions = info.permissions
                                    permissions[who, access] = isOn
                                    return .permissions(permissions)
                                }
                                .frame(width: Self.accessColumn)
                            }
                        }
                    }
                }
                InfoRow("Octal") {
                    HStack(spacing: 10) {
                        Text(info.permissions.symbolic).monospaced()
                        OctalField(permissions: info.permissions) { model.apply(.permissions($0)) }
                    }
                }
                InfoRow("Owner") { accountMenu(info.owner, choices: InfoModel.users) { .owner($0) } }
                InfoRow("Group") { accountMenu(info.group, choices: InfoModel.groups) { .group($0) } }
                InfoRow("Locked") { checkbox(info.isLocked) { .locked($0) } }
            }

            if !info.details.isEmpty {
                InfoSection("More Info") {
                    ForEach(info.details, id: \.self) { detail in
                        InfoRow(detail.label) { ExpandableText(text: detail.value) }
                    }
                }
            }

            InfoSection("Tags") {
                TagEditor(tags: info.tags, availableTags: model.availableTags) { model.apply(.tags($0)) }
            }

            InfoSection("Comments") {
                CommentEditor(comment: info.comment) { model.apply(.comment($0)) }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }

    private static let accessColumn: CGFloat = 32

    @ViewBuilder private var size: some View {
        if let bytes = info.size {
            Text(Self.sizeText(bytes))
        } else {
            switch model.folderSize {
            case .notCalculated: Button("Calculate") { model.calculateFolderSize() }.controlSize(.small)
            case .calculating: ProgressView().controlSize(.small)
            case .calculated(let size):
                Text("\(Self.sizeText(size.bytes)), \(size.items) \(size.items == 1 ? "item" : "items")")
                    .multilineTextAlignment(.trailing)
            }
        }
    }

    /// "1.2 MB (1,234,567 bytes)".
    private static func sizeText(_ bytes: Int64) -> String {
        "\(bytes.formatted(.byteCount(style: .file))) (\(bytes.formatted()) bytes)"
    }

    private func checkbox(_ isOn: Bool, edit: @escaping (Bool) -> FileInfo.Edit) -> some View {
        Toggle("", isOn: Binding(get: { isOn }, set: { model.apply(edit($0)) }))
            .toggleStyle(.checkbox)
            .labelsHidden()
    }

    /// "michalkos ⌄": a borderless menu of account names with the current one checked.
    private func accountMenu(_ current: String, choices: [String], edit: @escaping (String) -> FileInfo.Edit) -> some View {
        Menu {
            Picker(current, selection: Binding(get: { current }, set: { model.apply(edit($0)) })) {
                ForEach(choices.contains(current) ? choices : [current] + choices, id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text(current)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}

// MARK: Building blocks

/// A bold title with a disclosure chevron; its rows are separated by dividers.
private struct InfoSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @State private var isExpanded = true

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack {
                    Text(title).font(.headline)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .rotationEffect(.degrees(isExpanded ? 0 : -90))
                        .foregroundStyle(.secondary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.top, 20)
            .padding(.bottom, 6)

            if isExpanded {
                Group(subviews: content) { rows in
                    ForEach(rows) { row in
                        if row.id != rows.first?.id { Divider() }
                        row
                    }
                }
            }
        }
    }
}

/// Secondary label on the left, value on the right.
private struct InfoRow<Value: View>: View {
    let label: String
    @ViewBuilder let value: Value

    init(_ label: String, @ViewBuilder value: () -> Value) {
        self.label = label
        self.value = value()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 16)
            value
        }
        .padding(.vertical, 7)
    }
}

/// Right-aligned selectable text. Long text (e.g. a download's "Where from" URL with its token) is
/// cut to a few lines until "Show More" is clicked; the choice lasts while the window is open.
private struct ExpandableText: View {
    let text: String
    @State private var isExpanded = false

    private static let collapsedLines = 3
    /// Over this many characters (or lines) counts as long; about three lines at the window's width.
    private static let longLength = 120

    private var isLong: Bool {
        text.count > Self.longLength || text.split(separator: "\n").count > Self.collapsedLines
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(text)
                .lineLimit(isLong && !isExpanded ? Self.collapsedLines : nil)
                .truncationMode(.tail)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
            if isLong {
                Button(isExpanded ? "Show Less" : "Show More") { isExpanded.toggle() }
                    .buttonStyle(.link)
                    .controlSize(.small)
            }
        }
    }
}

/// The octal mode ("755"), applied on Return; invalid input reverts.
private struct OctalField: View {
    let permissions: Permissions
    let apply: (Permissions) -> Void
    @State private var text = ""

    var body: some View {
        TextField("", text: $text)
            .labelsHidden()
            .monospaced()
            .multilineTextAlignment(.center)
            .frame(width: 52)
            .onAppear { text = permissions.octal }
            .onChange(of: permissions) { text = permissions.octal }
            .onSubmit {
                if let parsed = Permissions(octal: text), parsed != permissions { apply(parsed) } else { text = permissions.octal }
            }
    }
}

/// The item's tags as removable chips, plus a field that adds tags on Return (comma-separated),
/// suggesting known tags (`FinderTag.suggestions`) as you type.
private struct TagEditor: View {
    let tags: [String]
    let availableTags: @MainActor () -> [FinderTag]
    let apply: ([String]) -> Void
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !tags.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(tags, id: \.self) { tag in chip(tag) }
                }
            }
            TextField("Add Tags…", text: $draft)
                .textFieldStyle(.plain)
                .onSubmit(add)
                .textInputSuggestions {
                    ForEach(FinderTag.suggestions(for: draft, from: availableTags(), excluding: tags), id: \.name) { tag in
                        Label {
                            Text(tag.name)
                        } icon: {
                            Image(systemName: tag.color == nil ? "circle" : "circle.fill")
                                .foregroundStyle(tag.color?.color.map { Color(nsColor: $0) } ?? .secondary)
                        }
                        .textInputCompletion(completion(with: tag.name))
                    }
                }
        }
        .padding(.vertical, 7)
    }

    private func chip(_ tag: String) -> some View {
        HStack(spacing: 5) {
            if let color = TagColor(tagName: tag)?.color { Circle().fill(Color(nsColor: color)).frame(width: 8, height: 8) }
            Text(tag)
            Button {
                apply(tags.filter { $0 != tag })
            } label: {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Remove “\(tag)”")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(.quaternary, in: .capsule)
    }

    /// `draft` with its last comma-separated part replaced by `tag`.
    private func completion(with tag: String) -> String {
        let typed = draft.split(separator: ",", omittingEmptySubsequences: false).dropLast()
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return (typed + [tag]).joined(separator: ", ")
    }

    private func add() {
        let new = draft.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !tags.contains($0) }
        draft = ""
        if !new.isEmpty { apply(tags + Set(new).sorted()) }
    }
}

/// The Spotlight comment, saved on Return, when the field loses focus, or when the window closes.
private struct CommentEditor: View {
    let comment: String
    let apply: (String) -> Void
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("Add comments…", text: $draft, axis: .vertical)
            .textFieldStyle(.plain)
            .lineLimit(1...8)
            .focused($isFocused)
            .padding(.vertical, 7)
            .onAppear { draft = comment }
            .onChange(of: comment) { draft = comment }
            .onSubmit(save)
            .onChange(of: isFocused) { if !isFocused { save() } }
            .onDisappear(perform: save)
    }

    private func save() {
        if draft != comment { apply(draft) }
    }
}

/// Lays children out left to right, wrapping to new rows (tag chips).
private struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, point) in zip(subviews, arrange(subviews, width: bounds.width).origins) {
            subview.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            maxX = max(maxX, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (origins, CGSize(width: maxX, height: y + rowHeight))
    }
}

private extension Permissions.Who {
    var title: String {
        switch self {
        case .owner: "Owner"
        case .group: "Group"
        case .others: "Others"
        }
    }
}

private extension Permissions.Access {
    var letter: String {
        switch self {
        case .read: "R"
        case .write: "W"
        case .execute: "X"
        }
    }
}

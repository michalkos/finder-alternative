import AppKit

/// The main window's toolbar layout: which items exist (`allowedItems`, the customization
/// palette) and which show until the user customizes it (`defaultItems`). `MainWindowController`
/// is the toolbar's delegate and builds the items; AppKit autosaves the user's configuration
/// under `identifier`.
@MainActor
enum MainToolbar {
    static let identifier = "MainToolbar"
    /// Sort By menu for the active pane.
    static let sort = NSToolbarItem.Identifier("sort")
    /// Recursive search field (`PaneState.search`).
    static let search = NSToolbarItem.Identifier("search")

    // `.toggleSidebar` targets `NSSplitViewController.toggleSidebar(_:)` via the responder chain,
    // and `.sidebarTrackingSeparator` aligns with the outer split's divider.
    static let defaultItems: [NSToolbarItem.Identifier] =
        [.toggleSidebar, .sidebarTrackingSeparator]
        + [ToolbarButton.back, .forward, .viewMode].map(\.identifier) + [.flexibleSpace]
        + [ToolbarButton.newFolder, .copyPath, .copyToOther, .moveToOther, .trash, .hiddenFiles, .refresh].map(\.identifier)
        + [.space, sort, ToolbarButton.dualPane.identifier, search]

    /// Every button, the sort menu, search, and the standard spacers, each once.
    static let allowedItems: [NSToolbarItem.Identifier] =
        [.toggleSidebar, .sidebarTrackingSeparator, .space, .flexibleSpace, sort, search] + ToolbarButton.allCases.map(\.identifier)
}

/// A toolbar button that sends one `MainWindowController` action (validated, like the menus,
/// through `canPerform`). The raw value is the toolbar item identifier, stored in the autosaved
/// configuration, so don't rename cases. `viewMode` is a segmented control (one segment per
/// `PaneViewMode`) whose action reads the clicked segment.
enum ToolbarButton: String, CaseIterable {
    case back, forward, viewMode, enclosingFolder
    case newFolder, copyPath, copyToOther, moveToOther, trash, hiddenFiles, refresh, dualPane
    case quickLook, openInTerminal, openInEditor

    var identifier: NSToolbarItem.Identifier { NSToolbarItem.Identifier(rawValue) }

    /// Label (also the palette name), SF Symbol, action, tooltip (with the shortcut).
    func spec(for layout: PaneLayout) -> (label: String, symbol: String, action: Selector, toolTip: String) {
        switch self {
        case .back: ("Back", "chevron.left", #selector(MainWindowController.goBack(_:)), "Back (⌘[)")
        case .forward: ("Forward", "chevron.right", #selector(MainWindowController.goForward(_:)), "Forward (⌘])")
        case .viewMode:
            ("View", "square.grid.2x2", #selector(MainWindowController.selectViewMode(_:)), "View as list (⌘1) or icons (⌘2)")
        case .enclosingFolder:
            ("Enclosing Folder", "arrow.up", #selector(MainWindowController.goToEnclosingFolder(_:)), "Enclosing folder (⌘↑)")
        case .newFolder: ("New Folder", "folder.badge.plus", #selector(MainWindowController.newFolder(_:)), "New folder (⇧⌘N)")
        case .copyPath: ("Copy Path", "link", #selector(MainWindowController.copyPath(_:)), "Copy the selection’s path (⌥⌘C)")
        case .copyToOther: ("Copy", "doc.on.doc", #selector(MainWindowController.copyToOtherPane(_:)), "Copy to the other pane (F5)")
        case .moveToOther:
            ("Move", "arrow.right.doc.on.clipboard", #selector(MainWindowController.moveToOtherPane(_:)), "Move to the other pane (F6)")
        case .trash: ("Move to Trash", "trash", #selector(MainWindowController.moveToTrash(_:)), "Move to Trash (⌘⌫)")
        case .hiddenFiles:
            ("Hidden Files", "eye.slash", #selector(MainWindowController.toggleHiddenFiles(_:)), "Show or hide hidden files (⇧⌘.)")
        case .refresh: ("Refresh", "arrow.clockwise", #selector(MainWindowController.refresh(_:)), "Refresh (⌘R)")
        case .dualPane:
            ("Dual Pane", layout == .single ? "rectangle.split.2x1" : "rectangle",
             #selector(MainWindowController.toggleDualPane(_:)), "Show or hide the right pane (⌥⌘2)")
        case .quickLook: ("Quick Look", "eye", #selector(MainWindowController.toggleQuickLook(_:)), "Quick Look (Space)")
        case .openInTerminal:
            ("Terminal", "terminal", #selector(MainWindowController.openInTerminal(_:)), "Open the folder in Terminal")
        case .openInEditor:
            ("Editor", "chevron.left.forwardslash.chevron.right", #selector(MainWindowController.openInEditor(_:)), "Open the folder in an editor")
        }
    }
}

extension PaneViewMode {
    /// The view control's segment label and SF Symbol.
    var label: String {
        switch self {
        case .list: "List"
        case .icons: "Icons"
        }
    }

    var symbol: String {
        switch self {
        case .list: "list.bullet"
        case .icons: "square.grid.2x2"
        }
    }
}

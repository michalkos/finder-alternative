import Foundation
import Testing
@testable import FinderAlt

struct ExternalAppTests {
    private static func item(_ path: String, folder: Bool, package: Bool = false) -> FileItem {
        FileItem(
            url: URL(filePath: path), name: URL(filePath: path).lastPathComponent, isDirectory: folder || package,
            isPackage: package, size: nil, modificationDate: nil, isHidden: false, kind: ""
        )
    }

    private static func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "FinderAltTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    @Test func folderIsSingleSelectedFolderElsePaneFolder() {
        let current = URL(filePath: "/x")
        let sub = Self.item("/x/sub", folder: true)
        #expect(ExternalApp.folder(selection: [sub], current: current) == sub.url)
        #expect(ExternalApp.folder(selection: [], current: current) == current)
        #expect(ExternalApp.folder(selection: [Self.item("/x/a.txt", folder: false)], current: current) == current)
        #expect(ExternalApp.folder(selection: [Self.item("/x/A.app", folder: false, package: true)], current: current) == current)
        #expect(ExternalApp.folder(selection: [sub, Self.item("/x/other", folder: true)], current: current) == current)
        // Tag/search views have no folder of their own.
        #expect(ExternalApp.folder(selection: [], current: nil) == nil)
        #expect(ExternalApp.folder(selection: [sub], current: nil) == sub.url)
    }

    @Test func terminalDefaultsToTerminalAppAndEditorToNone() throws {
        try Self.withDefaults { defaults in
            #expect(ExternalApp.terminal.appURL(in: defaults)?.lastPathComponent == "Terminal.app")
            #expect(ExternalApp.terminal.menuTitle(in: defaults) == "Open in Terminal")
            #expect(ExternalApp.editor.appURL(in: defaults) == nil)
            #expect(ExternalApp.editor.menuTitle(in: defaults) == "Open in Editor…")
        }
    }

    @Test func chosenAppIsStoredByBundleIDAndMissingAppsFallBack() throws {
        try Self.withDefaults { defaults in
            let finder = URL(filePath: "/System/Library/CoreServices/Finder.app")
            #expect(ExternalApp.editor.choose(finder, in: defaults))
            #expect(defaults.string(forKey: ExternalApp.editor.defaultsKey) == "com.apple.finder")
            #expect(ExternalApp.editor.menuTitle(in: defaults) == "Open in Finder")

            #expect(!ExternalApp.terminal.choose(URL(filePath: "/tmp"), in: defaults))
            defaults.set("com.example.not-installed", forKey: ExternalApp.terminal.defaultsKey)
            #expect(ExternalApp.terminal.appURL(in: defaults)?.lastPathComponent == "Terminal.app")
        }
    }
}

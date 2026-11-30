import AppKit
import Testing
@testable import FinderAlt

@MainActor
struct OpenWithMenuTests {
    private let text = URL(filePath: "/test/notes.txt")
    private let image = URL(filePath: "/test/photo.png")
    private let alpha = URL(filePath: "/Applications/Alpha.app")
    private let beta = URL(filePath: "/Applications/Beta.app")
    private let preview = URL(filePath: "/Applications/Preview.app")
    private let zeta = URL(filePath: "/Applications/Zeta.app")

    @Test func listsOnlyCommonHandlersWithTheSharedDefaultFirst() {
        let apps = OpenWithMenu.applications(
            for: [text, image],
            handlers: { $0 == text ? [beta, zeta, alpha, preview, zeta] : [zeta, beta, alpha] },
            defaultHandler: { _ in zeta },
            name: { $0.deletingPathExtension().lastPathComponent }
        )

        #expect(apps.map(\.url) == [zeta, alpha, beta])
        #expect(apps.map(\.isDefault) == [true, false, false])
    }

    @Test func differentDefaultsLeaveCommonHandlersUnmarked() {
        let apps = OpenWithMenu.applications(
            for: [text, image],
            handlers: { _ in [beta, alpha] },
            defaultHandler: { $0 == text ? alpha : beta },
            name: { $0.deletingPathExtension().lastPathComponent }
        )

        #expect(apps.map(\.url) == [alpha, beta])
        #expect(apps.allSatisfy { !$0.isDefault })
    }

    @Test func lookupStopsWhenTheSelectionHasNoCommonHandler() {
        let third = URL(filePath: "/test/report.pdf")
        var lookedUp: [URL] = []
        let apps = OpenWithMenu.applications(
            for: [text, image, third],
            handlers: {
                lookedUp.append($0)
                return $0 == text ? [alpha] : [preview]
            },
            defaultHandler: { _ in nil },
            name: { $0.deletingPathExtension().lastPathComponent }
        )

        #expect(lookedUp == [text, image])
        #expect(apps.isEmpty)
    }

    @Test func otherUsesTheSelectionSnapshot() throws {
        let file = FileItem(
            url: text, name: "notes.txt", isDirectory: false, isPackage: false,
            size: nil, modificationDate: nil, isHidden: false, kind: ""
        )
        let menu = try #require(OpenWithMenu.make(for: [file]))
        let other = try #require(menu.items.last)
        let choice = try #require(other.representedObject as? OpenWithMenu.Choice)

        #expect(other.title == "Other…")
        #expect(choice.files == [text])
        #expect(choice.application == nil)
    }
}

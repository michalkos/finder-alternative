import Foundation
import Testing
@testable import FinderAlt

struct OpenRequestTests {
    let kinds: [String: OpenRequest.ItemKind] = [
        "/a": .folder, "/a/sub": .folder, "/a/x.txt": .file, "/a/y.txt": .file,
        "/a/Tool.app": .package, "/b/z.txt": .file,
    ]

    func request(_ paths: String...) -> OpenRequest? {
        OpenRequest(urls: paths.map { URL(filePath: $0) }) { kinds[$0.path] }
    }

    @Test func folderOpensItself() {
        let result = request("/a/sub/", "/a/x.txt")
        #expect(result == OpenRequest(folder: URL(filePath: "/a/sub/"), selection: []))
        #expect(result?.opensFolder == true)
    }

    @Test func fileRevealsInParentSelectingSiblingsOnly() {
        let result = request("/a/x.txt", "/b/z.txt", "/a/sub/", "/a/y.txt")
        #expect(result == OpenRequest(
            folder: URL(filePath: "/a/"),
            selection: [URL(filePath: "/a/x.txt"), URL(filePath: "/a/sub/"), URL(filePath: "/a/y.txt")]
        ))
    }

    @Test func packageIsRevealedNotOpened() {
        #expect(request("/a/Tool.app") == OpenRequest(folder: URL(filePath: "/a/"), selection: [URL(filePath: "/a/Tool.app/")]))
    }

    @Test func revealSelectsFolderInItsParent() {
        let result = OpenRequest(urls: [URL(filePath: "/a/sub/"), URL(filePath: "/a/x.txt")], revealingFolders: true) { kinds[$0.path] }
        #expect(result == OpenRequest(folder: URL(filePath: "/a/"), selection: [URL(filePath: "/a/sub/"), URL(filePath: "/a/x.txt")]))
        #expect(result?.opensFolder == false)
    }

    /// "Show in Finder" sends a list of file descriptors (or a single one) as the direct object.
    @Test func revealEventFileURLs() throws {
        let a = URL(filePath: "/a/x.txt"), b = URL(filePath: "/a/sub/")
        func event(_ object: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
            let event = NSAppleEventDescriptor(
                eventClass: AEEventClass(kAEMiscStandards), eventID: AEEventID(kAEMakeObjectsVisible),
                targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
            )
            event.setParam(object, forKeyword: keyDirectObject)
            return event
        }
        let list = NSAppleEventDescriptor.list()
        list.insert(NSAppleEventDescriptor(fileURL: a), at: 1)
        list.insert(NSAppleEventDescriptor(fileURL: b), at: 2)
        #expect(OpenRequest.fileURLs(inDirectObjectOf: event(list)).map(\.path) == [a.path, b.path])
        #expect(OpenRequest.fileURLs(inDirectObjectOf: event(NSAppleEventDescriptor(fileURL: a))).map(\.path) == [a.path])
        #expect(OpenRequest.fileURLs(inDirectObjectOf: NSAppleEventDescriptor.list()).isEmpty)
    }

    @Test func missingAndNonFileURLsAreSkipped() {
        let urls = [URL(string: "https://example.com/a")!, URL(filePath: "/missing/q.txt"), URL(filePath: "/b/z.txt")]
        let result = OpenRequest(urls: urls) { kinds[$0.path] }
        #expect(result == OpenRequest(folder: URL(filePath: "/b/"), selection: [URL(filePath: "/b/z.txt")]))
        #expect(request("/missing") == nil)
    }

    /// The selection must equal the URLs the pane's listing produces, or `PaneState` drops it.
    /// The temp dir lives under the `/var` → `/private/var` symlink, which the listing resolves.
    @Test func selectionMatchesDirectoryListingURLs() async throws {
        let dir = try TempDirectory()
        let file = try dir.file("x.txt")
        let package = try dir.folder("Tool.app")
        try dir.file("Tool.app/Contents/Info.plist")
        let folder = try dir.folder("sub")

        let urls = [file, package, folder].map(OpenRequest.resolvingParentSymlinks)
        let result = try #require(OpenRequest(urls: urls, kind: OpenRequest.diskKind(of:)))
        let listed = try await DirectoryLoader().load(result.folder, includeHidden: false).map(\.url)
        #expect(result.selection == Set(listed))
        #expect(OpenRequest(urls: [folder], kind: OpenRequest.diskKind(of:))?.folder.path == folder.path)
    }

    @Test(arguments: [
        ("/usr/local", "/usr/local"),
        ("  '/usr/local/'\n", "/usr/local"),
        ("\"/Library/Application Support\"", "/Library/Application Support"),
        ("sub/../other", "/base/other"),
        ("..", "/"),
        ("file:///tmp/a%20b", "/tmp/a b"),
        ("~", URL.homeDirectory.path(percentEncoded: false)),
    ])
    func typedPathResolves(input: String, expected: String) throws {
        let url = try #require(OpenRequest.typedURL(input, relativeTo: URL(filePath: "/base/", directoryHint: .isDirectory)))
        #expect(url.path(percentEncoded: false).trimmingSuffix("/") == expected.trimmingSuffix("/"))
    }

    @Test func emptyTypedPathIsNil() {
        #expect(OpenRequest.typedURL("  \"\" ", relativeTo: URL(filePath: "/")) == nil)
    }
}

private extension String {
    func trimmingSuffix(_ suffix: String) -> String { count > 1 && hasSuffix(suffix) ? String(dropLast(suffix.count)) : self }
}

import CoreServices
import Foundation
import Testing
@testable import FinderAlt

struct DirectoryLoaderTests {
    let loader = DirectoryLoader()

    @Test func listsImmediateChildrenWithMetadata() async throws {
        let dir = try TempDirectory()
        try dir.file("notes.txt", contents: "hello")
        try dir.file("Sub/nested.txt")

        let items = try await loader.load(dir.url)

        #expect(items.map(\.name).sorted() == ["Sub", "notes.txt"])
        let file = try #require(items.first { $0.name == "notes.txt" })
        #expect(!file.isDirectory)
        #expect(file.size == 5)
        #expect(file.modificationDate != nil)
        #expect(!file.kind.isEmpty)
        let folder = try #require(items.first { $0.name == "Sub" })
        #expect(folder.isFolder)
        #expect(folder.size == nil)
    }

    @Test func fillsDatesTagsAndOnlyRequestedExtras() async throws {
        let dir = try TempDirectory()
        var file = try dir.file("tagged.txt")
        var values = URLResourceValues()
        values.tagNames = ["Red"]
        try file.setResourceValues(values)

        let plain = try #require(try await loader.load(dir.url).first)
        #expect(plain.creationDate != nil)
        #expect(plain.dateAdded != nil)
        #expect(plain.tags == ["Red"])
        #expect(plain.version == nil && plain.comment == nil && plain.lastOpenedDate == nil)
    }

    /// Version comes from Spotlight, so it needs an indexed item: a system app. Where Spotlight has no
    /// version for it (indexing off, e.g. on CI), only the not-requested half is checked.
    @Test func readsSpotlightVersionOnlyWhenRequested() async throws {
        let calculator = URL(filePath: "/System/Applications/Calculator.app")
        let plain = try #require(try await loader.items(at: [calculator]).first)
        #expect(plain.version == nil)
        let indexed = MDItemCreateWithURL(nil, calculator as CFURL).flatMap { MDItemCopyAttribute($0, kMDItemVersion) } != nil
        guard indexed else { return }
        let withVersion = try #require(try await loader.items(at: [calculator], extras: [.version]).first)
        #expect(withVersion.version?.isEmpty == false)
    }

    @Test func hiddenFilesExcludedUnlessRequested() async throws {
        let dir = try TempDirectory()
        try dir.file(".secret")
        try dir.file("visible")

        let defaultNames = try await loader.load(dir.url).map(\.name)
        #expect(defaultNames == ["visible"])

        let all = try await loader.load(dir.url, includeHidden: true)
        #expect(all.map(\.name).sorted() == [".secret", "visible"])
        #expect(all.first { $0.name == ".secret" }?.isHidden == true)
    }

    @Test func packagesAreTreatedAsFiles() async throws {
        let dir = try TempDirectory()
        try dir.folder("Tool.app/Contents")

        let app = try #require(try await loader.load(dir.url).first)
        #expect(app.isDirectory)
        #expect(app.isPackage)
        #expect(!app.isFolder)
    }

    @Test func resolvesSymbolicLinksWhenOpened() async throws {
        let dir = try TempDirectory()
        let folder = try dir.folder("Folder")
        let file = try dir.file("Notes.txt")
        let app = try dir.folder("Tool.app/Contents").deletingLastPathComponent()
        for (name, destination) in [
            ("hop", "Folder"), ("link-1", "hop"), ("link-2", "Notes.txt"), ("link-3", "Tool.app"),
            ("link-4", "missing"), ("link-5", "link-5"),
        ] {
            try FileManager.default.createSymbolicLink(
                atPath: dir.url.appending(path: name).path, withDestinationPath: destination
            )
        }

        let links = try await loader.load(dir.url)
            .filter { $0.name.hasPrefix("link-") }
            .sorted { $0.name < $1.name }
        #expect(links.count == 5)
        #expect(links.allSatisfy { $0.isSymbolicLink && !$0.isFolder })

        let targets = await FileItem.resolveOpenTargets(links)
        #expect(targets.map(\.url.path) == [folder, file, app].map { OpenRequest.resolvingParentSymlinks($0).path })
        #expect(targets.map(\.isFolder) == [true, false, false])
    }

    @Test func honorsCancellation() async throws {
        let dir = try TempDirectory()
        try dir.file("a")

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await loader.load(dir.url)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func unreadableFolderSurfacesPermissionDenied() async throws {
        let dir = try TempDirectory()
        let locked = try dir.folder("locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        await #expect(throws: DirectoryLoadError.permissionDenied) { try await loader.load(locked) }
    }

    @Test func missingFolderAndFileSurfaceTypedErrors() async throws {
        let dir = try TempDirectory()
        let file = try dir.file("plain.txt")

        await #expect(throws: DirectoryLoadError.notFound) { try await loader.load(dir.url.appending(path: "nope")) }
        await #expect(throws: DirectoryLoadError.notADirectory) { try await loader.load(file) }
    }

    // MARK: Recursive search

    private func searchNames(
        _ query: String, in root: URL, includeHidden: Bool = false, limit: Int = .max
    ) async throws -> [String] {
        var names: [String] = []
        for try await batch in loader.search(query, in: root, includeHidden: includeHidden, limit: limit) {
            names += batch.map(\.name)
        }
        return names.sorted()
    }

    @Test func searchFindsNameMatchesAtAnyDepth() async throws {
        let dir = try TempDirectory()
        try dir.file("Report.pdf")
        try dir.file("a/b/c/old-report.txt")
        try dir.folder("a/reports")
        try dir.file("a/notes.txt")

        #expect(try await searchNames("REPORT", in: dir.url) == ["Report.pdf", "old-report.txt", "reports"])
    }

    @Test func searchSkipsHiddenItemsAndPackageContentsUnlessAsked() async throws {
        let dir = try TempDirectory()
        try dir.file(".git/match-inside-hidden")
        try dir.file(".match-hidden")
        try dir.file("Tool.app/Contents/match-in-package")
        try dir.file("match.txt")

        #expect(try await searchNames("match", in: dir.url) == ["match.txt"])
        #expect(try await searchNames("match", in: dir.url, includeHidden: true) == [".match-hidden", "match-inside-hidden", "match.txt"])
    }

    @Test func searchStopsAtLimit() async throws {
        let dir = try TempDirectory()
        for index in 0..<5 { try dir.file("f\(index)/hit\(index)") }
        #expect(try await searchNames("hit", in: dir.url, limit: 3).count == 3)
    }

    @Test func searchStreamsBatchesAsFound() async throws {
        let dir = try TempDirectory()
        for index in 0..<3 { try dir.file("f\(index)/hit\(index)") }
        var batches = 0
        for try await _ in loader.search("hit", in: dir.url, batchInterval: .zero) { batches += 1 }
        #expect(batches == 3)
    }

    @Test func searchYieldsTheFoldersOwnMatchesFirstThenShallowerOnes() async throws {
        let dir = try TempDirectory()
        try dir.file("a/b/hit-deep")
        try dir.file("a/hit-mid")
        try dir.file("hit-top")
        var batches: [[String]] = []
        // A long interval: only the immediate root-level batch and the final one are yielded.
        for try await batch in loader.search("hit", in: dir.url, batchInterval: .seconds(60)) {
            batches.append(batch.map(\.name))
        }
        #expect(batches == [["hit-top"], ["hit-mid", "hit-deep"]])
    }

    @Test func searchFollowsSymlinkedRoot() async throws {
        let dir = try TempDirectory()
        try dir.file("real/hit.txt")
        let link = dir.url.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dir.url.appending(path: "real"))
        #expect(try await searchNames("hit", in: link) == ["hit.txt"])
    }

    @Test func searchOfMissingRootFails() async throws {
        let dir = try TempDirectory()
        await #expect(throws: DirectoryLoadError.notFound) { try await searchNames("x", in: dir.url.appending(path: "nope")) }
    }

    @Test func kindsAreLookedUpOncePerExtension() throws {
        let dir = try TempDirectory()
        let urls = try ["a.txt", "b.txt", "C.TXT", "d.pdf", "noext", "other"].map { try dir.file($0) }
        let folder = try dir.folder("Sub"), app = try dir.folder("X.app")
        var kinds = DirectoryLoader.KindCache()
        func kind(_ url: URL, folder: Bool = false, package: Bool = false, special: Bool = false) -> String {
            kinds.kind(of: url, isDirectory: folder, isPackage: package, isSpecial: special)
        }
        func lookedUp(_ url: URL) throws -> String { try #require(url.resourceValues(forKeys: [.localizedTypeDescriptionKey]).localizedTypeDescription) }

        for url in urls { #expect(kind(url) == (try lookedUp(url))) }
        #expect(kind(folder, folder: true) == (try lookedUp(folder)))
        #expect(kind(app, folder: true, package: true) == (try lookedUp(app)))
        #expect(kinds.lookups == 6) // txt (any case), pdf, each extensionless file, folder, package
        _ = kind(urls[0], special: true) // an alias or symlink named like a text file
        #expect(kinds.lookups == 7)
    }
}


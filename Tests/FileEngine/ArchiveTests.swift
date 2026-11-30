import Foundation
import Testing
@testable import FinderAlt

struct ArchiveTests {
    let dir: TempDirectory
    let fm = FileManager.default

    init() throws {
        dir = try TempDirectory()
    }

    /// Runs a command-line tool to completion and returns its exit status.
    @discardableResult
    private func tool(_ path: String, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// Relative path → contents ("/" for folders) of everything under `folder`.
    private func tree(_ folder: URL) -> [String: String] {
        var result: [String: String] = [:]
        let base = folder.standardizedFileURL.path + "/"
        for case let url as URL in fm.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey])! {
            let path = String(url.standardizedFileURL.path.dropFirst(base.count))
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            result[path] = isFolder ? "/" : (try? String(contentsOf: url, encoding: .utf8)) ?? "<binary>"
        }
        return result
    }

    @Test(arguments: [
        (["/x/a.txt"], [String](), "a.txt.zip"),
        (["/x/Photos"], ["Photos.zip"], "Photos 2.zip"),
        (["/x/a.txt", "/x/b"], [], "Archive.zip"),
        (["/x/a.txt", "/x/b"], ["Archive.zip", "Archive 2.zip"], "Archive 3.zip"),
    ])
    func namesLikeFinder(paths: [String], taken: [String], expected: String) {
        #expect(Archive.name(for: paths.map { URL(filePath: $0) }) { taken.contains($0) } == expected)
    }

    @Test func itemsMustShareAFolder() {
        #expect(Archive.folder(of: [URL(filePath: "/x/a"), URL(filePath: "/x/b/")]) == URL(filePath: "/x/"))
        #expect(Archive.folder(of: [URL(filePath: "/x/a"), URL(filePath: "/y/b")]) == nil)
        #expect(Archive.folder(of: []) == nil)
    }

    @Test func compressesOneFolderWithItAtTheTop() async throws {
        let folder = try dir.folder("src/Photos")
        try dir.file("src/Photos/a.txt", contents: "a")
        try dir.file("src/Photos/sub/.hidden", contents: "h")

        let result = try await FileOperationQueue().enqueue(.compress([folder])).result()
        #expect(result == [dir.url.appending(path: "src/Photos.zip")])

        let out = try dir.folder("out")
        #expect(try tool("/usr/bin/ditto", ["-x", "-k", result[0].path, out.path]) == 0)
        #expect(tree(out) == ["Photos": "/", "Photos/a.txt": "a", "Photos/sub": "/", "Photos/sub/.hidden": "h"])
    }

    @Test func compressesSeveralItemsAtTheTopLevel() async throws {
        let a = try dir.file("src/a.txt", contents: "a")
        let sub = try dir.folder("src/sub")
        try dir.file("src/sub/b.txt", contents: "b")
        try dir.file("src/Archive.zip") // taken

        let result = try await FileOperationQueue().enqueue(.compress([a, sub])).result()
        #expect(result.map(\.lastPathComponent) == ["Archive 2.zip"])

        let out = try dir.folder("out")
        #expect(try tool("/usr/bin/ditto", ["-x", "-k", result[0].path, out.path]) == 0)
        #expect(tree(out) == ["a.txt": "a", "sub": "/", "sub/b.txt": "b"])
        // The staging copies are gone, the originals stay.
        #expect(try fm.contentsOfDirectory(atPath: a.deletingLastPathComponent().path).sorted() == ["Archive 2.zip", "Archive.zip", "a.txt", "sub"])
    }

    @Test func encryptedArchiveOpensOnlyWithItsPassword() async throws {
        let a = try dir.file("src/a.txt", contents: "secret")
        let sub = try dir.folder("src/sub")
        try dir.file("src/sub/b.txt", contents: "b")
        let password = #"p4ss "word" $x\"#

        let result = try await FileOperationQueue().enqueue(.compress([a, sub], password: password)).result()
        #expect(result.map(\.lastPathComponent) == ["Archive.zip"])

        let wrong = try dir.folder("wrong")
        #expect(try tool("/usr/bin/unzip", ["-P", "nope", result[0].path, "-d", wrong.path]) != 0)
        #expect(tree(wrong)["a.txt"] == nil)
        let out = try dir.folder("out")
        #expect(try tool("/usr/bin/unzip", ["-P", password, result[0].path, "-d", out.path]) == 0)
        #expect(tree(out) == ["a.txt": "secret", "sub": "/", "sub/b.txt": "b"])
    }

    @Test func rejectsTooLongPassword() async throws {
        let a = try dir.file("src/a.txt")
        let job = await FileOperationQueue().enqueue(.compress([a], password: String(repeating: "x", count: 81)))
        await #expect(throws: FileOperationError.self) { try await job.result() }
        #expect(try fm.contentsOfDirectory(atPath: dir.url.appending(path: "src").path) == ["a.txt"])
    }

    @Test func cancelRemovesPartialArchive() async throws {
        // Random data compresses slowly enough to cancel midway.
        var chunk = Data(count: 4 << 20)
        chunk.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        let big = try dir.file("src/big.bin")
        let handle = try FileHandle(forWritingTo: big)
        for _ in 0..<32 { handle.write(chunk) }
        try handle.close()

        let archive = dir.url.appending(path: "src/big.bin.zip")
        let job = await FileOperationQueue().enqueue(.compress([big]))
        for _ in 0..<200 where !fm.fileExists(atPath: archive.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        job.cancel()
        await #expect(throws: CancellationError.self) { try await job.result() }
        #expect(try fm.contentsOfDirectory(atPath: dir.url.appending(path: "src").path) == ["big.bin"])
    }
}

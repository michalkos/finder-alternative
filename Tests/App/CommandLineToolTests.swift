import Foundation
import Testing
@testable import Pairpane

struct CommandLineToolTests {
    private let temp: TempDirectory
    private let script: URL
    private let system: URL
    private let user: URL

    init() throws {
        temp = try TempDirectory()
        script = try temp.file("New.app/Contents/Resources/pairpane")
        system = try temp.folder("usr/local/bin")
        user = temp.url.appending(path: "home/.local/bin", directoryHint: .isDirectory)
    }

    private func install(searchPath: String = "") throws -> CommandLineTool.Installation {
        try CommandLineTool.install(script: script, systemFolder: system, userFolder: user, searchPath: searchPath)
    }

    private func destination(of link: URL) throws -> String {
        try FileManager.default.destinationOfSymbolicLink(atPath: link.path)
    }

    @Test func linksIntoWritableSystemFolder() throws {
        let installation = try install(searchPath: "/usr/bin:\(system.path)")
        #expect(installation == .init(link: system.appending(path: "pairpane"), isOnPath: true))
        #expect(try destination(of: installation.link) == script.path)
    }

    @Test func fallsBackToCreatedUserFolderWhenSystemFolderIsNotWritable() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: system.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: system.path) }
        let installation = try install(searchPath: "/usr/bin:\(system.path)")
        #expect(installation == .init(link: user.appending(path: "pairpane"), isOnPath: false))
        #expect(try destination(of: installation.link) == script.path)
        // Trailing slashes in PATH entries still match.
        #expect(try install(searchPath: user.path + "/").isOnPath)
    }

    @Test func missingSystemFolderFallsBackToUserFolder() throws {
        try FileManager.default.removeItem(at: system)
        #expect(try install().link == user.appending(path: "pairpane"))
    }

    @Test func replacesOwnLinkEvenWhenDangling() throws {
        let link = system.appending(path: "pairpane")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/Old/Gone.app/Contents/Resources/pairpane")
        _ = try install()
        #expect(try destination(of: link) == script.path)
        // Reinstalling over the current link works too.
        _ = try install()
        #expect(try destination(of: link) == script.path)
    }

    @Test func refusesForeignFileAndForeignLink() throws {
        let link = system.appending(path: "pairpane")
        try temp.file("usr/local/bin/pairpane", contents: "#!/bin/sh\n")
        #expect(throws: CommandLineTool.InstallError.foreignFile(link)) { try install() }
        #expect(try String(contentsOf: link, encoding: .utf8) == "#!/bin/sh\n")

        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/opt/homebrew/bin/pairpane")
        #expect(throws: CommandLineTool.InstallError.foreignFile(link)) { try install() }
        #expect(try destination(of: link) == "/opt/homebrew/bin/pairpane")
    }

    // MARK: Bundled script

    /// Runs the bundled script in `directory` with a stub `open` first on PATH that prints its
    /// arguments, so nothing is ever launched.
    private func runScript(_ arguments: [String], in directory: URL) throws -> (status: Int32, stdout: String, stderr: String) {
        let bundled = try #require(Bundle.main.url(forResource: "pairpane", withExtension: nil))
        let stub = try temp.file("stub/open", contents: "#!/bin/sh\nprintf '%s\\n' \"$@\"\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = [bundled.path] + arguments
        process.currentDirectoryURL = directory
        process.environment = ["PATH": "\(stub.deletingLastPathComponent().path):/usr/bin:/bin"]
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let stdout = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let stderr = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, stdout, stderr)
    }

    @Test func scriptRejectsMissingPathBeforeLaunching() throws {
        let work = try temp.folder("work")
        let result = try runScript([".", "missing.txt"], in: work)
        #expect(result.status == 1)
        #expect(result.stderr == "pairpane: no such file or directory: missing.txt\n")
        #expect(result.stdout.isEmpty)
    }

    @Test func scriptOpensAbsolutePathsByBundleID() throws {
        let work = try temp.folder("work/sub")
        try temp.file("work/a.txt")
        // The shell reports the real working directory (`/private/var/…` for the temp dir's `/var/…`).
        let real = try #require(realpath(work.path, nil))
        defer { free(real) }
        let sub = String(cString: real)
        let parent = URL(filePath: sub).deletingLastPathComponent().path
        let noArguments = try runScript([], in: work)
        #expect(noArguments.status == 0)
        #expect(noArguments.stdout == "-b\napp.pairpane.Pairpane\n\(sub)\n")
        let relative = try runScript(["..", "../a.txt", "/"], in: work)
        #expect(relative.stdout == "-b\napp.pairpane.Pairpane\n\(parent)\n\(parent)/a.txt\n/\n")
    }
}

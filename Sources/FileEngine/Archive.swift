import Darwin
import Foundation

/// `FileOperation.compress`: a `.zip` of items next to them, as Finder's Compress makes it. Plain
/// archives come from `/usr/bin/ditto`, encrypted ones (ZipCrypto) from `/usr/bin/zip -e`, whose
/// password is typed into its terminal prompt through a pty, never passed as an argument (`-P`
/// would show it in `ps`).
enum Archive {
    /// The longest password `zip` reads (its `IZ_PWLEN`); with a longer one it asks again forever.
    static let maxPasswordLength = 80

    /// The folder holding all of `urls`, or nil if they're in several folders (or there are none).
    static func folder(of urls: [URL]) -> URL? {
        let folders = Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL.path })
        guard folders.count == 1 else { return nil }
        return urls.first?.deletingLastPathComponent()
    }

    /// Finder's archive name: `Name.zip` for one item (`a.txt.zip` for a file), `Archive.zip` for
    /// several, then `… 2.zip`, `… 3.zip` while taken.
    static func name(for sources: [URL], isTaken: (String) -> Bool) -> String {
        let stem = sources.count == 1 ? sources[0].lastPathComponent : "Archive"
        var name = "\(stem).zip", number = 2
        while isTaken(name) {
            name = "\(stem) \(number).zip"
            number += 1
        }
        return name
    }

    /// Zips `sources` (all in one folder) into a free name in that folder and returns the archive.
    /// Several items are staged (cloned on APFS) into a temporary folder so the archive holds them at
    /// its top level. On failure or cancellation the partial archive is removed.
    static func create(
        _ sources: [URL],
        password: String?,
        report: @Sendable (FileOperationProgress) -> Void
    ) async throws -> URL {
        guard let folder = folder(of: sources) else { throw FileOperationError.compressFailed("The items must be in the same folder.") }
        if let password, password.isEmpty || password.utf8.count > maxPasswordLength {
            throw FileOperationError.compressFailed("The password must be 1 to \(maxPasswordLength) bytes long (accented and non-Latin characters take 2 or more).")
        }
        let archive = folder.appending(path: name(for: sources) { FileOperationRunner.exists(folder.appending(path: $0)) })
        report(FileOperationProgress(totalItems: sources.count, currentItem: sources.first))
        do {
            if let password {
                // Relative paths (from the items' folder) are what the archive stores; "./" keeps a leading "-" from being an option.
                let items = sources.map { "./" + $0.lastPathComponent }
                try await run("/usr/bin/zip", ["-q", "-r", "-y", "-e", "./" + archive.lastPathComponent] + items, in: folder, password: password)
            } else if sources.count == 1 {
                try await run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", sources[0].path, archive.path], in: folder)
            } else {
                let staging = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
                defer { try? FileManager.default.removeItem(at: staging) }
                for source in sources {
                    try Task.checkCancellation()
                    try FileManager.default.copyItem(at: source, to: staging.appending(path: source.lastPathComponent))
                }
                try await run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", staging.path, archive.path], in: folder)
            }
        } catch {
            try? FileManager.default.removeItem(at: archive)
            throw error
        }
        report(FileOperationProgress(completedItems: sources.count, totalItems: sources.count, currentItem: sources.last))
        return archive
    }

    /// Runs `tool` in `folder` on a new pty and answers its two "password:" prompts (enter, verify)
    /// with `password`. A session-leader `sh` opens the pty, which makes it its controlling terminal
    /// (`zip` reads the password from /dev/tty), sets it raw (so control characters are passed
    /// literally and echo is off), then execs the tool. Task cancellation SIGTERMs the tool.
    /// Throws the tool's last line of output if it fails.
    private static func run(_ tool: String, _ arguments: [String], in folder: URL, password: String? = nil) async throws {
        let master = posix_openpt(O_RDWR | O_NOCTTY)
        guard master >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(master) }
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        var ttyName = [CChar](repeating: 0, count: 128)
        guard grantpt(master) == 0, unlockpt(master) == 0, ptsname_r(master, &ttyName, ttyName.count) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        let ttyPath = String(decoding: ttyName.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let script = #"exec <"$1" >"$1" 2>&1; cd -- "$2" || exit 1; /bin/stty raw -echo || exit 1; shift 2; exec "$@""#
        let argv = (["/bin/sh", "-c", script, "sh", ttyPath, folder.path, tool] + arguments).map { strdup($0) }
        defer { argv.forEach { free($0) } }
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var spawnedPID: pid_t = 0
        let spawned = posix_spawn(&spawnedPID, "/bin/sh", nil, &attributes, argv + [nil], environ)
        guard spawned == 0 else { throw POSIXError(POSIXErrorCode(rawValue: spawned) ?? .EIO) }
        let pid = spawnedPID // immutable copy: the closures below (one @Sendable) capture it

        let (status, output) = await withTaskCancellationHandler {
            var output = "", answered = 0, status: Int32 = 0, exited = false
            var buffer = [UInt8](repeating: 0, count: 4096)
            var poller = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
            // Poll rather than block on read: the master reads no EOF if the tool dies before opening the pty.
            while true {
                if poll(&poller, 1, 100) > 0 {
                    let count = read(master, &buffer, buffer.count)
                    guard count > 0 else { break } // EOF/EIO: the tool closed the terminal
                    output += String(decoding: buffer[..<count], as: UTF8.self)
                    guard let password else { continue }
                    let prompts = output.components(separatedBy: "password:").count - 1
                    if prompts > 2 { kill(pid, SIGTERM) } // asks again: rejected the password
                    while answered < min(prompts, 2) {
                        answered += 1
                        _ = (password + "\n").withCString { write(master, $0, strlen($0)) }
                    }
                } else if exited {
                    break // exited, and its last output is read
                } else {
                    exited = waitpid(pid, &status, WNOHANG) == pid
                }
            }
            while !exited, waitpid(pid, &status, 0) < 0, errno == EINTR {}
            return (status, output)
        } onCancel: {
            kill(pid, SIGTERM)
        }

        try Task.checkCancellation()
        let exitedCleanly = status & 0x7f == 0 && (status >> 8) & 0xff == 0
        guard !exitedCleanly else { return }
        let lastLine = output.split(whereSeparator: \.isNewline).last { !$0.allSatisfy(\.isWhitespace) }
        throw FileOperationError.compressFailed(lastLine.map { String($0).trimmingCharacters(in: .whitespaces) } ?? "\(tool) failed.")
    }
}

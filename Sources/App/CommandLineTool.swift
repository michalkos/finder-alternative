import AppKit

/// The bundled `pairpane` shell script (`Contents/Resources/pairpane`: opens folders / reveals files in the active
/// pane via `open -b`) and its installation as a symlink on the user's PATH, from Settings ▸ General
/// and the app menu (Install Command-Line Tool…). No admin prompt: `/usr/local/bin` only when it's
/// writable, else `~/.local/bin`.
enum CommandLineTool {
    static let name = "pairpane"

    struct Installation: Equatable {
        var link: URL
        /// The link's folder is on the user's shell PATH (else `pairpane` needs the full path until it's added).
        var isOnPath: Bool
    }

    enum InstallError: LocalizedError, Equatable {
        case missingScript
        /// Something that isn't our symlink already sits at the link path; it's never replaced.
        case foreignFile(URL)

        var errorDescription: String? {
            switch self {
            case .missingScript: "The command-line tool is missing from the app bundle."
            case .foreignFile(let url): "\(url.path) already exists and doesn't belong to Pairpane. Remove it, then try again."
            }
        }
    }

    static let systemFolder = URL(filePath: "/usr/local/bin", directoryHint: .isDirectory)
    static let userFolder = URL.homeDirectory.appending(path: ".local/bin", directoryHint: .isDirectory)

    /// Links `script` as `pairpane` into `systemFolder` if it's writable, else into `userFolder` (created if
    /// needed). An existing link of ours (into any app's `Contents/Resources/pairpane`, e.g. an older or moved
    /// build) is replaced; any other file there is refused. `searchPath` is a `PATH` value.
    static func install(
        script: URL, systemFolder: URL = systemFolder, userFolder: URL = userFolder,
        searchPath: String, fileManager: FileManager = .default
    ) throws -> Installation {
        let folder = fileManager.isWritableFile(atPath: systemFolder.path) ? systemFolder : userFolder
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let link = folder.appending(path: name)
        // `attributesOfItem` doesn't follow links, so a dangling link counts as existing too.
        if (try? fileManager.attributesOfItem(atPath: link.path)) != nil {
            guard let destination = try? fileManager.destinationOfSymbolicLink(atPath: link.path),
                  destination.hasSuffix(".app/Contents/Resources/\(name)")
            else { throw InstallError.foreignFile(link) }
            try fileManager.removeItem(at: link)
        }
        try fileManager.createSymbolicLink(at: link, withDestinationURL: script)
        let onPath = searchPath.split(separator: ":").contains { URL(filePath: String($0)).standardizedFileURL.path == folder.standardizedFileURL.path }
        return Installation(link: link, isOnPath: onPath)
    }

    /// Installs the bundled script and shows the result (path, PATH hint or error) in an alert, as a
    /// sheet on the key window (Settings or the main window) when there is one.
    @MainActor
    static func installShowingResult() async {
        let alert = NSAlert()
        do {
            let installation = try await installBundledScript()
            alert.messageText = "Installed “\(name)” at \(installation.link.path)"
            var info = "In Terminal, “\(name)” opens the current folder and “\(name) <path>” opens a folder or reveals a file."
            if !installation.isOnPath {
                let folder = installation.link.deletingLastPathComponent().path
                let home = URL.homeDirectory.path
                let inHome = folder.hasPrefix(home + "/") ? String(folder.dropFirst(home.count)) : nil
                info += "\n\n\(inHome.map { "~\($0)" } ?? folder) isn't on your PATH. Add it in your shell profile (e.g. ~/.zshrc):\n"
                    + "export PATH=\"\(inHome.map { "$HOME\($0)" } ?? folder):$PATH\""
            }
            alert.informativeText = info
        } catch {
            alert.alertStyle = .warning
            alert.messageText = "Couldn’t install “\(name)”"
            alert.informativeText = error.localizedDescription
        }
        if let window = NSApp.keyWindow {
            await alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    @concurrent
    private static func installBundledScript() async throws -> Installation {
        guard let script = Bundle.main.url(forResource: name, withExtension: nil) else { throw InstallError.missingScript }
        return try install(script: script, searchPath: shellSearchPath())
    }

    /// The PATH the user's interactive login shell sets up (GUI apps don't inherit it); the app's own
    /// PATH if the shell can't be run or takes over 3 s. The PATH is read between markers, so banners
    /// and logout output are ignored. Output goes to a temp file, not a pipe: a background process
    /// started by an rc file could hold a pipe open forever.
    private static func shellSearchPath() -> String {
        let fallback = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let marker = "__PAIRPANE_PATH__"
        let outputURL = FileManager.default.temporaryDirectory.appending(path: "pairpane-path-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: outputURL) }
        guard FileManager.default.createFile(atPath: outputURL.path, contents: nil),
              let output = try? FileHandle(forWritingTo: outputURL)
        else { return fallback }
        defer { try? output.close() }
        let process = Process()
        process.executableURL = URL(filePath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
        process.arguments = ["-ilc", "printf '\(marker)%s\(marker)' \"$PATH\""]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        guard (try? process.run()) != nil else { return fallback }
        guard exited.wait(timeout: .now() + 3) == .success else {
            process.terminate()
            return fallback
        }
        let text = (try? String(contentsOf: outputURL, encoding: .utf8)) ?? ""
        let parts = text.components(separatedBy: marker)
        // "…banner…", PATH, "…logout output…": the PATH is the second-to-last part.
        guard parts.count >= 3 else { return fallback }
        return parts[parts.count - 2]
    }
}

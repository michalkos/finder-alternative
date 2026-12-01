import AppKit
import Testing
@testable import Pairpane

@MainActor
struct FileDropTests {
    @Test func readsOnlyFileURLsFromPasteboard() throws {
        let dir = try TempDirectory()
        let pasteboard = NSPasteboard(name: .init("PairpaneTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let files = [try dir.file("a.txt"), try dir.folder("b")]
        pasteboard.clearContents()
        pasteboard.writeObjects((files + [URL(string: "https://example.com")!]) as [NSURL])
        #expect(FileDrop.fileURLs(on: pasteboard).map(\.path) == files.map(\.path))
    }

    // MARK: Move vs copy

    private let file = URL(filePath: "/Users/me/src/a.txt")
    private let folder = URL(filePath: "/Users/me/src/sub", directoryHint: .isDirectory)
    private let target = URL(filePath: "/Users/me/dst", directoryHint: .isDirectory)

    private func transfer(
        _ sources: [URL], into folder: URL, allowed: NSDragOperation = .every, option: Bool = false, sameVolume: Bool = true
    ) -> FileDrop.Transfer? {
        FileDrop.transfer(sources, into: folder, allowed: allowed, optionHeld: option) { _, _ in sameVolume }
    }

    @Test func sameVolumeMovesOtherVolumeCopies() {
        #expect(transfer([file], into: target) == .move)
        #expect(transfer([file], into: target, sameVolume: false) == .copy)
    }

    @Test func optionCopiesEvenOnSameVolume() {
        #expect(transfer([file], into: target, option: true) == .copy)
        // AppKit narrows the source mask to `.copy` while ⌥ is held.
        #expect(transfer([file], into: target, allowed: .copy) == .copy)
    }

    @Test func commandForcesMoveAcrossVolumes() {
        // AppKit narrows the mask to `.generic` while ⌘ is held.
        let result = transfer([file], into: target, allowed: .generic, sameVolume: false)
        #expect(result == .move)
        #expect(result?.dragOperation(allowed: .generic) == .generic)
    }

    @Test func sourceMaskLimitsTheChoice() {
        #expect(transfer([file], into: target, allowed: .move, sameVolume: false) == .move)
        #expect(transfer([file], into: target, allowed: .link) == nil)
        #expect(transfer([], into: target) == nil)
    }

    @Test func refusesDropsIntoDraggedFolderOrItsSubfolders() {
        #expect(transfer([folder], into: folder) == nil)
        #expect(transfer([file, folder], into: folder.appending(path: "deeper")) == nil)
        #expect(transfer([folder], into: target) == .move)
    }

    @Test func moveIntoOwnFolderIsRefusedButCopyDuplicates() {
        let own = file.deletingLastPathComponent()
        #expect(transfer([file], into: own) == nil)
        #expect(transfer([file], into: own, option: true) == .copy)
        // Only refused when every source is already there.
        #expect(transfer([file, URL(filePath: "/Users/me/other/b.txt")], into: own) == .move)
    }

    @Test func dropsIntoTheTrashMoveToTrash() throws {
        let other = URL(filePath: "/Volumes/Disk/.Trashes/\(getuid())", directoryHint: .isDirectory)
        for trash in [Trash.home, other] {
            let result = transfer([file], into: trash, option: true, sameVolume: false)
            #expect(result == .trash)
            #expect(result?.operation([file], into: trash) == .trash([file]))
            #expect(transfer([file], into: trash, allowed: .copy) == nil)
            #expect(transfer([trash.appending(path: "a.txt")], into: trash) == nil)
        }
    }
}

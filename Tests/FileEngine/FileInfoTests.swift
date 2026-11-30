import Foundation
import Testing
@testable import FinderAlt

struct FileInfoTests {
    let dir: TempDirectory

    init() throws {
        dir = try TempDirectory()
    }

    // MARK: Permissions

    @Test(arguments: [
        (UInt16(0o755), "rwxr-xr-x", "755"),
        (0o644, "rw-r--r--", "644"),
        (0o007, "------rwx", "007"),
        (0o4755, "rwxr-xr-x", "4755"),
    ])
    func permissionsFormat(mode: UInt16, symbolic: String, octal: String) {
        let permissions = Permissions(mode: mode)
        #expect(permissions.symbolic == symbolic)
        #expect(permissions.octal == octal)
    }

    @Test func permissionsParseOctal() {
        #expect(Permissions(octal: "750")?.mode == 0o750)
        #expect(Permissions(octal: "1777")?.mode == 0o1777)
        for invalid in ["", "75", "789", "17777", "abc", "-75"] {
            #expect(Permissions(octal: invalid) == nil, "\(invalid)")
        }
    }

    @Test func permissionsToggleSingleBitsKeepingSpecialBits() {
        var permissions = Permissions(mode: 0o4750)
        permissions[.others, .read] = true
        permissions[.owner, .write] = false
        #expect(permissions.mode == 0o4554)
        #expect(permissions[.group, .execute])
        #expect(!permissions[.others, .write])
    }

    // MARK: Reading and editing

    @Test func readsFileBasics() throws {
        let url = try dir.file("note.txt", contents: "hello")
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)
        let info = try FileInfo.load(url)
        #expect(!info.isDirectory)
        #expect(info.size == 5)
        #expect(info.permissions.mode == 0o640)
        #expect(info.owner == NSUserName())
        #expect(!info.isLocked && !info.isHidden)
        #expect(info.tags.isEmpty && info.comment.isEmpty)
        #expect(try FileInfo.load(dir.folder("sub")).size == nil)
    }

    @Test func editsRoundTrip() throws {
        let url = try dir.file("a.txt")
        let edits: [FileInfo.Edit] = [
            .permissions(Permissions(mode: 0o600)), .hidden(true), .hiddenExtension(true),
            .tags(["Red", "Project X"]), .comment("Draft – needs review"),
        ]
        for edit in edits { try edit.applyNow(to: url) }
        let info = try FileInfo.load(url)
        #expect(info.permissions.mode == 0o600)
        #expect(info.isHidden)
        #expect(info.hasHiddenExtension)
        #expect(info.tags == ["Red", "Project X"])
        #expect(info.comment == "Draft – needs review")

        try FileInfo.Edit.comment("").applyNow(to: url)
        try FileInfo.Edit.comment("").applyNow(to: url) // removing a missing comment is fine
        #expect(try FileInfo.load(url).comment.isEmpty)
    }

    @Test func lockedItemRejectsEditsUntilUnlocked() throws {
        let url = try dir.file("locked.txt")
        try FileInfo.Edit.locked(true).applyNow(to: url)
        defer { try? FileInfo.Edit.locked(false).applyNow(to: url) } // or the temp dir can't be removed
        #expect(try FileInfo.load(url).isLocked)
        let readOnly = FileInfo.Edit.permissions(Permissions(mode: 0o400))
        #expect(throws: (any Error).self) { try readOnly.applyNow(to: url) }
        try FileInfo.Edit.locked(false).applyNow(to: url)
        try readOnly.applyNow(to: url)
        #expect(try FileInfo.load(url).permissions.mode == 0o400)
    }

    @Test func folderSizeCountsNestedAndHiddenItems() async throws {
        let folder = try dir.folder("tree")
        try dir.file("tree/a.txt", contents: "12345")
        try dir.file("tree/.hidden", contents: "12")
        try dir.file("tree/sub/b.txt", contents: "123")
        let size = try await FileInfo.folderSize(of: folder)
        #expect(size == FileInfo.FolderSize(bytes: 10, items: 4)) // a.txt, .hidden, sub, sub/b.txt
    }
}

import Foundation
import Testing
@testable import FinderAlt

struct RenameSelectionTests {
    @Test(arguments: [
        ("report.pdf", false, 6),
        ("archive.tar.gz", false, 11), // only the last extension is left out, like Finder
        ("Safari.app", false, 6), // packages are files here
        (".zshrc", false, 6), // a leading dot isn't an extension
        ("README", false, 6),
        ("v1.2", true, 4), // folders select their whole name
        ("café.txt", false, 4),
    ])
    func selectsStemOfFiles(name: String, isFolder: Bool, length: Int) {
        #expect(FileListViewController.renameSelection(for: name, isFolder: isFolder) == NSRange(location: 0, length: length))
    }
}

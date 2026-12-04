import Foundation
import Testing
@testable import Pairpane

struct FileSortDescriptorTests {
    private static func item(
        _ name: String, folder: Bool = false, size: Int? = nil, date: TimeInterval = 0, kind: String = "Document"
    ) -> FileItem {
        FileItem(
            url: URL(filePath: "/x/\(name)"), name: name, isDirectory: folder, isPackage: false,
            size: folder ? nil : size, modificationDate: Date(timeIntervalSince1970: date),
            isHidden: false, kind: folder ? "Folder" : kind
        )
    }

    private func names(_ items: [FileItem], _ key: FileSortKey, ascending: Bool = true) -> [String] {
        items.sorted(by: FileSortDescriptor(key: key, ascending: ascending)).map(\.name)
    }

    @Test func nameUsesNaturalOrderWithFoldersFirst() {
        let items = [Self.item("file10"), Self.item("File2"), Self.item("zeta", folder: true), Self.item("alpha", folder: true), Self.item("file1")]
        #expect(names(items, .name) == ["alpha", "zeta", "file1", "File2", "file10"])
        #expect(names(items, .name, ascending: false) == ["zeta", "alpha", "file10", "File2", "file1"])
    }

    @Test func packagesSortAmongFiles() {
        let app = FileItem(url: URL(filePath: "/x/A.app"), name: "A.app", isDirectory: true, isPackage: true,
                           size: nil, modificationDate: nil, isHidden: false, kind: "Application")
        #expect(names([Self.item("b"), app, Self.item("Z", folder: true)], .name) == ["Z", "A.app", "b"])
    }

    @Test func dateSortsByModificationThenName() {
        let items = [Self.item("new", date: 300), Self.item("old", date: 100), Self.item("b-mid", date: 200), Self.item("a-mid", date: 200)]
        #expect(names(items, .dateModified) == ["old", "a-mid", "b-mid", "new"])
        #expect(names(items, .dateModified, ascending: false) == ["new", "a-mid", "b-mid", "old"])
    }

    @Test func sizeSortsFilesKeepingFoldersFirst() {
        let items = [Self.item("big", size: 900), Self.item("dir", folder: true), Self.item("small", size: 1), Self.item("mid", size: 50)]
        #expect(names(items, .size) == ["dir", "small", "mid", "big"])
        #expect(names(items, .size, ascending: false) == ["dir", "big", "mid", "small"])
    }

    @Test func dateAddedSortsMissingDatesFirst() {
        var early = Self.item("early"), late = Self.item("late")
        early.dateAdded = Date(timeIntervalSince1970: 10)
        late.dateAdded = Date(timeIntervalSince1970: 20)
        #expect(names([late, Self.item("none"), early], .dateAdded) == ["none", "early", "late"])
    }

    @Test func kindSortsByTypeDescription() {
        let items = [Self.item("b", kind: "PDF document"), Self.item("a", kind: "Plain Text"), Self.item("c", kind: "Image")]
        #expect(names(items, .kind) == ["c", "b", "a"])
        #expect(names(items, .kind, ascending: false) == ["a", "b", "c"])
    }

    @Test func naturalOrderMatchesLocalizedStandardCompare() {
        let names = [
            "file10", "File2", "file1", "file 1", "ﬁle", "Éclair", "eclair", "e\u{301}clair", "Ｆｕｌｌ", "full", "_under",
            "-dash", ".dot", "a.b", "a b", "a_b", "Zebra", "zebra", "x9", "x09", "x009", "日本", "ÅB", "AB", "😀", "",
        ]
        let natural = NaturalOrder(names)
        for a in names.indices {
            for b in names.indices {
                #expect(natural.compare(a, b) == names[a].localizedStandardCompare(names[b]), "\(names[a]) vs \(names[b])")
            }
        }
    }

    @Test func mergingMatchesFullSortForAllKeysAndTies() {
        var existing = [
            Self.item("file10", size: 200, date: 200, kind: "Plain Text"),
            Self.item("zeta", folder: true, date: 100),
            Self.item("dup", size: 50, date: 200, kind: "Image"),
            FileItem(
                url: URL(filePath: "/x/B.app"), name: "B.app", isDirectory: true, isPackage: true,
                size: nil, modificationDate: Date(timeIntervalSince1970: 150), isHidden: false, kind: "Application"
            ),
        ]
        existing[0].dateAdded = Date(timeIntervalSince1970: 30)
        var additions = [
            Self.item("File2", size: 50, date: 300, kind: "PDF document"),
            Self.item("alpha", folder: true, date: 250),
            FileItem(
                url: URL(filePath: "/y/dup"), name: "dup", isDirectory: false, isPackage: false,
                size: 50, modificationDate: Date(timeIntervalSince1970: 200), isHidden: false, kind: "Image"
            ),
            Self.item("file1", size: 10, date: 50, kind: "Plain Text"),
        ]
        additions[3].dateAdded = Date(timeIntervalSince1970: 10)

        for key in FileSortKey.allCases {
            for ascending in [true, false] {
                let descriptor = FileSortDescriptor(key: key, ascending: ascending)
                let sortedExisting = descriptor.sorted(existing)
                let merged = descriptor.merging(additions, into: sortedExisting)
                let full = descriptor.sorted(sortedExisting + additions)
                #expect(merged == full, "\(key) ascending=\(ascending)")
                #expect(descriptor.merging([], into: sortedExisting) == sortedExisting)
                #expect(descriptor.merging(additions, into: []) == descriptor.sorted(additions))
            }
        }
    }
}

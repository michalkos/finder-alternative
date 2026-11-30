import Foundation
import Testing
@testable import FinderAlt

struct FileItemTests {
    private static func item(_ path: String, size: Int = 0) -> FileItem {
        let url = URL(filePath: path)
        return FileItem(
            url: url, name: url.lastPathComponent, isDirectory: false, isPackage: false, size: size,
            modificationDate: nil, isHidden: false, kind: "Document"
        )
    }

    @Test func equalityComparesEveryField() {
        #expect(Self.item("/x/a") == Self.item("/x/a"))
        #expect(Self.item("/x/a") != Self.item("/y/a")) // same name, other folder
        #expect(Self.item("/x/a") != Self.item("/x/a", size: 1))
    }

    @Test func matcherFindsItemsByURL() {
        for count in [1, 20] { // compared directly, then through a set
            let selected = Set((0..<count).map { URL(filePath: "/x/f\($0)") })
            let matcher = FileItemMatcher(selected)
            #expect(matcher.contains(Self.item("/x/f0")))
            #expect(!matcher.contains(Self.item("/y/f0"))) // same name elsewhere
            #expect(!matcher.contains(Self.item("/x/other")))
        }
    }
}

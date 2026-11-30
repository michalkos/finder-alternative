import AppKit
import Testing
@testable import FinderAlt

struct FileIconViewTests {
    private static func item(_ name: String, size: Int? = 10, date: TimeInterval = 0, in folder: String = "/x") -> FileItem {
        FileItem(
            url: URL(filePath: "\(folder)/\(name)"), name: name, isDirectory: false, isPackage: false,
            size: size, modificationDate: Date(timeIntervalSince1970: date), isHidden: false, kind: "Document"
        )
    }

    /// A thumbnail is reused only for the same file version at the same pixel scale.
    @Test func thumbnailKeyChangesWithFileVersionAndScale() {
        let key = ThumbnailCache.key(for: Self.item("a.png"), scale: 2)
        #expect(ThumbnailCache.key(for: Self.item("a.png"), scale: 2) == key)
        #expect(ThumbnailCache.key(for: Self.item("a.png", date: 1), scale: 2) != key)
        #expect(ThumbnailCache.key(for: Self.item("a.png", size: 11), scale: 2) != key)
        #expect(ThumbnailCache.key(for: Self.item("a.png"), scale: 1) != key)
        #expect(ThumbnailCache.key(for: Self.item("a.png", in: "/y"), scale: 2) != key)
    }

    @Test func typeSelectFindsTheFirstNameWithThePrefix() {
        let items = ["Alpha", "beta", "Bétula", "gamma"].map { Self.item($0) }
        #expect(FileIconViewController.typeSelectIndex(for: "b", in: items) == 1)
        #expect(FileIconViewController.typeSelectIndex(for: "BET", in: items) == 1)
        #expect(FileIconViewController.typeSelectIndex(for: "betu", in: items) == 2) // diacritic-insensitive
        #expect(FileIconViewController.typeSelectIndex(for: "x", in: items) == nil)
        #expect(FileIconViewController.typeSelectIndex(for: "", in: items) == nil)
    }

    /// Line 1 wraps at a word, line 2 keeps the start and end (extension) of the rest; both fit.
    @MainActor @Test func longNamesTakeTwoLinesWithTheRestMiddleTruncated() {
        let font = NSFont.systemFont(ofSize: 12)
        let width: CGFloat = 88
        func fits(_ line: Substring) -> Bool { (String(line) as NSString).size(withAttributes: [.font: font]).width <= width }

        #expect(FileIconViewController.twoLineName("a.txt", font: font, width: width) == "a.txt")
        #expect(FileIconViewController.twoLineName("Annual report.pdf", font: font, width: width) == "Annual\nreport.pdf")

        let name = "Quarterly report final final v2 really final copy (3).docx"
        let lines = FileIconViewController.twoLineName(name, font: font, width: width).split(separator: "\n")
        #expect(lines.count == 2)
        #expect(name.hasPrefix(lines[0] + " "))
        #expect(lines[1].contains("…") && lines[1].hasSuffix(").docx"))
        #expect(lines.allSatisfy(fits))
    }
}

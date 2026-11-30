import Foundation
import Testing
@testable import FinderAlt

@MainActor
struct DefaultFileViewerTests {
    /// Writes `NSFileViewer` into a scratch preferences domain, never the real global one.
    @Test func makeDefaultAndRestore() {
        let domain = "FinderAltTests-\(UUID().uuidString)" as CFString
        let viewer = DefaultFileViewer(domain: domain, ownBundleID: "com.finderalt.FinderAlt")
        defer { viewer.makeDefault(false) }
        #expect(viewer.fileViewerID == nil)
        #expect(!viewer.revealsHere)

        viewer.makeDefault(true)
        #expect(viewer.fileViewerID == "com.finderalt.FinderAlt")
        #expect(viewer.revealsHere)
        #expect(viewer.revealAppName != "Finder")

        viewer.makeDefault(false)
        #expect(viewer.fileViewerID == nil)
        #expect(!viewer.revealsHere)
        #expect(viewer.revealAppName == "Finder")
    }
}

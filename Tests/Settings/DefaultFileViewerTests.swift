import Foundation
import Testing
@testable import Pairpane

@MainActor
struct DefaultFileViewerTests {
    /// Writes `NSFileViewer` into a scratch preferences domain, never the real global one.
    @Test func makeDefaultAndRestore() {
        let domain = "PairpaneTests-\(UUID().uuidString)" as CFString
        let viewer = DefaultFileViewer(domain: domain, ownBundleID: "app.pairpane.Pairpane")
        defer { viewer.makeDefault(false) }
        #expect(viewer.fileViewerID == nil)
        #expect(!viewer.revealsHere)

        viewer.makeDefault(true)
        #expect(viewer.fileViewerID == "app.pairpane.Pairpane")
        #expect(viewer.revealsHere)
        #expect(viewer.revealAppName != "Finder")

        viewer.makeDefault(false)
        #expect(viewer.fileViewerID == nil)
        #expect(!viewer.revealsHere)
        #expect(viewer.revealAppName == "Finder")
    }
}

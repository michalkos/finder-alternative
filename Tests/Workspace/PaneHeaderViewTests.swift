import AppKit
import Testing
@testable import Pairpane

@MainActor
struct PaneHeaderViewTests {
    /// Drops are handled in AppKit, so the segments' reported frames must match where they're drawn.
    @Test func breadcrumbSegmentsAreDropTargetsWhereTheyAreInTheHeader() async throws {
        let dir = try TempDirectory()
        let folder = try dir.folder("sub")
        let workspace = WorkspaceState(left: PaneState(url: folder), right: PaneState(url: folder))
        let header = PaneHeaderHostingView(rootView: PaneHeaderView(workspace: workspace, side: .left) { _ in })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 2400, height: 60), styleMask: [], backing: .buffered, defer: false)
        window.contentView = header
        let crumbs = PaneHeaderFormat.ancestors(of: folder)
        let drops = header.rootView.drops
        for _ in 0..<20 where drops.frames.count < crumbs.count {
            header.layoutSubtreeIfNeeded()
            await Task.yield()
        }

        #expect(Set(drops.frames.keys) == Set(crumbs))
        for crumb in crumbs {
            let frame = try #require(drops.frames[crumb])
            #expect(header.bounds.contains(frame))
            #expect(drops.folder(at: CGPoint(x: frame.midX, y: frame.midY)) == crumb)
        }
        #expect(drops.folder(at: CGPoint(x: header.bounds.maxX - 1, y: 1)) == nil)
    }
}

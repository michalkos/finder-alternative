import AppKit
import Testing
@testable import Pairpane

private let perfFolder = ProcessInfo.processInfo.environment["PAIRPANE_PERF_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }

/// Opt-in timing harness for big folders (T5.1), skipped unless `PAIRPANE_PERF_DIR` names a folder made by
/// `scripts/make-stress-dir.sh`. Run it with `scripts/perf-harness.sh`; it prints `PERF` lines and asserts nothing.
@MainActor
@Suite(.enabled(if: perfFolder != nil), .serialized)
struct PerfHarnessTests {
    private let clock = ContinuousClock()

    private func report(_ label: String, _ duration: Duration) {
        print("PERF \(label): \(duration.formatted(.units(allowed: [.milliseconds], fractionalPart: .show(length: 1))))")
    }

    @Test func loaderAndSorts() async throws {
        let folder = try #require(perfFolder)
        let loader = DirectoryLoader()
        var items: [FileItem] = []
        for run in 1...2 {
            let start = clock.now
            items = try await loader.load(folder)
            report("load \(items.count) items (run \(run))", clock.now - start)
        }
        for key in FileSortKey.allCases {
            let descriptor = FileSortDescriptor(key: key, ascending: true)
            let start = clock.now
            _ = items.sorted(by: descriptor)
            report("sort by \(key.rawValue)", clock.now - start)
        }
    }

    /// From a new pane to its list drawn with every row, then a sort change, scrolling and a burst of new files.
    @Test(arguments: [PaneViewMode.list, .icons])
    func paneInWindow(mode: PaneViewMode) async throws {
        let folder = try #require(perfFolder)
        let stalls = StallMonitor()
        let start = clock.now
        let pane = PaneState(location: .folder(folder), viewMode: mode)
        let controller: NSViewController = mode == .list ? FileListViewController(pane: pane) : FileIconViewController(pane: pane)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        controller.view.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        window.contentViewController = controller
        let scrollView = try #require(Self.firstScrollView(in: controller.view))
        func rowCount() -> Int {
            switch scrollView.documentView {
            case let table as NSTableView: table.numberOfRows
            case let grid as NSCollectionView: grid.numberOfItems(inSection: 0)
            default: 0
            }
        }
        await waitUntil { pane.items.count > 1000 }
        report("\(mode) pane: items landed", clock.now - start)
        await waitUntil {
            window.displayIfNeeded()
            return rowCount() == pane.visibleItems.count && Self.firstShownName(in: scrollView) != nil
        }
        report("\(mode) pane: first paint (\(rowCount()) rows)", clock.now - start)
        report("\(mode) pane: max main stall during load", stalls.takeMax())

        for (key, ascending) in [(FileSortKey.kind, false), (.name, false)] {
            let sortStart = clock.now
            pane.sort = FileSortDescriptor(key: key, ascending: ascending)
            await pane.sortTask?.value
            report("\(mode) pane: sort by \(key.rawValue), model", clock.now - sortStart)
            let firstName = pane.visibleItems.first?.name
            await waitUntil {
                window.displayIfNeeded()
                return Self.firstShownName(in: scrollView) == firstName
            }
            report("\(mode) pane: sort by \(key.rawValue) until drawn", clock.now - sortStart)
            try await Task.sleep(for: .milliseconds(100)) // lets the stall monitor see the sort
            report("\(mode) pane: max main stall during sort", stalls.takeMax())
        }

        // Scroll: 300 steps of 60pt (a fast trackpad flick), drawing after each.
        var worstStep = Duration.zero
        let scrollStart = clock.now
        for step in 1...300 {
            let stepStart = clock.now
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(step) * 60))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            window.displayIfNeeded()
            worstStep = max(worstStep, clock.now - stepStart)
        }
        report("\(mode) pane: scroll 300 steps total", clock.now - scrollStart)
        report("\(mode) pane: scroll worst step", worstStep)
        let jumpStart = clock.now
        scrollView.documentView?.scroll(NSPoint(x: 0, y: scrollView.documentView?.bounds.maxY ?? 0))
        window.displayIfNeeded()
        report("\(mode) pane: jump to end", clock.now - jumpStart)
        try await Task.sleep(for: .milliseconds(100)) // the scroll loop itself held the main thread: not churn's
        _ = stalls.takeMax()

        // Churn: 1000 new files in a burst, then removed again, with a file selected (selection is re-applied per update).
        pane.selection = [try #require(pane.items.last).url]
        let burst = folder.appending(path: "churn-\(mode.rawValue)", directoryHint: .notDirectory)
        var itemChanges = 0
        let observing = Task { for await _ in Observations({ pane.items }) { itemChanges += 1 } }
        await Task.yield()
        let before = pane.items.count
        let churnStart = clock.now
        await Self.createFiles(named: burst.path, count: 1000)
        await waitUntil(timeout: .seconds(10)) { pane.items.count == before + 1000 }
        report("\(mode) pane: 1000 created until listed", clock.now - churnStart)
        try await Task.sleep(for: .milliseconds(500))
        window.displayIfNeeded()
        report("\(mode) pane: max main stall during churn", stalls.takeMax())
        print("PERF \(mode) pane: items changes during churn: \(itemChanges - 1)")
        await Self.removeFiles(named: burst.path, count: 1000)
        await waitUntil(timeout: .seconds(10)) { pane.items.count == before }
        observing.cancel()
        // Reloads that find nothing new: a live one (a hidden file appears, like Finder rewriting .DS_Store), then ⌘R.
        try await Task.sleep(for: .milliseconds(300))
        _ = stalls.takeMax()
        let hidden = folder.appending(path: ".churn-\(mode.rawValue)", directoryHint: .notDirectory)
        FileManager.default.createFile(atPath: hidden.path, contents: nil)
        try await Task.sleep(for: .milliseconds(1500))
        report("\(mode) pane: max main stall during unchanged live reload", stalls.takeMax())
        pane.reload()
        try await Task.sleep(for: .milliseconds(1500))
        report("\(mode) pane: max main stall during unchanged reload", stalls.takeMax())
        try? FileManager.default.removeItem(at: hidden)
        stalls.stop()
        window.close()
    }

    @Test func searchStreaming() async throws {
        let folder = try #require(perfFolder)
        let pane = PaneState(url: folder)
        await pane.waitForLoads()
        let stalls = StallMonitor()
        let start = clock.now
        pane.search("file")
        await pane.waitForLoads()
        report("search \(pane.items.count) items: total", clock.now - start)
        try await Task.sleep(for: .milliseconds(50))
        report("search \(pane.items.count) items: max main stall", stalls.takeMax())
        stalls.stop()
    }

    @concurrent private static func createFiles(named prefix: String, count: Int) async {
        for index in 0..<count { FileManager.default.createFile(atPath: "\(prefix)-\(index).txt", contents: nil) }
    }

    @concurrent private static func removeFiles(named prefix: String, count: Int) async {
        for index in 0..<count { try? FileManager.default.removeItem(atPath: "\(prefix)-\(index).txt") }
    }

    /// The name shown in the first row or grid cell.
    private static func firstShownName(in scrollView: NSScrollView) -> String? {
        switch scrollView.documentView {
        case let table as NSTableView:
            (table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? NSTableCellView)?.textField?.stringValue
        case let grid as NSCollectionView:
            grid.item(at: IndexPath(item: 0, section: 0))?.textField?.stringValue.replacingOccurrences(of: "\n", with: " ")
        default: nil
        }
    }

    private static func firstScrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView, scrollView.documentView is NSTableView || scrollView.documentView is NSCollectionView {
            return scrollView
        }
        return view.subviews.lazy.compactMap { firstScrollView(in: $0) }.first
    }

    private func waitUntil(timeout: Duration = .seconds(20), _ condition: () -> Bool) async {
        let deadline = clock.now + timeout
        while !condition(), clock.now < deadline { try? await Task.sleep(for: .milliseconds(1)) }
    }
}

/// Longest main-queue latency since the last `takeMax`: a background thread posts a block to the main queue
/// every 2ms and records how long each waited to run. Main-actor work runs on the main queue, so a block
/// waits about as long as the main thread is busy, and timer coalescing in the background test host can't inflate it.
private final class StallMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var maxLatency = Duration.zero
    private var isRunning = true

    init() {
        let clock = ContinuousClock()
        Thread.detachNewThread { [self] in
            while lock.withLock({ isRunning }) {
                let posted = clock.now
                let ran = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { [self] in
                    let latency = clock.now - posted
                    lock.withLock { maxLatency = max(maxLatency, latency) }
                    ran.signal()
                }
                ran.wait()
                Thread.sleep(forTimeInterval: 0.002)
            }
        }
    }

    func takeMax() -> Duration {
        lock.withLock {
            defer { maxLatency = .zero }
            return maxLatency
        }
    }

    func stop() { lock.withLock { isRunning = false } }
}

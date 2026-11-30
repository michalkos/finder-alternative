import CoreServices
import Foundation
import Testing
@testable import FinderAlt

struct DirectoryWatcherTests {
    private let folders = ["/w": URL(filePath: "/w"), "/w/sub": URL(filePath: "/w/sub")]

    private func changed(_ path: String, _ flags: Int = kFSEventStreamEventFlagNone) -> Set<String> {
        Set(DirectoryWatcher.changedFolders(path: path, flags: FSEventStreamEventFlags(flags), in: folders).map(\.path))
    }

    @Test func onlyWatchedFoldersOrRootChangesCount() {
        #expect(changed("/w") == ["/w"])
        #expect(changed("/w/") == ["/w"]) // FSEvents paths may carry a trailing slash
        #expect(changed("/w/sub") == ["/w/sub"]) // a watched subfolder's own entries changed
        #expect(changed("/w/other").isEmpty) // an unwatched subfolder
        #expect(changed("/other").isEmpty)
        #expect(changed("/w", kFSEventStreamEventFlagRootChanged) == ["/w", "/w/sub"])
        #expect(changed("/Volumes/USB", kFSEventStreamEventFlagUnmount) == ["/w", "/w/sub"])
        #expect(changed("/w/x", kFSEventStreamEventFlagMustScanSubDirs) == ["/w", "/w/sub"])
    }
}

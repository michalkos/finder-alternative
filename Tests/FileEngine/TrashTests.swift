import Foundation
import Testing
@testable import Pairpane

struct TrashTests {
    @Test func recognizesTrashFolders() {
        let home = URL(filePath: "/Users/me/.Trash", directoryHint: .isDirectory)
        #expect(Trash.isTrash(home, home: home, uid: 501))
        #expect(Trash.isTrash(URL(filePath: "/Users/me/.Trash/"), home: home, uid: 501))
        #expect(Trash.isTrash(URL(filePath: "/Volumes/Disk/.Trashes/501"), home: home, uid: 501))
        #expect(!Trash.isTrash(URL(filePath: "/Volumes/Disk/.Trashes/502"), home: home, uid: 501))
        #expect(!Trash.isTrash(URL(filePath: "/Users/me/.Trash/folder"), home: home, uid: 501))
        #expect(!Trash.isTrash(URL(filePath: "/Users/me"), home: home, uid: 501))
    }

    @Test func originalLocationsJoinFolderAndNameUnderTheVolume() {
        let records = [
            // Renamed in the Trash, where another "a.txt" was already.
            DSStore.Record(name: "a 10.42.07.txt", code: "ptbL", value: "/sub/"),
            DSStore.Record(name: "a 10.42.07.txt", code: "ptbN", value: "a.txt"),
            // Finder writes the startup disk's folders without the leading slash.
            DSStore.Record(name: "b.txt", code: "ptbL", value: "Users/me/Desktop/"),
            DSStore.Record(name: "b.txt", code: "ptbN", value: "b.txt"),
            DSStore.Record(name: "no folder.txt", code: "ptbN", value: "no folder.txt"),
        ]
        let volume = URL(filePath: "/Volumes/Disk", directoryHint: .isDirectory)
        #expect(Trash.originalLocations(in: records, volume: volume).mapValues(\.path) == [
            "a 10.42.07.txt": "/Volumes/Disk/sub/a.txt",
            "b.txt": "/Volumes/Disk/Users/me/Desktop/b.txt",
        ])
    }

    @Test func readsPutBackRecordsOfTrashedItems() async throws {
        let dir = try TempDirectory()
        let trashed = try dir.file("a.txt"), unknown = try dir.file("b.txt")
        try DSStoreFile.data(nodes: [DSStoreFile.leaf([
            DSStoreFile.record("a.txt", "ptbL", .string("Users/me/Documents/")),
            DSStoreFile.record("a.txt", "ptbN", .string("a.txt")),
        ])], levels: 0).write(to: dir.url.appending(path: ".DS_Store"))
        // The temp folder is on the startup disk, so the record is relative to "/".
        let locations = await Trash.originalLocations(of: [trashed, unknown])
        #expect(locations.mapValues(\.path) == [trashed: "/Users/me/Documents/a.txt"])
    }
}

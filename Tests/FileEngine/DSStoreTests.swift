import Foundation
import Testing
@testable import Pairpane

/// Writes `.DS_Store` files laid out like Finder's (as read back from real Trash folders): the "Bud1"
/// header, the allocator block (block 0: block addresses, then the "DSDB" directory entry), the tree
/// header (block 1), then the nodes (block 2 on, the first one being the root). Every block takes 4 KB.
enum DSStoreFile {
    enum Value {
        case string(String)
        case long(UInt32)
    }

    static func record(_ name: String, _ code: String, _ value: Value) -> [UInt8] {
        var bytes = utf16(name) + Array(code.utf8)
        switch value {
        case .string(let string): bytes += Array("ustr".utf8) + utf16(string)
        case .long(let number): bytes += Array("long".utf8) + u32(number)
        }
        return bytes
    }

    static func leaf(_ records: [[UInt8]]) -> [UInt8] {
        u32(0) + u32(UInt32(records.count)) + records.flatMap { $0 }
    }

    /// An internal node: each record follows the child holding the records before it; `rightmost` holds the rest.
    static func node(_ entries: [(child: Int, record: [UInt8])], rightmost: Int) -> [UInt8] {
        u32(UInt32(rightmost)) + u32(UInt32(entries.count)) + entries.flatMap { u32(UInt32($0.child)) + $0.record }
    }

    static func data(nodes: [[UInt8]], levels: Int) -> Data {
        let blockSize = 4096
        let blockCount = 2 + nodes.count
        let addresses = (0..<blockCount).flatMap { u32(UInt32(blockSize * ($0 + 1)) | 12) }
        let allocator = u32(UInt32(blockCount)) + u32(0) + addresses + [UInt8](repeating: 0, count: (256 - blockCount) * 4)
            + u32(1) + [4] + Array("DSDB".utf8) + u32(1)
        let treeHeader = u32(2) + u32(UInt32(levels)) + u32(0) + u32(UInt32(nodes.count)) + u32(UInt32(blockSize))
        var file = u32(1) + Array("Bud1".utf8) + u32(UInt32(blockSize)) + u32(2048) + u32(UInt32(blockSize))
        for block in [allocator, treeHeader] + nodes {
            file += [UInt8](repeating: 0, count: 4 + blockSize * (file.count / blockSize + 1) - file.count) + block
        }
        return Data(file)
    }

    private static func u32(_ value: UInt32) -> [UInt8] { withUnsafeBytes(of: value.bigEndian, Array.init) }
    private static func utf16(_ string: String) -> [UInt8] {
        u32(UInt32(string.utf16.count)) + string.utf16.flatMap { withUnsafeBytes(of: $0.bigEndian, Array.init) }
    }
}

struct DSStoreTests {
    private typealias Record = DSStore.Record

    @Test func readsStringRecordsAndSkipsOtherValues() throws {
        let data = DSStoreFile.data(nodes: [DSStoreFile.leaf([
            DSStoreFile.record("a.txt", "ptbL", .string("/sub/")),
            DSStoreFile.record("a.txt", "ptbN", .string("a.txt")),
            DSStoreFile.record("b.txt", "lg1S", .long(42)),
            DSStoreFile.record("über 🗂.txt", "ptbN", .string("über 🗂.txt")),
        ])], levels: 0)
        #expect(try DSStore.stringRecords(in: data) == [
            Record(name: "a.txt", code: "ptbL", value: "/sub/"),
            Record(name: "a.txt", code: "ptbN", value: "a.txt"),
            Record(name: "über 🗂.txt", code: "ptbN", value: "über 🗂.txt"),
        ])
    }

    @Test func readsMultiLevelTreesInOrder() throws {
        let data = DSStoreFile.data(nodes: [
            DSStoreFile.node([(child: 3, record: DSStoreFile.record("m", "ptbN", .string("m")))], rightmost: 4),
            DSStoreFile.leaf([DSStoreFile.record("a", "ptbN", .string("a")), DSStoreFile.record("b", "ptbN", .string("b"))]),
            DSStoreFile.leaf([DSStoreFile.record("x", "ptbN", .string("x"))]),
        ], levels: 1)
        #expect(try DSStore.stringRecords(in: data).map(\.name) == ["a", "b", "m", "x"])
    }

    @Test func malformedFilesThrow() {
        let valid = DSStoreFile.data(nodes: [DSStoreFile.leaf([DSStoreFile.record("a", "ptbN", .string("a"))])], levels: 0)
        #expect(throws: DSStore.Malformed.self) { try DSStore.stringRecords(in: valid.prefix(valid.count - 20)) }
        #expect(throws: DSStore.Malformed.self) { try DSStore.stringRecords(in: Data("not a .DS_Store".utf8)) }
        let cycle = DSStoreFile.data(nodes: [DSStoreFile.node([], rightmost: 2)], levels: 3)
        #expect(throws: DSStore.Malformed.self) { try DSStore.stringRecords(in: cycle) }
    }
}

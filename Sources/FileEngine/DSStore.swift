import Foundation

/// Reads the records of a Finder `.DS_Store` file: a B-tree of (file name, 4-character code, value)
/// records inside a buddy-allocated file ("Bud1"). Only string (`ustr`) values are kept; `Trash` needs
/// Put Back's original folder (`ptbL`) and name (`ptbN`). Every read is bounds-checked: a malformed
/// file throws `DSStore.Malformed` instead of trapping.
enum DSStore {
    struct Record: Equatable, Sendable {
        /// The file the record describes, relative to the folder holding the `.DS_Store`.
        var name: String
        var code: String
        var value: String
    }

    struct Malformed: Error {}

    /// The string records in `data`, in B-tree (name) order.
    static func stringRecords(in data: Data) throws -> [Record] {
        let file = Reader(bytes: [UInt8](data))
        // Offsets in the file are relative to byte 4 (after a 4-byte header of 1).
        var header = file.at(0)
        guard try header.u32() == 1, try header.code() == "Bud1" else { throw Malformed() }
        let rootOffset = Int(try header.u32())
        var root = file.at(rootOffset + 4)
        let blockCount = Int(try root.u32())
        try root.skip(4)
        let addresses = try (0..<blockCount).map { _ in try root.u32() }
        // The address table is padded to a multiple of 256 entries.
        try root.skip(((blockCount + 255) / 256 * 256 - blockCount) * 4)
        var directory: [String: Int] = [:]
        for _ in 0..<(try root.u32()) {
            let name = try root.ascii(Int(try root.u8()))
            directory[name] = Int(try root.u32())
        }

        func block(_ id: Int) throws -> Reader {
            guard addresses.indices.contains(id) else { throw Malformed() }
            // An address is the block's offset with log2(size) in the low 5 bits.
            return file.at(Int(addresses[id] & ~0x1F) + 4)
        }

        guard let treeID = directory["DSDB"] else { throw Malformed() }
        var tree = try block(treeID)
        let rootNode = Int(try tree.u32())
        let levels = Int(try tree.u32())
        var records: [Record] = []
        // A leaf node (no rightmost child) holds records; an internal node interleaves children and records.
        func readNode(_ id: Int, depth: Int) throws {
            guard depth <= levels else { throw Malformed() } // guards against cycles
            var node = try block(id)
            let rightmost = Int(try node.u32())
            for _ in 0..<(try node.u32()) {
                if rightmost != 0 { try readNode(Int(try node.u32()), depth: depth + 1) }
                if let record = try node.record() { records.append(record) }
            }
            if rightmost != 0 { try readNode(rightmost, depth: depth + 1) }
        }
        try readNode(rootNode, depth: 0)
        return records
    }

    /// Big-endian reads from `offset` on, throwing past the end.
    private struct Reader {
        let bytes: [UInt8]
        var offset = 0

        func at(_ offset: Int) -> Reader { Reader(bytes: bytes, offset: offset) }

        mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
            guard count >= 0, offset >= 0, count <= bytes.count - offset else { throw Malformed() }
            defer { offset += count }
            return bytes[offset..<offset + count]
        }

        mutating func skip(_ count: Int) throws { _ = try take(count) }
        mutating func u8() throws -> UInt8 { try take(1).first! }
        mutating func u32() throws -> UInt32 { try take(4).reduce(0) { $0 << 8 | UInt32($1) } }
        mutating func ascii(_ count: Int) throws -> String { String(decoding: try take(count), as: UTF8.self) }
        mutating func code() throws -> String { try ascii(4) }

        /// `count` UTF-16 code units, preceded by nothing (the caller read the count).
        mutating func utf16(_ count: Int) throws -> String {
            let units = try take(count * 2)
            return String(decoding: stride(from: units.startIndex, to: units.endIndex, by: 2).map {
                UInt16(units[$0]) << 8 | UInt16(units[$0 + 1])
            }, as: UTF16.self)
        }

        /// One record; nil for a non-string value (skipped).
        mutating func record() throws -> Record? {
            let name = try utf16(Int(try u32()))
            let code = try code()
            switch try self.code() {
            case "ustr": return Record(name: name, code: code, value: try utf16(Int(try u32())))
            case "bool": try skip(1)
            case "long", "shor", "type": try skip(4)
            case "comp", "dutc": try skip(8)
            case "blob", "book": try skip(Int(try u32()))
            default: throw Malformed()
            }
            return nil
        }
    }
}

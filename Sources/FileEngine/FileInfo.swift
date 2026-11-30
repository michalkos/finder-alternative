import CoreServices
import Foundation

/// What the Get Info window shows about one item, read in one go off the main actor (`read`).
/// Edits go through `FileInfo.Edit`; the window re-reads afterwards.
struct FileInfo: Sendable, Equatable {
    /// One "More Info" row (Spotlight metadata such as where a download came from).
    struct Detail: Sendable, Hashable {
        let label: String
        let value: String
    }

    let url: URL
    /// The name as Finder shows it (without the extension when it's hidden).
    let displayName: String
    let kind: String
    /// Any directory, packages included: its size has to be calculated (`folderSize`).
    let isDirectory: Bool
    /// Logical size in bytes; nil for directories.
    let size: Int64?
    let modified: Date?
    let created: Date?
    let added: Date?
    let hasHiddenExtension: Bool
    let isHidden: Bool
    let permissions: Permissions
    let owner: String
    let group: String
    let isLocked: Bool
    let tags: [String]
    let comment: String
    let details: [Detail]

    @concurrent
    static func read(_ url: URL) async throws -> FileInfo { try load(url) }

    static func load(_ url: URL) throws -> FileInfo {
        var url = url
        url.removeAllCachedResourceValues() // the window re-reads after edits
        let values = try url.resourceValues(forKeys: [
            .localizedNameKey, .localizedTypeDescriptionKey, .isDirectoryKey, .fileSizeKey,
            .contentModificationDateKey, .creationDateKey, .addedToDirectoryDateKey,
            .hasHiddenExtensionKey, .isHiddenKey, .isUserImmutableKey, .tagNamesKey,
        ])
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let isDirectory = values.isDirectory ?? false
        return FileInfo(
            url: url,
            displayName: values.localizedName ?? url.lastPathComponent,
            kind: values.localizedTypeDescription ?? "",
            isDirectory: isDirectory,
            size: isDirectory ? nil : values.fileSize.map(Int64.init),
            modified: values.contentModificationDate,
            created: values.creationDate,
            added: values.addedToDirectoryDate,
            hasHiddenExtension: values.hasHiddenExtension ?? false,
            isHidden: values.isHidden ?? false,
            permissions: Permissions(mode: (attributes[.posixPermissions] as? NSNumber)?.uint16Value ?? 0),
            owner: attributes[.ownerAccountName] as? String ?? "",
            group: attributes[.groupOwnerAccountName] as? String ?? "",
            isLocked: values.isUserImmutable ?? false,
            tags: values.tagNames ?? [],
            comment: Comment.read(at: url),
            details: details(of: url)
        )
    }

    /// Spotlight metadata worth showing, when the item has it (unindexed volumes have none).
    private static func details(of url: URL) -> [Detail] {
        guard let item = MDItemCreateWithURL(nil, url as CFURL) else { return [] }
        func value(_ key: CFString) -> Any? { MDItemCopyAttribute(item, key) }
        func date(_ key: CFString) -> String? { (value(key) as? Date)?.formatted(date: .numeric, time: .shortened) }
        var details: [Detail] = []
        func add(_ label: String, _ text: String?) {
            if let text, !text.isEmpty { details.append(Detail(label: label, value: text)) }
        }
        add("Content created", date(kMDItemContentCreationDate))
        add("Last opened", date(kMDItemLastUsedDate))
        if let width = value(kMDItemPixelWidth) as? Int, let height = value(kMDItemPixelHeight) as? Int {
            add("Dimensions", "\(width) × \(height)")
        }
        if let seconds = value(kMDItemDurationSeconds) as? Double {
            add("Duration", Duration.seconds(seconds).formatted(.time(pattern: .hourMinuteSecond)))
        }
        add("Version", value(kMDItemVersion) as? String)
        add("Where from", (value(kMDItemWhereFroms) as? [String])?.joined(separator: "\n"))
        return details
    }
}

// MARK: Permissions

/// POSIX mode bits with per-class read/write/execute access, as the Permissions grid edits them.
struct Permissions: Sendable, Hashable {
    enum Who: Int, CaseIterable, Sendable {
        case owner = 6, group = 3, others = 0
    }

    enum Access: UInt16, CaseIterable, Sendable {
        case read = 4, write = 2, execute = 1
    }

    /// Permission bits including setuid/setgid/sticky (0o7777).
    var mode: UInt16

    init(mode: UInt16) { self.mode = mode & 0o7777 }

    /// Parses "755" or "4755" (octal); nil for anything else.
    init?(octal: String) {
        guard (3...4).contains(octal.count), let mode = UInt16(octal, radix: 8), mode <= 0o7777 else { return nil }
        self.init(mode: mode)
    }

    subscript(who: Who, access: Access) -> Bool {
        get { mode & (access.rawValue << who.rawValue) != 0 }
        set {
            let bit = access.rawValue << who.rawValue
            mode = newValue ? mode | bit : mode & ~bit
        }
    }

    /// "rwxr-xr-x" (special bits not shown).
    var symbolic: String {
        String(Who.allCases.flatMap { who in
            zip(Access.allCases, ["r", "w", "x"] as [Character]).map { self[who, $0] ? $1 : "-" }
        })
    }

    /// "755", or "4755" when a special bit is set.
    var octal: String {
        let digits = String(mode, radix: 8)
        return mode > 0o777 ? digits : String(repeating: "0", count: 3 - digits.count) + digits
    }
}

// MARK: Edits

extension FileInfo {
    /// A change made from the Get Info window. Locked items reject permission, owner and comment
    /// changes (file flags such as Hidden still change, as unlocking is one).
    enum Edit: Sendable, Equatable {
        case permissions(Permissions)
        case owner(String)
        case group(String)
        case locked(Bool)
        case hidden(Bool)
        case hiddenExtension(Bool)
        case tags([String])
        case comment(String)

        @concurrent
        func apply(to url: URL) async throws { try applyNow(to: url) }

        func applyNow(to url: URL) throws {
            var url = url
            var values = URLResourceValues()
            switch self {
            case .permissions(let permissions):
                try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: permissions.mode)], ofItemAtPath: url.path)
                return
            case .owner(let name):
                try FileManager.default.setAttributes([.ownerAccountName: name], ofItemAtPath: url.path)
                return
            case .group(let name):
                try FileManager.default.setAttributes([.groupOwnerAccountName: name], ofItemAtPath: url.path)
                return
            case .comment(let text):
                try Comment.write(text, at: url)
                return
            case .locked(let on): values.isUserImmutable = on
            case .hidden(let on): values.isHidden = on
            case .hiddenExtension(let on): values.hasHiddenExtension = on
            case .tags(let names): values.tagNames = names
            }
            try url.setResourceValues(values)
        }
    }
}

// MARK: Comments

/// The Spotlight comment (`kMDItemFinderComment` extended attribute, a binary plist string).
/// Finder keeps its own copy in `.DS_Store`, so a comment set there may not show here and vice versa.
private enum Comment {
    static let attribute = "com.apple.metadata:kMDItemFinderComment"

    static func read(at url: URL) -> String {
        url.withUnsafeFileSystemRepresentation { path -> String in
            guard let path else { return "" }
            let length = getxattr(path, attribute, nil, 0, 0, 0)
            guard length > 0 else { return "" }
            var data = Data(count: length)
            let read = data.withUnsafeMutableBytes { getxattr(path, attribute, $0.baseAddress, length, 0, 0) }
            guard read == length else { return "" }
            return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? String ?? ""
        }
    }

    static func write(_ text: String, at url: URL) throws {
        let data = text.isEmpty ? nil : try PropertyListSerialization.data(fromPropertyList: text, format: .binary, options: 0)
        let result = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            guard let data else {
                return removexattr(path, attribute, 0) == 0 || errno == ENOATTR ? 0 : -1
            }
            return data.withUnsafeBytes { setxattr(path, attribute, $0.baseAddress, data.count, 0, 0) }
        }
        if result != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}

// MARK: Folder size

extension FileInfo {
    struct FolderSize: Sendable, Equatable {
        /// Logical size of all files inside.
        var bytes: Int64 = 0
        /// Files and folders inside (not counting the folder itself), hidden ones included.
        var items = 0
    }

    /// Walks everything under `folder`; cancellable (the window cancels it on close).
    @concurrent
    static func folderSize(of folder: URL) async throws -> FolderSize { try measure(folder) }

    private static func measure(_ folder: URL) throws -> FolderSize {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        var size = FolderSize()
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) else { return size }
        for case let child as URL in enumerator {
            if size.items.isMultiple(of: 1000) { try Task.checkCancellation() }
            size.items += 1
            if let values = try? child.resourceValues(forKeys: keys), values.isRegularFile == true {
                size.bytes += Int64(values.fileSize ?? 0)
            }
        }
        return size
    }
}

// MARK: Accounts

/// Local user and group names for the Owner/Group pickers (system accounts starting with "_" omitted).
enum AccountNames {
    static func users() -> [String] {
        names(open: setpwent, next: { getpwent().map { String(cString: $0.pointee.pw_name) } }, close: endpwent)
    }

    static func groups() -> [String] {
        names(open: setgrent, next: { getgrent().map { String(cString: $0.pointee.gr_name) } }, close: endgrent)
    }

    private static func names(open: () -> Void, next: () -> String?, close: () -> Void) -> [String] {
        open()
        defer { close() }
        var names = Set<String>()
        while let name = next() {
            if !name.hasPrefix("_") { names.insert(name) }
        }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

import AppKit

/// Reading files off pasteboards (paste, drops) and deciding whether a drop moves or copies.
enum FileDrop {
    enum Transfer: Equatable {
        case move, copy
        /// Into a Trash folder: Move to Trash (which records where the items came from, for Put Back).
        case trash

        func operation(_ sources: [URL], into folder: URL) -> FileOperation {
            switch self {
            case .move: .move(sources, into: folder)
            case .copy: .copy(sources, into: folder)
            case .trash: .trash(sources)
            }
        }

        /// The drag feedback for this transfer, from what the source allows (⌘ narrows it to `.generic`).
        func dragOperation(allowed: NSDragOperation) -> NSDragOperation {
            switch self {
            case .copy: .copy
            case .move, .trash: allowed.contains(.move) ? .move : .generic
            }
        }
    }

    /// File URLs on `pasteboard` (Finder and most apps write these for copied or dragged files).
    static func fileURLs(on pasteboard: NSPasteboard) -> [URL] {
        let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        return objects as? [URL] ?? []
    }

    /// What dropping `sources` into `folder` does (plan §4.4), or nil to refuse the drop:
    /// - same volume → move; another volume, or ⌥ held → copy. ⌘ (source mask narrowed to
    ///   `.generic`) forces a move, as in Finder. If the source only allows one of the two, that one wins.
    /// - into a Trash folder (`Trash.isTrash`) → Move to Trash, if the source allows moving.
    /// - refused: into a dragged folder itself or one of its subfolders, or a move into the folder
    ///   every source is already in (a no-op). A copy there duplicates (Keep Both naming).
    /// Volume is checked on the first source only: drags come from one folder, and this runs on every
    /// mouse move.
    static func transfer(
        _ sources: [URL],
        into folder: URL,
        allowed: NSDragOperation,
        optionHeld: Bool,
        isSameVolume: (URL, URL) -> Bool
    ) -> Transfer? {
        guard let first = sources.first else { return nil }
        let folderPath = folder.standardizedFileURL.path
        for source in sources {
            let path = source.standardizedFileURL.path
            if folderPath == path || folderPath.hasPrefix(path + "/") { return nil }
        }
        let canMove = !allowed.isDisjoint(with: [.move, .generic])
        let canCopy = allowed.contains(.copy)
        let isAlreadyThere = sources.allSatisfy { $0.deletingLastPathComponent().standardizedFileURL.path == folderPath }
        if Trash.isTrash(folder) { return canMove && !isAlreadyThere ? .trash : nil }
        let transfer: Transfer
        switch (canMove, canCopy) {
        case (true, true): transfer = optionHeld || !isSameVolume(first, folder) ? .copy : .move
        case (true, false): transfer = .move
        case (false, true): transfer = .copy
        case (false, false): return nil
        }
        return transfer == .move && isAlreadyThere ? nil : transfer
    }
}

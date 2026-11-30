import Foundation

/// A folder listing's change as row removals and insertions (plus rows whose item changed in place), so a
/// live update (FSEvents) can patch the shown rows instead of reloading the whole table: a reload rebuilds
/// every visible row view, which with tens of thousands of rows is most of an update's main-thread time.
///
/// Rows are matched by name, unique within a folder (not in virtual folders, which mix folders). Computed
/// off the main actor, by `PaneState` for each live reload (`PaneState.lastUpdate`); it loops over indices,
/// since copying elements or applying key paths would double its time.
struct ListUpdate: Equatable, Sendable {
    /// Indices in the old rows.
    var removed = IndexSet()
    /// Indices in the new rows.
    var inserted = IndexSet()
    /// Indices in the new rows of kept rows whose item changed (size, date, …).
    var changed = IndexSet()

    var isEmpty: Bool { removed.isEmpty && inserted.isEmpty && changed.isEmpty }

    /// The update from `old` to `new`; nil when kept rows changed their order (a re-sort, or an edit that
    /// moved a row under a date or size sort), which only a reload shows.
    init?(from old: [FileItem], to new: [FileItem]) {
        let oldNames = Set(old.indices.map { old[$0].name }), newNames = Set(new.indices.map { new[$0].name })
        removed = IndexSet(old.indices.filter { !newNames.contains(old[$0].name) })
        inserted = IndexSet(new.indices.filter { !oldNames.contains(new[$0].name) })
        // The kept rows, in both orders, must line up.
        var oldIndex = old.startIndex
        for newIndex in new.indices where !inserted.contains(newIndex) {
            while removed.contains(oldIndex) { oldIndex += 1 }
            guard oldIndex < old.endIndex, old[oldIndex].name == new[newIndex].name else { return nil }
            if old[oldIndex] != new[newIndex] { changed.insert(newIndex) }
            oldIndex += 1
        }
    }
}

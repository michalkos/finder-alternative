import AppKit
import Testing
@testable import Pairpane

struct CustomGroupsTests {
    private func folder(_ path: String) -> URL { URL(filePath: path, directoryHint: .isDirectory) }

    private func titles(_ groups: CustomGroups) -> [[String]] {
        groups.groups.map { $0.entries.map(\.title) }
    }

    /// Two groups: Projects [a, b, c] and Clients [x].
    private func fixture() -> (groups: CustomGroups, projects: UUID, clients: UUID) {
        var groups = CustomGroups()
        let projects = groups.addGroup(named: "Projects")
        let clients = groups.addGroup(named: "Clients")
        groups.pin([folder("/p/a"), folder("/p/b"), folder("/p/c")], in: projects)
        groups.pin([folder("/p/x")], in: clients)
        return (groups, projects, clients)
    }

    private func id(_ title: String, in groups: CustomGroups) -> UUID {
        groups.groups.flatMap(\.entries).first { $0.title == title }!.id
    }

    @Test func groupsAreAddedRenamedAndRemoved() {
        var groups = CustomGroups()
        let id = groups.addGroup(named: "  Projects ")
        groups.addGroup(named: "")
        #expect(groups.groups.map(\.name) == ["Projects", "Untitled Group"])

        groups.renameGroup(id, to: "Work")
        groups.renameGroup(id, to: "   ")
        #expect(groups.groups.first?.name == "Work")

        groups.removeGroup(id)
        #expect(groups.groups.map(\.name) == ["Untitled Group"])
    }

    @Test func pinInsertsAtIndexAndSkipsFoldersAlreadyInTheGroup() {
        var (groups, projects, clients) = fixture()
        groups.pin([folder("/p/new"), folder("/p/a/"), folder("/p/new")], in: projects, at: 1)
        #expect(titles(groups) == [["a", "new", "b", "c"], ["x"]])

        groups.pin([folder("/p/a")], in: clients) // the same folder may be pinned in another group
        #expect(titles(groups) == [["a", "new", "b", "c"], ["x", "a"]])
    }

    @Test(arguments: [
        (0, ["c", "a", "b"]), (1, ["a", "c", "b"]), (2, ["a", "b", "c"]), (3, ["a", "b", "c"]), (99, ["a", "b", "c"]),
    ])
    func moveWithinGroupUsesDropIndexesCountedBeforeTheMove(index: Int, expected: [String]) {
        var (groups, projects, _) = fixture()
        groups.moveEntry(id("c", in: groups), to: projects, at: index)
        #expect(titles(groups)[0] == expected)
    }

    @Test func moveDownWithinGroup() {
        var (groups, projects, _) = fixture()
        groups.moveEntry(id("a", in: groups), to: projects, at: 2)
        #expect(titles(groups)[0] == ["b", "a", "c"])
    }

    @Test func moveAcrossGroupsKeepsAliasAndIcon() {
        var (groups, _, clients) = fixture()
        let b = id("b", in: groups)
        groups.setAlias("Bee", for: b)
        groups.setSymbol("star", for: b)
        groups.moveEntry(b, to: clients, at: 0)
        #expect(titles(groups) == [["a", "c"], ["Bee", "x"]])
        #expect(groups.entry(b)?.symbolName == "star")
        #expect(groups.group(containing: b)?.id == clients)
    }

    @Test func moveIntoGroupAlreadyPinningTheFolderDropsTheDuplicate() {
        var (groups, projects, clients) = fixture()
        groups.pin([folder("/p/a")], in: clients)
        let aInClients = groups.groups[1].entries[1].id
        groups.moveEntry(aInClients, to: projects, at: 0)
        #expect(titles(groups) == [["a", "b", "c"], ["x"]])
    }

    @Test func removeEntry() {
        var (groups, _, _) = fixture()
        groups.removeEntry(id("b", in: groups))
        #expect(titles(groups) == [["a", "c"], ["x"]])
    }

    @Test func aliasIsTrimmedAndClearedWhenBlankOrSameAsFolderName() {
        var (groups, _, _) = fixture()
        let a = id("a", in: groups)
        groups.setAlias("  Alpha ", for: a)
        #expect(groups.entry(a)?.alias == "Alpha")
        #expect(groups.entry(a)?.title == "Alpha")
        groups.setAlias("a", for: a)
        #expect(groups.entry(a)?.alias == nil)
        groups.setAlias("Alpha", for: a)
        groups.setAlias("", for: a)
        #expect(groups.entry(a)?.title == "a")
    }

    @Test func roundTripsThroughJSON() throws {
        var (groups, _, _) = fixture()
        groups.setAlias("Alpha", for: id("a", in: groups))
        let decoded = try JSONDecoder().decode(CustomGroups.self, from: JSONEncoder().encode(groups))
        #expect(decoded == groups)
    }

    @Test func sectionShowsAliasDefaultSymbolAndMissingState() {
        var (groups, _, _) = fixture()
        let a = id("a", in: groups), b = id("b", in: groups)
        groups.setAlias("Alpha", for: a)
        groups.setSymbol("star", for: b)
        let section = SidebarStore.section(for: groups.groups[0], missing: [b])
        #expect(section.id == .group(groups.groups[0].id))
        #expect(section.title == "Projects")
        #expect(section.items.map(\.title) == ["Alpha", "b", "c"])
        #expect(section.items.map(\.symbolName) == ["folder", "star", "folder"])
        #expect(section.items.map(\.isMissing) == [false, true, false])
        #expect(section.items.map(\.pinID) == groups.groups[0].entries.map(\.id))
    }

    @Test func curatedSymbolsAllExist() {
        let missing = SymbolPicker.symbols.filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil }
        #expect(missing.isEmpty)
        #expect(Set(SymbolPicker.symbols).count == SymbolPicker.symbols.count)
    }

    @Test func sortingByNameChangesDisplayOrderButKeepsCustomOrder() {
        var (groups, projects, _) = fixture()
        groups.pin([folder("/p/Z"), folder("/p/a10"), folder("/p/a9")], in: projects)
        groups.setAlias("0 first", for: id("c", in: groups))
        groups.setSortsByName(true, for: projects)
        #expect(groups.groups[0].displayedEntries.map(\.title) == ["0 first", "a", "a9", "a10", "b", "Z"])
        groups.setSortsByName(false, for: projects)
        #expect(groups.groups[0].displayedEntries.map(\.title) == ["a", "b", "0 first", "Z", "a10", "a9"])
    }

    @Test func groupsSavedBeforeSortingDecodeInCustomOrder() throws {
        let json = #"{"groups":[{"id":"7C9E6679-7425-40DE-944B-E07FC1F90AE7","name":"Old","entries":[]}]}"#
        let groups = try JSONDecoder().decode(CustomGroups.self, from: Data(json.utf8))
        #expect(groups.groups.map(\.name) == ["Old"])
        #expect(groups.groups[0].sortsByName == false)
    }
}

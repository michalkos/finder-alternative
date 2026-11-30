import Foundation
import Testing
@testable import FinderAlt

struct FinderTagTests {
    /// `NSWorkspace.fileLabels` order: index = legacy label number.
    private let labels = ["None", "Gray", "Green", "Purple", "Blue", "Yellow", "Red", "Orange"]

    @Test func colorTagsComeFirstInFinderOrderThenUsedTagsByName() {
        let tags = FinderTag.sidebarTags(labels: labels, used: ["work", "Red", "Archive", "", "work"])
        #expect(tags.map(\.name) == ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray", "Archive", "work"])
        #expect(tags.prefix(7).map(\.color) == TagColor.finderOrder)
        #expect(tags.dropFirst(7).allSatisfy { $0.color == nil })
    }

    @Test func renamedColorTagKeepsItsColorAndIsNotListedTwice() {
        var renamed = labels
        renamed[TagColor.red.rawValue] = "Urgent"
        let tags = FinderTag.sidebarTags(labels: renamed, used: ["Urgent"])
        #expect(tags.first == FinderTag(name: "Urgent", color: .red))
        #expect(tags.count == 7)
    }

    @Test func suggestionsMatchTheLastTypedPartAndSkipTakenTags() {
        let available = FinderTag.sidebarTags(labels: labels, used: ["Archive", "Garden", "work"])
        #expect(FinderTag.suggestions(for: "ar", from: available, excluding: []).map(\.name) == ["Archive", "Garden"])
        #expect(FinderTag.suggestions(for: "Work, ar", from: available, excluding: ["Archive"]).map(\.name) == ["Garden"])
        #expect(FinderTag.suggestions(for: "", from: available, excluding: ["Red"]).count == available.count - 1)
    }

    @Test func tagRowsOpenTheTagAndHighlightWhenShown() {
        let section = SidebarSection(id: .tags, title: "Tags", items: SidebarStore.tagItems(FinderTag.sidebarTags(labels: labels, used: ["work"])))
        #expect(section.items.first?.symbolName == "circle.fill")
        #expect(section.items.last?.symbolName == "circle")
        #expect(SidebarStore.item(matching: .tag("work"), in: [section])?.title == "work")
        #expect(SidebarStore.item(matching: .tag("Work"), in: [section]) == nil)
    }
}

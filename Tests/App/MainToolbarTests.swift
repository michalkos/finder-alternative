import AppKit
import Testing
@testable import FinderAlt

@MainActor
struct MainToolbarTests {
    /// The palette offers every item once, and the default set only uses offered items.
    @Test func paletteOffersEveryItemOnceAndCoversTheDefaults() {
        let allowed = MainToolbar.allowedItems
        #expect(Set(allowed).count == allowed.count)
        #expect(Set(MainToolbar.defaultItems).isSubset(of: allowed))
    }
}

import AppKit
import Testing
@testable import FinderAlt

struct SummonModeTests {
    @Test func readsSettingWithDefault() throws {
        let suite = "FinderAltTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(SummonMode.current(in: defaults) == .summonToCurrentSpace)
        defaults.set(SummonMode.switchToWindowSpace.rawValue, forKey: SummonMode.defaultsKey)
        #expect(SummonMode.current(in: defaults) == .switchToWindowSpace)
        defaults.set("bogus", forKey: SummonMode.defaultsKey)
        #expect(SummonMode.current(in: defaults) == .summonToCurrentSpace)
    }

    @Test func summoningAddsMoveToActiveSpaceOnlyInSummonMode() {
        let original: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenPrimary]
        #expect(SummonMode.summonToCurrentSpace.summoningBehavior(from: original) == [.moveToActiveSpace, .fullScreenPrimary])
        #expect(SummonMode.switchToWindowSpace.summoningBehavior(from: original) == nil)
    }
}

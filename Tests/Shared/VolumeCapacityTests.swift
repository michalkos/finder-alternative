import Testing
@testable import Pairpane

struct VolumeCapacityTests {
    @Test func prefersImportantUsageOnAPFS() {
        #expect(VolumeCapacity.available(importantUsage: 230, plain: 186) == 230)
    }

    @Test func fallsBackToPlainWhenImportantUsageIsZeroOrMissing() {
        // ExFAT/FAT volumes report important usage as 0.
        #expect(VolumeCapacity.available(importantUsage: 0, plain: 9_227_468_800) == 9_227_468_800)
        #expect(VolumeCapacity.available(importantUsage: nil, plain: 42) == 42)
    }

    @Test func fullVolumeStaysZero() {
        #expect(VolumeCapacity.available(importantUsage: 0, plain: 0) == 0)
        #expect(VolumeCapacity.available(importantUsage: 0, plain: nil) == 0)
        #expect(VolumeCapacity.available(importantUsage: nil, plain: nil) == nil)
    }
}

import Foundation

/// Free space on a volume as Finder shows it, for the sidebar's Devices rows and the pane header.
enum VolumeCapacity {
    /// The resource keys `available(in:)` reads.
    static let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]

    /// "Important usage" matches Finder on APFS (it counts purgeable space). Non-APFS volumes
    /// (ExFAT, FAT, HFS+) report it as 0 instead of nil, so 0 falls back to the plain free space.
    static func available(importantUsage: Int64?, plain: Int?) -> Int64? {
        if let importantUsage, importantUsage > 0 { return importantUsage }
        return plain.map(Int64.init) ?? importantUsage
    }

    static func available(in values: URLResourceValues) -> Int64? {
        available(importantUsage: values.volumeAvailableCapacityForImportantUsage, plain: values.volumeAvailableCapacity)
    }
}

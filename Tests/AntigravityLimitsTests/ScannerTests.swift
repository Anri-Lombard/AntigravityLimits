import Testing
@testable import AntigravityCore

struct ScannerTests {
    @Test
    func reseedsAfterDatabaseShrinkWithoutDiscardingLegacyCacheMetadata() {
        let previous = UsageCacheSnapshot.DBWatermark(
            mtime: 100,
            size: 4_096,
            walSize: 0,
            lastGenIdx: 80,
            lastStepIdx: 80,
            device: nil,
            inode: nil
        )

        #expect(LocalUsageScanner.needsWatermarkReseed(
            previous: previous,
            size: 1_024,
            device: 1,
            inode: 2
        ))
    }

    @Test
    func reseedsWhenSameNamedDatabaseIsReplaced() {
        let previous = UsageCacheSnapshot.DBWatermark(
            mtime: 100,
            size: 4_096,
            walSize: 0,
            lastGenIdx: 80,
            lastStepIdx: 80,
            device: 1,
            inode: 2
        )

        #expect(LocalUsageScanner.needsWatermarkReseed(
            previous: previous,
            size: 8_192,
            device: 1,
            inode: 3
        ))
    }

    @Test
    func appendingToTheSameDatabaseKeepsIncrementalScan() {
        let previous = UsageCacheSnapshot.DBWatermark(
            mtime: 100,
            size: 4_096,
            walSize: 0,
            lastGenIdx: 80,
            lastStepIdx: 80,
            device: 1,
            inode: 2
        )

        #expect(!LocalUsageScanner.needsWatermarkReseed(
            previous: previous,
            size: 8_192,
            device: 1,
            inode: 2
        ))
    }
}

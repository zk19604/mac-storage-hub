import Testing
@testable import StorageHubCore

struct DiskSpaceTests {
    @Test func usedFractionClamps() {
        let space = DiskSpace(totalBytes: 100, availableBytes: 25)
        #expect(space.usedBytes == 75)
        #expect(space.usedFraction == 0.75)
        #expect(DiskSpace(totalBytes: 0, availableBytes: 0).usedFraction == 0)
        #expect(DiskSpace(totalBytes: 10, availableBytes: 20).usedBytes == 0)
    }

    @Test func bootVolumeIsReadable() throws {
        let space = try VolumeDiskSpaceService().current()
        #expect(space.totalBytes > 0)
        #expect(space.availableBytes > 0)
    }
}

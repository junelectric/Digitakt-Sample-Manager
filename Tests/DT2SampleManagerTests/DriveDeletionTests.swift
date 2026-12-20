import XCTest
@testable import DT2SampleManager
final class DriveDeletionTests: XCTestCase {
    let a = DeviceDirectoryEntry(name: "A", isFolder: false, size: 100, hash: 1)
    let b = DeviceDirectoryEntry(name: "B", isFolder: false, size: 200, hash: 2)
    @MainActor func testBatchRemovesOnlySelectedAndVerifiesEach() async throws {
        let untouched = DeviceDirectoryEntry(name: "Keep", isFolder: false, size: 300, hash: 3)
        var files = [a,b,untouched], paths: [String] = [], counts: [Int] = []
        try await DriveDeletion.run(folder: "/BASS", entries: [a,b], read: { files }, remove: { path in
            paths.append(path); files.removeAll { "/BASS/" + $0.name == path }
        }, progress: { counts.append($0) })
        XCTAssertEqual(paths, ["/BASS/A", "/BASS/B"])
        XCTAssertEqual(files, [untouched]); XCTAssertEqual(counts, [1,2])
    }
    @MainActor func testChangedFileRejectsWholeBatchBeforeDeletion() async {
        var writes = 0
        do {
            try await DriveDeletion.run(folder: "/", entries: [a,b], read: {
                [self.a, DeviceDirectoryEntry(name: "B", isFolder: false, size: 200, hash: 99)]
            }, remove: { _ in writes += 1 }, progress: { _ in })
            XCTFail()
        } catch { XCTAssertEqual(writes, 0) }
    }
    @MainActor func testUnverifiedDeleteStopsBeforeNextAndDoesNotRetry() async {
        var writes: [String] = []
        do {
            try await DriveDeletion.run(folder: "/", entries: [a,b], read: { [self.a,self.b] }, remove: { writes.append($0) }, progress: { _ in XCTFail() })
            XCTFail()
        } catch { XCTAssertEqual(writes, ["/A"]) }
    }
    @MainActor func testTimeoutStopsWithoutRetry() async {
        var writes = 0
        do {
            try await DriveDeletion.run(folder: "/", entries: [a,b], read: { [self.a,self.b] }, remove: { _ in writes += 1; throw DeviceReadError.timeout }, progress: { _ in XCTFail() })
            XCTFail()
        } catch { XCTAssertEqual(writes, 1) }
    }
    @MainActor func testFolderAndInvalidPathRejectedBeforeWrite() async {
        for entry in [DeviceDirectoryEntry(name: "Folder", isFolder: true, size: 0, hash: 0), DeviceDirectoryEntry(name: "../A", isFolder: false, size: 100, hash: 1)] {
            do {
                try await DriveDeletion.run(folder: "/", entries: [entry], read: { XCTFail(); return [] }, remove: { _ in XCTFail() }, progress: { _ in })
                XCTFail()
            } catch { }
        }
    }
}

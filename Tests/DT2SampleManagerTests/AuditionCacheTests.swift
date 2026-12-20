import XCTest
@testable import DT2SampleManager
final class AuditionCacheTests: XCTestCase {
    func wave(bytes: Int = 9600) throws -> Data {
        var raw = [UInt8](repeating: 0, count: bytes + 64)
        raw.replaceSubrange(4..<8, with: OGSample.be(UInt32(bytes)))
        raw.replaceSubrange(8..<12, with: OGSample.be(48000))
        return try SampleWave.wav(from: raw)
    }
    func key(_ n: UInt32) -> String { AuditionCache.key(model: .dt2, path: "/Loops/A", hash: n, size: 100) }
    func testPersistentCacheSurvivesNewInstanceAndSupportsLongSample() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let data = try wave(bytes: 17 * 1024 * 1024)
        try AuditionCache(directory: dir).save(data, key: key(1))
        let url = try XCTUnwrap(AuditionCache(directory: dir).lookup(key(1)))
        XCTAssertEqual(try Data(contentsOf: url), data)
    }
    func testContentIdentityInvalidatesReplacementsAndSeparatesDevices() {
        let base = AuditionCache.key(model: .dt2, path: "/Loops/A", hash: 1, size: 100)
        XCTAssertEqual(base, key(1))
        XCTAssertNotEqual(base, key(2))
        XCTAssertNotEqual(base, AuditionCache.key(model: .og, path: "/Loops/A", hash: 1, size: 100))
        XCTAssertNotEqual(base, AuditionCache.key(model: .dt2, path: "/Loops/A", hash: 1, size: 200))
        XCTAssertNotEqual(base, AuditionCache.key(model: .dt2, path: "/Loops/B", hash: 1, size: 100))
    }
    func testLeastRecentlyUsedEvictionPreservesRecentPreview() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let data = try wave(), cache = AuditionCache(directory: dir, limit: data.count * 2)
        let first = try XCTUnwrap(cache.save(data, key: key(1)))
        let second = try XCTUnwrap(cache.save(data, key: key(2)))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: first.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2)], ofItemAtPath: second.path)
        XCTAssertNotNil(cache.lookup(key(1))) // Playback makes the first file newest.
        try cache.save(data, key: key(3))
        XCTAssertNotNil(cache.lookup(key(1)))
        XCTAssertNil(cache.lookup(key(2)))
        XCTAssertNotNil(cache.lookup(key(3)))
    }
    func testTruncatedCacheIsRemovedForRedownload() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = AuditionCache(directory: dir), data = try wave()
        let url = try XCTUnwrap(cache.save(data, key: key(1)))
        try data.dropLast(2).write(to: url)
        XCTAssertNil(cache.lookup(key(1)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
    func testInvalidKeysAndTooSmallBudgetDoNotWrite() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = AuditionCache(directory: dir, limit: 1)
        XCTAssertNil(try cache.save(wave(), key: key(1)))
        XCTAssertNil(cache.lookup("../../other"))
        XCTAssertNil(try AuditionCache(directory: dir).save(wave(), key: "../other"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
    }
}

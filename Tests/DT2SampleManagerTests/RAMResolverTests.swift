import XCTest
@testable import DT2SampleManager

final class RAMResolverTests: XCTestCase {
    @MainActor func testRepeatedReadsAndDuplicatesResolveOnlyOnce() async throws {
        let resolver = RAMSampleResolver()
        var queries = 0
        let lookup: (UInt32, Int) async throws -> Sample = { hash, size in
            queries += 1
            return Sample(id: "/sample-\(hash)", name: "sample", folder: "/", seconds: 0, bytes: size)
        }
        let entries = (0..<1016).map { ElektronReadParser.RAMEntry(index: $0, hash: UInt32($0 % 100), size: 100) }
        let first = try await resolver.resolve(entries, model: .dt2, lookup: lookup)
        XCTAssertEqual(queries, 100)
        let second = try await resolver.resolve(entries.reversed(), model: .dt2, lookup: lookup)
        XCTAssertEqual(first, second)
        XCTAssertEqual(queries, 100, "Polling must not issue another name lookup for every occupied slot")
    }
    @MainActor func testMovedSamplesReuseIdentityAndNewContentsResolve() async throws {
        let resolver = RAMSampleResolver()
        var queries = 0
        let lookup: (UInt32, Int) async throws -> Sample = { hash, size in
            queries += 1
            return Sample(id: "/\(hash)-\(size)", name: "sample", folder: "/", seconds: 0, bytes: size)
        }
        _ = try await resolver.resolve([.init(index: 0, hash: 7, size: 100)], model: .dt2, lookup: lookup)
        let moved = try await resolver.resolve([.init(index: 1015, hash: 7, size: 100)], model: .dt2, lookup: lookup)
        XCTAssertNil(moved[0].sample)
        XCTAssertEqual(moved[1015].sample?.id, "/7-100")
        XCTAssertEqual(queries, 1)
        _ = try await resolver.resolve([.init(index: 1015, hash: 7, size: 200)], model: .dt2, lookup: lookup)
        XCTAssertEqual(queries, 2)
        resolver.reset()
        _ = try await resolver.resolve([.init(index: 1015, hash: 7, size: 200)], model: .dt2, lookup: lookup)
        XCTAssertEqual(queries, 3, "Refresh must invalidate paths to discover external renames")
    }
    @MainActor func testFailedLookupIsNotCached() async throws {
        let resolver = RAMSampleResolver()
        let entries = [ElektronReadParser.RAMEntry(index: 0, hash: 7, size: 100)]
        do {
            _ = try await resolver.resolve(entries, model: .og) { _, _ in throw DeviceReadError.timeout }
            XCTFail("Must fail")
        } catch { }
        var queries = 0
        let result = try await resolver.resolve(entries, model: .og) { _, size in
            queries += 1
            return Sample(id: "/fixed", name: "fixed", folder: "/", seconds: 0, bytes: size)
        }
        XCTAssertEqual(queries, 1)
        XCTAssertEqual(result[0].sample?.id, "/fixed")
    }
}

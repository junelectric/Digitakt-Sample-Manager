import XCTest
@testable import DT2SampleManager
final class DriveCopyTests: XCTestCase {
    func raw(_ pcm: [Int16], stereo: Bool = true) -> [UInt8] {
        var header = [UInt8](repeating: 0, count: 64)
        header[1] = stereo ? 1 : 0
        header.replaceSubrange(4..<8, with: OGSample.be(UInt32(pcm.count * 2)))
        header.replaceSubrange(8..<12, with: OGSample.be(48000))
        header.replaceSubrange(16..<20, with: OGSample.be(UInt32(pcm.count / (stereo ? 2 : 1) - 1)))
        return header + pcm.flatMap { let n = UInt16(bitPattern: $0); return [UInt8(n >> 8), UInt8(n & 255)] }
    }
    func testDownmixExtremesCancellationAndLoopFrames() throws {
        let input = raw([32767,32767,-32768,-32768,12345,-12345,20000,0])
        let result = try OGSample.mono(input)
        XCTAssertEqual(result, raw([32767,-32768,0,10000], stereo: false))
        XCTAssertEqual(Array(result[12..<21]), Array(input[12..<21]))
        XCTAssertEqual(try OGSample.mono(result), result)
    }
    func testChannelHeaderAndMonoName() throws {
        let stereo = raw([1, 2, 3, 4])
        let info = try SampleChannelInfo(header: Array(stereo.prefix(64)))
        XCTAssertEqual(info.label, "STEREO")
        XCTAssertEqual(info.saving, 4)
        let mono = try OGSample.mono(stereo)
        let after = try SampleChannelInfo(header: mono)
        XCTAssertEqual(after.label, "MONO")
        XCTAssertEqual(after.pcmBytes, 4)
        XCTAssertEqual(after.saving, 0)
        XCTAssertEqual(OGSample.monoName("Kick"), "Kick_MONO")
        XCTAssertEqual(OGSample.monoName("Kick.WAV"), "Kick_MONO.WAV")
    }
    func testPersistentChannelMetadata() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("metadata.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let stereo = try SampleChannelInfo(header: raw([1, 2, 3, 4]))
        let mono = try SampleChannelInfo(header: raw([1, 2], stereo: false))
        let key = ChannelCacheKey(model: .dt2, path: "/Bass", hash: 1, size: 8)
        let changed = ChannelCacheKey(model: .dt2, path: "/Bass", hash: 2, size: 8)
        let changedSize = ChannelCacheKey(model: .dt2, path: "/Bass", hash: 1, size: 16)
        let otherFolder = ChannelCacheKey(model: .dt2, path: "/Other/Bass", hash: 1, size: 8)
        let og = ChannelCacheKey(model: .og, path: "/Bass", hash: 1, size: 8)
        var cache = ChannelMetadataCache(url: url)
        cache[key] = stereo; cache[og] = mono
        try cache.save()
        var reopened = ChannelMetadataCache(url: url)
        XCTAssertEqual(reopened[key], stereo)
        XCTAssertEqual(reopened[og], mono)
        XCTAssertNil(reopened[changed]); XCTAssertNil(reopened[changedSize]); XCTAssertNil(reopened[otherFolder])
        reopened[changed] = mono
        XCTAssertNil(reopened[key]); XCTAssertEqual(reopened[og], mono)
        try reopened.save()
        var restored = ChannelMetadataCache(url: url)
        XCTAssertEqual(restored[changed], mono)
        try restored.clear()
        XCTAssertNil(ChannelMetadataCache(url: url)[changed])
        try Data("invalid json".utf8).write(to: url)
        XCTAssertNil(ChannelMetadataCache(url: url)[changed])
    }
    func testRejectsMalformedAndOtherRates() {
        XCTAssertThrowsError(try OGSample.mono([0]))
        XCTAssertThrowsError(try OGSample.mono(raw([1,2,3])))
        var input = raw([1,2]); input[8] = 1
        XCTAssertThrowsError(try OGSample.mono(input))
    }
    func testReadbackDetectsPCMAndLoopChanges() {
        let input = raw([1,2], stereo: false)
        var actual = input; actual[63] = 10
        XCTAssertTrue(OGSample.sameAudio(input, actual))
        actual[65] = 42
        XCTAssertFalse(OGSample.sameAudio(input, actual))
        actual = input; actual[19] = 0
        XCTAssertFalse(OGSample.sameAudio(input, actual))
    }
    func testDestinationAndConflicts() throws {
        XCTAssertEqual(try OGSample.destination(folder: "/", name: "Kick"), "/Kick")
        XCTAssertEqual(try OGSample.destination(folder: "/Drums", name: "Kick"), "/Drums/Kick")
        for name in ["", "..", "a/b", "a\0b", "😀"] { XCTAssertThrowsError(try OGSample.destination(folder: "/", name: name)) }
        XCTAssertThrowsError(try OGSample.destination(folder: "/../", name: "Kick"))
        XCTAssertTrue(OGSample.conflicts("KICK", entries: [DeviceDirectoryEntry(name: "Kick", isFolder: true, size: 0, hash: 0)]))
    }
    @MainActor func testUploadBlockBoundariesAndFinalization() async throws {
        let input = raw(Array(repeating: 100, count: 9000), stereo: false)
        var received: [UInt8] = [], commands: [ElektronCommand] = []
        try await SampleUpload.send(input, path: "/Test", cancelled: { false }, progress: { _ in }) { command, args in
            commands.append(command)
            switch command {
            case .sampleWriteOpen:
                XCTAssertEqual(try ElektronReadParser.uint32(args, 0), UInt32(input.count))
                return [0,0,0,0,0xc0,1] + OGSample.be(42)
            case .sampleWrite:
                XCTAssertEqual(try ElektronReadParser.uint32(args, 0), 42)
                XCTAssertEqual(try ElektronReadParser.uint32(args, 8), UInt32(received.count))
                XCTAssertEqual(try ElektronReadParser.uint32(args, 4), UInt32(args.count - 12))
                XCTAssertLessThanOrEqual(args.count, 8204)
                received += args.dropFirst(12)
                return [0,0,0,0,0xc2,1] + OGSample.be(UInt32(received.count))
            case .sampleWriteClose:
                XCTAssertEqual(received, input)
                XCTAssertEqual(args, OGSample.be(42) + OGSample.be(UInt32(input.count)))
                return [0,0,0,0,0xc1,1] + args
            default: XCTFail(); throw DeviceReadError.unsupported
            }
        }
        XCTAssertEqual(commands, [.sampleWriteOpen, .sampleWrite, .sampleWrite, .sampleWrite, .sampleWriteClose])
    }
    @MainActor func testFailedBlockDoesNotRetryOrCommit() async {
        var commands: [ElektronCommand] = []
        do {
            try await SampleUpload.send(raw([1,2], stereo: false), path: "/Test", cancelled: { false }, progress: { _ in }) { command, _ in
                commands.append(command)
                if command == .sampleWriteOpen { return [0,0,0,0,0xc0,1] + OGSample.be(1) }
                throw DeviceReadError.timeout
            }
            XCTFail()
        } catch { XCTAssertEqual(commands, [.sampleWriteOpen, .sampleWrite]) }
    }
    @MainActor func testCancellationDoesNotCommit() async {
        var cancelled = false, commands: [ElektronCommand] = []
        do {
            try await SampleUpload.send(raw([1,2], stereo: false), path: "/Test", cancelled: { cancelled }, progress: { _ in cancelled = true }) { command, args in
                commands.append(command)
                return [0,0,0,0,command.rawValue | 0x80,1] + OGSample.be(command == .sampleWriteOpen ? 1 : UInt32(args.count - 12))
            }
            XCTFail()
        } catch { XCTAssertTrue(error is CancellationError); XCTAssertEqual(commands, [.sampleWriteOpen, .sampleWrite]) }
    }
    @MainActor func testWrongFinalHandleFails() async {
        do {
            try await SampleUpload.send(raw([1,2], stereo: false), path: "/Test", cancelled: { false }, progress: { _ in }) { command, args in
                if command == .sampleWriteClose { return [0,0,0,0,0xc1,1] + OGSample.be(99) + Array(args.suffix(4)) }
                return [0,0,0,0,command.rawValue | 0x80,1] + OGSample.be(command == .sampleWriteOpen ? 1 : UInt32(args.count - 12))
            }
            XCTFail()
        } catch { XCTAssertTrue(error is DriveCopyError) }
    }
}

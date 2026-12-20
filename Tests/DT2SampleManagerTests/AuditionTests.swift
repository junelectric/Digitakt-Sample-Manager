import XCTest
import AVFoundation
@testable import DT2SampleManager
final class AuditionTests: XCTestCase {
    func raw(channels: Int, pcm: [UInt8]) -> [UInt8] {
        var header = [UInt8](repeating: 0, count: 64)
        header[1] = UInt8(channels - 1)
        for (offset, value) in [(4, UInt32(pcm.count)), (8, UInt32(48000))] {
            for i in 0..<4 { header[offset + i] = UInt8((value >> (24 - i * 8)) & 255) }
        }
        return header + pcm
    }
    func testPCMByteOrderAndMonoWAV() throws {
        let wave = try SampleWave.wav(from: raw(channels: 1, pcm: Array(repeating: [UInt8(0x12),0x34,0xfe,0xdc], count: 2400).flatMap { $0 }))
        XCTAssertEqual(Array(wave.suffix(4)), [0x34,0x12,0xdc,0xfe])
        let audio = try AVAudioPlayer(data: wave)
        XCTAssertEqual(audio.numberOfChannels, 1)
        XCTAssertEqual(audio.duration, 0.1, accuracy: 0.000001)
    }
    func testStereoAndInvalidAudio() throws {
        let wave = try SampleWave.wav(from: raw(channels: 2, pcm: Array(repeating: [UInt8(0),1,0,2,0,3,0,4], count: 2400).flatMap { $0 }))
        let audio = try AVAudioPlayer(data: wave)
        XCTAssertEqual(audio.numberOfChannels, 2)
        XCTAssertEqual(audio.duration, 0.1, accuracy: 0.000001)
        XCTAssertThrowsError(try SampleWave.wav(from: raw(channels: 2, pcm: [0,1])))
        XCTAssertThrowsError(try SampleWave.wav(from: [0,1]))
        XCTAssertThrowsError(try SampleWave.wav(from: Array(raw(channels: 1, pcm: [0,1]).dropLast())))
    }
    func testAsymmetricStereoPreservesLeftAndRightThroughAudioDecoder() throws {
        // First half: left only. Second half: right only at a different level.
        let left: [UInt8] = [0x10, 0, 0, 0]
        let right: [UInt8] = [0, 0, 0x20, 0]
        let pcm = Array(repeating: left, count: 2400).flatMap { $0 }
            + Array(repeating: right, count: 2400).flatMap { $0 }
        let wave = try SampleWave.wav(from: raw(channels: 2, pcm: pcm))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: file) }
        try wave.write(to: file)
        let audio = try AVAudioFile(forReading: file)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 4800))
        try audio.read(into: buffer)
        let channels = try XCTUnwrap(buffer.floatChannelData)
        XCTAssertEqual(buffer.frameLength, 4800)
        XCTAssertEqual(channels[0][0], 0.125, accuracy: 0.000001)
        XCTAssertEqual(channels[1][0], 0, accuracy: 0.000001)
        XCTAssertEqual(channels[0][2400], 0, accuracy: 0.000001)
        XCTAssertEqual(channels[1][2400], 0.25, accuracy: 0.000001)
    }
}

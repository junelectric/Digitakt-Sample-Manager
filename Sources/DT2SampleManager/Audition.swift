import Foundation
import AVFoundation
import CryptoKit

enum AuditionMode {
    case quick, full
    static let quickSeconds = 1
}

enum AuditionError: LocalizedError {
    case unavailable, tooLarge, playback
    var errorDescription: String? {
        switch self {
        case .unavailable: L10n.text("このサンプルの音声を読み出せませんでした。factoryサンプルなど、読み出し制限がある場合があります。", "Could not read this sample's audio. Some samples, including factory samples, may have read restrictions.")
        case .tooLarge: L10n.text("このサンプルは試聴の上限（64 MB）を超えています。", "This sample exceeds the audition limit (64 MB).")
        case .playback: L10n.text("音声を再生できませんでした。Macの音声出力を確認してください。", "Could not play audio. Check your Mac's audio output.")
        }
    }
}
enum SampleWave {
    static func wav(from raw: [UInt8]) throws -> Data {
        guard raw.count >= 64, raw[0] == 0, raw[1] <= 1 else { throw DeviceReadError.malformed }
        let channels = Int(raw[1]) + 1
        let count = Int(try ElektronReadParser.uint32(raw, 4))
        let rate = try ElektronReadParser.uint32(raw, 8)
        guard rate >= 8000, rate <= 192000, count > 0, count == raw.count - 64, count % (channels * 2) == 0 else { throw DeviceReadError.malformed }
        var wave = Data()
        func word(_ n: UInt32, bytes: Int) { for shift in 0..<bytes { wave.append(UInt8((n >> (shift * 8)) & 255)) } }
        wave.append(contentsOf: "RIFF".utf8); word(UInt32(count + 36), bytes: 4)
        wave.append(contentsOf: "WAVEfmt ".utf8); word(16, bytes: 4)
        word(1, bytes: 2); word(UInt32(channels), bytes: 2); word(rate, bytes: 4)
        word(rate * UInt32(channels * 2), bytes: 4); word(UInt32(channels * 2), bytes: 2); word(16, bytes: 2)
        wave.append(contentsOf: "data".utf8); word(UInt32(count), bytes: 4)
        // Device PCM is signed 16-bit big-endian; WAV PCM is little-endian.
        for offset in stride(from: 64, to: raw.count, by: 2) { wave.append(raw[offset + 1]); wave.append(raw[offset]) }
        return wave
    }
}
@MainActor final class AuditionPlayer: NSObject, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    var onFinish: (() -> Void)?
    private var stopTask: Task<Void, Never>?
    func play(_ wave: Data) throws {
        stop()
        let player = try AVAudioPlayer(data: wave)
        player.volume = 0.5
        player.delegate = self
        self.player = player
        guard player.prepareToPlay(), player.play() else { self.player = nil; throw AuditionError.playback }
    }
    func play(file: URL, limit: Int? = nil) throws {
        stop()
        let player = try AVAudioPlayer(contentsOf: file)
        player.volume = 0.5
        player.delegate = self
        self.player = player
        guard player.prepareToPlay(), player.play() else { self.player = nil; throw AuditionError.playback }
        if let limit, player.duration > Double(limit) {
            stopTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(limit)) } catch { return }
                guard let self else { return }
                self.stop()
                self.onFinish?()
            }
        }
    }
    func stop() {
        stopTask?.cancel()
        stopTask = nil
        player?.stop()
        player = nil
    }
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finishedID = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let current = self.player, ObjectIdentifier(current) == finishedID else { return }
            self.stop(); self.onFinish?()
        }
    }
}
extension USBDigitaktDevice {
    func downloadSample(_ path: String, cancelled: () -> Bool, progress: (Double) -> Void) async throws -> Data {
        try SampleWave.wav(from: await downloadRawSample(path, cancelled: cancelled, progress: progress))
    }
    func downloadRawSample(_ path: String, cancelled: () -> Bool, progress: (Double) -> Void) async throws -> [UInt8] {
        try await readSample(path, seconds: nil, cancelled: cancelled, progress: progress).raw
    }
    func downloadQuickSample(_ path: String, cancelled: () -> Bool, progress: (Double) -> Void) async throws -> (wave: Data, complete: Bool) {
        let result = try await readSample(path, seconds: AuditionMode.quickSeconds, cancelled: cancelled, progress: progress)
        return (try SampleWave.wav(from: result.raw), result.complete)
    }
    /// Only read the sample header; no full audio download for channel inspection.
    func inspectSample(_ path: String, cancelled: () -> Bool) async throws -> SampleChannelInfo {
        let raw = try await readSample(path, seconds: 0, cancelled: cancelled, progress: { _ in }).raw
        return try SampleChannelInfo(header: raw)
    }
    private func readSample(_ path: String, seconds: Int?, cancelled: () -> Bool, progress: (Double) -> Void) async throws -> (raw: [UInt8], complete: Bool) {
        guard let pathBytes = path.data(using: .windowsCP1252) else { throw AuditionError.unavailable }
        func be(_ n: UInt32) -> [UInt8] { [24,16,8,0].map { UInt8((n >> $0) & 255) } }
        let opened = try await session.request(.sampleOpen, arguments: Array(pathBytes) + [0])
        guard opened.count >= 14, opened[5] == 1 else { throw AuditionError.unavailable }
        let handle = try ElektronReadParser.uint32(opened, 6)
        let length = Int(try ElektronReadParser.uint32(opened, 10))
        do {
            guard seconds != nil || length <= 64 * 1024 * 1024 else { throw AuditionError.tooLarge }
            guard length >= 64 else { throw DeviceReadError.malformed }
            var audio: [UInt8] = []
            var target = length
            audio.reserveCapacity(seconds == nil ? length : 8192)
            while audio.count < target {
                if cancelled() { throw CancellationError() }
                let count = min(seconds == 0 ? 64 : 8192, target - audio.count)
                let offset = audio.count
                let block = try await session.request(.sampleRead, arguments: be(handle) + be(UInt32(count)) + be(UInt32(offset)))
                guard block.count == 22 + count, block[5] == 1,
                      try ElektronReadParser.uint32(block, 6) == handle,
                      try ElektronReadParser.uint32(block, 10) == UInt32(count),
                      try ElektronReadParser.uint32(block, 14) == UInt32(offset) else { throw DeviceReadError.malformed }
                audio.append(contentsOf: block[22...])
                if offset == 0, let seconds {
                    let rate = try ElektronReadParser.uint32(audio, 8)
                    let pcmBytes = Int(try ElektronReadParser.uint32(audio, 4))
                    guard audio[0] == 0, audio[1] <= 1, (8000...192000).contains(rate),
                          pcmBytes > 0, pcmBytes == length - 64 else { throw DeviceReadError.malformed }
                    let frameBytes = (Int(audio[1]) + 1) * 2
                    guard pcmBytes % frameBytes == 0 else { throw DeviceReadError.malformed }
                    target = min(length, 64 + Int(rate) * frameBytes * seconds)
                }
                progress(Double(audio.count) / Double(target))
            }
            if target < length && seconds != 0 {
                audio.replaceSubrange(4..<8, with: be(UInt32(target - 64)))
            }
            _ = try await session.request(.sampleClose, arguments: be(handle))
            return (audio, target == length)
        } catch {
            _ = try? await session.request(.sampleClose, arguments: be(handle))
            throw error
        }
    }
}

/// Disposable, bounded local previews. Keys include the fresh device content identity.
struct AuditionCache {
    let directory: URL
    let limit: Int
    init(directory: URL? = nil, limit: Int = 2 * 1024 * 1024 * 1024) {
        self.directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.dt2samplemanager.app/Auditions-v1", isDirectory: true)
        self.limit = limit
    }
    static func key(model: DeviceModel, path: String, hash: UInt32, size: Int) -> String {
        let identity = "v1\n\(model.rawValue)\n\(path)\n\(hash)\n\(size)"
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static func quickKey(_ fullKey: String) -> String {
        SHA256.hash(data: Data("quick-v1:\(AuditionMode.quickSeconds):\(fullKey)".utf8))
            .map { String(format: "%02x", $0) }.joined()
    }
    private func file(_ key: String) -> URL? {
        guard key.count == 64, key.allSatisfy({ "0123456789abcdef".contains($0) }) else { return nil }
        return directory.appendingPathComponent(key + ".wav")
    }
    func lookup(_ key: String) -> URL? {
        guard let url = file(key), let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        // Our own WAV files always have the canonical 44-byte PCM16 header.
        guard let header = try? handle.read(upToCount: 44), header.count == 44,
              header.prefix(4) == Data("RIFF".utf8), header[8..<16] == Data("WAVEfmt ".utf8),
              header[36..<40] == Data("data".utf8),
              let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber else {
            remove(key); return nil
        }
        let pcmBytes = header[40..<44].enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << ($1.offset * 8) }
        guard pcmBytes > 0, Int64(pcmBytes) + 44 == size.int64Value,
              let audio = try? AVAudioFile(forReading: url), audio.length > 0 else { remove(key); return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return url
    }
    @discardableResult func save(_ wave: Data, key: String) throws -> URL? {
        guard wave.count <= limit, let url = file(key) else { return nil }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try wave.write(to: url, options: .atomic)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey])
        let entries = files.filter { $0.pathExtension == "wav" }.compactMap { file -> (URL, Int, Date)? in
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]), values.isRegularFile == true else { return nil }
            return (file, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.1 }
        for entry in entries.sorted(by: { $0.2 < $1.2 }) where total > limit && entry.0 != url {
            try FileManager.default.removeItem(at: entry.0); total -= entry.1
        }
        return url
    }
    func remove(_ key: String) { if let url = file(key) { try? FileManager.default.removeItem(at: url) } }
}
extension USBDigitaktDevice {
    func auditionCacheKey(_ sample: Sample) async throws -> String {
        let entries = try await readDirectory(sample.folder)
        guard let entry = entries.first(where: { !$0.isFolder && $0.name == sample.name }) else { throw AuditionError.unavailable }
        return AuditionCache.key(model: model, path: sample.id, hash: entry.hash, size: entry.size)
    }
}

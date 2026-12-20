import Foundation

enum DriveCopyError: LocalizedError {
    case invalidAudio, rate, rejected, verification, path
    var errorDescription: String? {
        switch self {
        case .invalidAudio: L10n.text("コピー元の音声データが不正です。", "The source audio data is invalid.")
        case .rate: L10n.text("OGへのコピーは48 kHzのサンプルに対応しています。", "Copying to OG supports 48 kHz samples.")
        case .rejected: L10n.text("本体が転送を受け付けませんでした。空き容量と接続を確認してください。", "The device rejected the transfer. Check free space and the connection.")
        case .verification: L10n.text("転送後の音声を確認できませんでした。本体側のファイルを確認してください。再転送はしていません。", "Could not verify audio after transfer. Check the file on the device. The transfer was not retried.")
        case .path: L10n.text("このファイル名・フォルダにはコピーできません。", "Cannot copy to this filename or folder.")
        }
    }
}
/// The device sample format uses a 64-byte header and signed big-endian PCM16.
enum OGSample {
    static func be(_ n: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8((n >> $0) & 255) } }
    static func validate(_ raw: [UInt8]) throws {
        guard raw.count >= 66, raw[0] == 0, raw[1] <= 1,
              try ElektronReadParser.uint32(raw, 4) == raw.count - 64,
              (raw.count - 64) % ((Int(raw[1]) + 1) * 2) == 0 else { throw DriveCopyError.invalidAudio }
        guard try ElektronReadParser.uint32(raw, 8) == 48000 else { throw DriveCopyError.rate }
    }
    static func mono(_ raw: [UInt8]) throws -> [UInt8] {
        try validate(raw)
        guard raw[1] == 1 else { return raw }
        var result = Array(raw.prefix(64))
        result[1] = 0
        result.replaceSubrange(4..<8, with: be(UInt32((raw.count - 64) / 2)))
        result.reserveCapacity(64 + (raw.count - 64) / 2)
        for i in stride(from: 64, to: raw.count, by: 4) {
            let left = Int32(Int16(bitPattern: UInt16(raw[i]) << 8 | UInt16(raw[i + 1])))
            let right = Int32(Int16(bitPattern: UInt16(raw[i + 2]) << 8 | UInt16(raw[i + 3])))
            let value = UInt16(bitPattern: Int16((left + right) / 2))
            result.append(UInt8(value >> 8)); result.append(UInt8(value & 255))
        }
        return result
    }
    static func sameAudio(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        guard (try? validate(lhs)) != nil, (try? validate(rhs)) != nil else { return false }
        return lhs[1] == rhs[1] && lhs[4..<21] == rhs[4..<21] && lhs.dropFirst(64) == rhs.dropFirst(64)
    }
    static func destination(folder: String, name: String) throws -> String {
        guard folder.hasPrefix("/"), !folder.contains("\0"), !name.isEmpty,
              name != ".", name != "..", !name.contains("/"), !name.contains("\0"),
              !folder.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { throw DriveCopyError.path }
        let path = (folder == "/" ? "/" : folder + "/") + name
        guard let bytes = path.data(using: .windowsCP1252), bytes.count <= 1019 else { throw DriveCopyError.path }
        return path
    }
    static func monoName(_ name: String) -> String {
        // Device sample names usually have no extension; preserve a WAV extension if present.
        if name.lowercased().hasSuffix(".wav") { return String(name.dropLast(4)) + "_MONO" + name.suffix(4) }
        return name + "_MONO"
    }
    static func conflicts(_ name: String, entries: [DeviceDirectoryEntry]) -> Bool {
        entries.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }
}
/// Metadata read from the device header, not inferred from name or file size.
struct SampleChannelInfo: Equatable, Codable {
    let channels: Int
    let pcmBytes: Int
    init(header: [UInt8]) throws {
        guard header.count >= 64, header[0] == 0, header[1] <= 1 else { throw DriveCopyError.invalidAudio }
        let count = Int(try ElektronReadParser.uint32(header, 4))
        let channels = Int(header[1]) + 1
        guard count > 0, count % (channels * 2) == 0,
              try ElektronReadParser.uint32(header, 8) == 48000 else { throw DriveCopyError.invalidAudio }
        self.channels = channels; self.pcmBytes = count
    }
    var saving: Int { channels == 2 ? pcmBytes / 2 : 0 }
    var label: String { channels == 2 ? "STEREO" : "MONO" }
}
// Only metadata is persisted; never cache by name alone or read audio to restore labels.
struct ChannelCacheKey: Hashable, Codable {
    let model: DeviceModel
    let path: String
    let hash: UInt32
    let size: Int
}
struct ChannelMetadataCache {
    private let url: URL
    private var entries: [ChannelCacheKey: SampleChannelInfo] = [:]
    init(url: URL? = nil) {
        self.url = url ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DigitaktSampleManager", isDirectory: true)
            .appendingPathComponent("channel-metadata-v1.json")
        if let data = try? Data(contentsOf: self.url),
           let decoded = try? JSONDecoder().decode([ChannelCacheKey: SampleChannelInfo].self, from: data) {
            entries = decoded.filter { key, info in
                key.size > 0 && (info.channels == 1 || info.channels == 2) && info.pcmBytes > 0 && info.pcmBytes % (info.channels * 2) == 0
            }
        }
    }
    subscript(key: ChannelCacheKey) -> SampleChannelInfo? {
        get { entries[key] }
        set {
            // Discard outdated versions of the same path, but keep other models separate.
            if newValue != nil {
                for old in Array(entries.keys) where old.model == key.model && old.path == key.path && old != key {
                    entries.removeValue(forKey: old)
                }
            }
            entries[key] = newValue
        }
    }
    func save() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(entries).write(to: url, options: .atomic)
    }
    mutating func clear() throws {
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        entries.removeAll()
    }
}
/// Stop on the first ambiguous response. Never retry a write or finalize an incomplete file.
@MainActor enum SampleUpload {
    static func send(_ raw: [UInt8], path: String, cancelled: () -> Bool,
                     progress: (Double) -> Void,
                     request: (ElektronCommand, [UInt8]) async throws -> [UInt8]) async throws {
        try OGSample.validate(raw)
        guard raw[1] == 0, let encoded = path.data(using: .windowsCP1252),
              encoded.count <= 1019, !path.contains("\0") else { throw DriveCopyError.path }
        if cancelled() { throw CancellationError() }
        let opened = try await request(.sampleWriteOpen, OGSample.be(UInt32(raw.count)) + Array(encoded) + [0])
        guard opened.count >= 10, opened[5] == 1 else { throw DriveCopyError.rejected }
        let handle = try ElektronReadParser.uint32(opened, 6)
        for offset in stride(from: 0, to: raw.count, by: 8192) {
            if cancelled() { throw CancellationError() }
            let end = min(offset + 8192, raw.count)
            let args = OGSample.be(handle) + OGSample.be(UInt32(end - offset)) + OGSample.be(UInt32(offset)) + raw[offset..<end]
            let reply = try await request(.sampleWrite, args)
            guard reply.count >= 10, reply[5] == 1 else { throw DriveCopyError.rejected }
            // The response reports the cumulative byte count, including the header.
            let written = try ElektronReadParser.uint32(reply, 6)
            guard written == end else { throw DeviceReadError.malformed }
            progress(Double(end) / Double(raw.count))
        }
        if cancelled() { throw CancellationError() }
        let closed = try await request(.sampleWriteClose, OGSample.be(handle) + OGSample.be(UInt32(raw.count)))
        guard closed.count >= 14, closed[5] == 1,
              try ElektronReadParser.uint32(closed, 6) == handle,
              try ElektronReadParser.uint32(closed, 10) == raw.count else { throw DriveCopyError.verification }
    }
}
extension USBDigitaktDevice {
    /// Returns false for an existing name, without opening a writer.
    func copySampleToDrive(_ raw: [UInt8], name: String, folder: String,
                           cancelled: () -> Bool, progress: (String, Double) -> Void) async throws -> Bool {
        guard model == .og else { throw DeviceReadError.unsupported }
        return try await writeVerifiedMono(raw, name: name, folder: folder, cancelled: cancelled, progress: progress)
    }
    /// Explicit opt-in path for DT2; the original is never a destination.
    func writeDT2Mono(_ raw: [UInt8], source: Sample, cancelled: () -> Bool, progress: (String, Double) -> Void) async throws -> Bool {
        guard model == .dt2 else { throw DeviceReadError.unsupported }
        return try await writeVerifiedMono(raw, name: OGSample.monoName(source.name), folder: source.folder, cancelled: cancelled, progress: progress, finishStartedWrite: true)
    }
    private func writeVerifiedMono(_ raw: [UInt8], name: String, folder: String,
                                   cancelled: () -> Bool, progress: (String, Double) -> Void, finishStartedWrite: Bool = false) async throws -> Bool {
        let path = try OGSample.destination(folder: folder, name: name)
        let entries = try await readDirectory(folder)
        guard !OGSample.conflicts(name, entries: entries) else { return false }
        if cancelled() { throw CancellationError() }
        try await SampleUpload.send(raw, path: path, cancelled: { !finishStartedWrite && cancelled() }, progress: { progress(L10n.text("転送", "Transferring"), $0) }) {
            try await self.session.request($0, arguments: $1)
        }
        // Once committed, finish verification even if Stop was pressed meanwhile.
        let actual = try await downloadRawSample(path, cancelled: { false }) { progress(L10n.text("確認", "Verifying"), $0) }
        guard OGSample.sameAudio(raw, actual) else { throw DriveCopyError.verification }
        _ = try await loadFolder(folder, force: true)
        return true
    }
}

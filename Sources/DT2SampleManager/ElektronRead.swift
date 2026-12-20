import Foundation
import CoreMIDI

enum DeviceReadError: LocalizedError {
    case disconnected, midi(Int32), timeout, malformed, unsupported, readOnly
    var errorDescription: String? {
        switch self {
        case .disconnected: L10n.text("DigitaktのUSB MIDI入出力が見つかりません。接続を確認してください。", "Digitakt USB MIDI input/output was not found. Check the connection.")
        case .midi(let code): L10n.text("MIDI接続エラー（\(code)）", "MIDI connection error (\(code))")
        case .timeout: L10n.text("Digitaktからの応答がありません。USB MIDI設定と接続を確認してください。", "No response from Digitakt. Check USB MIDI settings and connection.")
        case .malformed: L10n.text("実機からの応答を正しく読み取れませんでした。", "Could not read the device response correctly.")
        case .unsupported: L10n.text("この機種・応答形式にはまだ対応していません。", "This device or response format is not yet supported.")
        case .readOnly: L10n.text("この操作は利用できません。RAM専用の登録・移動・解除操作を使用してください。", "This operation is unavailable. Use the dedicated RAM load, move or remove operations.")
        }
    }
}
// Independent implementation of the Elektron transfer wire format.
// Protocol reference: Elektroid elektron.c (see PROTOCOL.md). RAM load/unload and sample transfer; OG sample deletion; no folder deletion or pattern writes.
enum ElektronCommand: UInt8 { case ping = 1, version = 2, directory = 0x10, ram = 0x17, resolveSample = 0x23, sampleOpen = 0x30, sampleClose = 0x31, sampleRead = 0x32, loadSample = 0x19, clearSample = 0x18, sampleWriteOpen = 0x40, sampleWriteClose = 0x41, sampleWrite = 0x42, deleteSample = 0x20 }
enum ElektronWire {
    static let header: [UInt8] = [0xf0, 0, 0x20, 0x3c, 0x10, 0]
    static func encode(_ payload: [UInt8]) -> [UInt8] {
        var result = header
        for base in stride(from: 0, to: payload.count, by: 7) {
            let group = Array(payload[base..<min(base + 7, payload.count)])
            let flags = group.enumerated().reduce(UInt8(0)) { $0 | (($1.element >> 7) << (6 - $1.offset)) }
            result.append(flags)
            result.append(contentsOf: group.map { $0 & 0x7f })
        }
        result.append(0xf7)
        return result
    }
    static func decode(_ frame: [UInt8]) throws -> [UInt8] {
        guard frame.starts(with: header), frame.last == 0xf7 else { throw DeviceReadError.malformed }
        let packed = Array(frame.dropFirst(header.count).dropLast())
        guard !packed.isEmpty, packed.count % 8 != 1, packed.allSatisfy({ $0 < 128 }) else { throw DeviceReadError.malformed }
        var result: [UInt8] = []
        for base in stride(from: 0, to: packed.count, by: 8) {
            for offset in 1..<min(8, packed.count - base) {
                result.append(packed[base + offset] | (((packed[base] >> (7 - offset)) & 1) << 7))
            }
        }
        return result
    }
}
// Handles arbitrary MIDI packet boundaries and MIDI realtime bytes within SysEx.
struct SysExFramer {
    private var buffer: [UInt8] = []
    mutating func feed(_ bytes: [UInt8]) -> [[UInt8]] {
        var messages: [[UInt8]] = []
        for byte in bytes {
            if byte >= 0xf8 { continue }
            if byte == 0xf0 { buffer = [byte] }
            else if !buffer.isEmpty {
                if byte == 0xf7 { buffer.append(byte); messages.append(buffer); buffer.removeAll(keepingCapacity: true) }
                else if byte < 0x80, buffer.count < 8_000_000 { buffer.append(byte) }
                else { buffer.removeAll(keepingCapacity: true) }
            }
        }
        return messages
    }
}
@MainActor final class ElektronReadSession {
    private var client: MIDIClientRef = 0
    private var input: MIDIPortRef = 0
    private var output: MIDIPortRef = 0
    private var destination: MIDIEndpointRef = 0
    private var source: MIDIEndpointRef = 0
    private var sequence: UInt16 = 0
    private var framer = SysExFramer()
    private var pending: CheckedContinuation<[UInt8], Error>?
    private var expectedSequence: UInt16 = 0
    private var expectedCommand: UInt8 = 0
    private var timeoutTask: Task<Void, Never>?
    private(set) var endpointName = ""
    func connect(model: DeviceModel) throws {
        close()
        func check(_ status: OSStatus) throws { if status != noErr { throw DeviceReadError.midi(status) } }
        do {
            try check(MIDIClientCreateWithBlock("Digitakt Sample Manager Read" as CFString, &client) { @Sendable _ in })
            func matches(_ ref: MIDIObjectRef) -> Bool {
                var value: Unmanaged<CFString>?
                MIDIObjectGetStringProperty(ref, kMIDIPropertyDisplayName, &value)
                let name = value?.takeRetainedValue() as String? ?? ""
                let isII = name.localizedCaseInsensitiveContains("Digitakt II")
                let match = name.localizedCaseInsensitiveContains("Digitakt") && (model == .dt2 ? isII : !isII)
                if match { endpointName = name }
                return match
            }
            source = (0..<MIDIGetNumberOfSources()).map { MIDIGetSource($0) }.first(where: matches) ?? 0
            destination = (0..<MIDIGetNumberOfDestinations()).map { MIDIGetDestination($0) }.first(where: matches) ?? 0
            guard source != 0, destination != 0 else { throw DeviceReadError.disconnected }
            try check(MIDIInputPortCreateWithBlock(client, "Digitakt Read Input" as CFString, &input) { @Sendable [weak self] packets, _ in
                var bytes: [UInt8] = []
                var packet = UnsafeRawPointer(packets).advanced(by: MemoryLayout<MIDIPacketList>.offset(of: \.packet)!).assumingMemoryBound(to: MIDIPacket.self)
                for _ in 0..<packets.pointee.numPackets {
                    let count = Int(packet.pointee.length)
                    let start = UnsafeRawPointer(packet).advanced(by: MemoryLayout<MIDIPacket>.offset(of: \.data)!).assumingMemoryBound(to: UInt8.self)
                    bytes.append(contentsOf: UnsafeBufferPointer(start: start, count: count))
                    packet = UnsafePointer(MIDIPacketNext(packet))
                }
                let captured = bytes
                DispatchQueue.main.async { [weak self] in self?.receive(captured) }
            })
            try check(MIDIOutputPortCreate(client, "Digitakt Read Requests" as CFString, &output))
            try check(MIDIPortConnectSource(input, source, nil))
        } catch { close(); throw error }
    }
    func close() {
        timeoutTask?.cancel(); timeoutTask = nil
        let continuation = pending; pending = nil
        continuation?.resume(throwing: DeviceReadError.disconnected)
        if input != 0 { MIDIPortDispose(input); input = 0 }
        if output != 0 { MIDIPortDispose(output); output = 0 }
        if client != 0 { MIDIClientDispose(client); client = 0 }
        destination = 0; source = 0; framer = SysExFramer()
    }
    private func receive(_ bytes: [UInt8]) {
        for frame in framer.feed(bytes) {
            guard let payload = try? ElektronWire.decode(frame), payload.count >= 5,
                  UInt16(payload[2]) << 8 | UInt16(payload[3]) == expectedSequence,
                  payload[4] == expectedCommand, let continuation = pending else { continue }
            pending = nil; timeoutTask?.cancel(); timeoutTask = nil
            continuation.resume(returning: payload)
        }
    }
    func request(_ command: ElektronCommand, arguments: [UInt8] = []) async throws -> [UInt8] {
        guard destination != 0 else { throw DeviceReadError.disconnected }
        guard pending == nil else { throw DeviceReadError.unsupported }
        try Task.checkCancellation()
        // Only sample upload blocks may exceed the short control-request limit.
        guard arguments.count <= (command == .sampleWrite ? 8204 : 1024) else { throw DeviceReadError.unsupported }
        sequence &+= 1
        expectedSequence = sequence; expectedCommand = command.rawValue | 0x80
        let bytes = ElektronWire.encode([UInt8(sequence >> 8), UInt8(sequence & 255), 0, 0, command.rawValue] + arguments)
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            let capacity = bytes.count + 256
            let raw = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: MemoryLayout<MIDIPacketList>.alignment)
            defer { raw.deallocate() }
            let list = raw.bindMemory(to: MIDIPacketList.self, capacity: 1)
            let first = MIDIPacketListInit(list)
            let packet: UnsafeMutablePointer<MIDIPacket>? = bytes.withUnsafeBufferPointer { MIDIPacketListAdd(list, capacity, first, 0, bytes.count, $0.baseAddress!) }
            guard packet != nil else { pending = nil; continuation.resume(throwing: DeviceReadError.malformed); return }
            let status = MIDISend(output, destination, list)
            if status != noErr { pending = nil; continuation.resume(throwing: DeviceReadError.midi(status)); return }
            timeoutTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                guard let self, let pending = self.pending else { return }
                self.pending = nil; pending.resume(throwing: DeviceReadError.timeout)
            }
        }
    }
}

struct DeviceDirectoryEntry: Equatable {
    let name: String
    let isFolder: Bool
    let size: Int
    let hash: UInt32
}
enum ElektronReadParser {
    static func uint32(_ bytes: [UInt8], _ offset: Int) throws -> UInt32 {
        guard offset >= 0, offset + 4 <= bytes.count else { throw DeviceReadError.malformed }
        return bytes[offset..<offset + 4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }
    static func string(_ bytes: [UInt8], at offset: Int) throws -> (String, Int) {
        guard offset >= 0, offset < bytes.count, let end = bytes[offset...].firstIndex(of: 0),
              let text = String(bytes: bytes[offset..<end], encoding: .windowsCP1252) else { throw DeviceReadError.malformed }
        return (text, end + 1)
    }
    static func directory(_ response: [UInt8]) throws -> [DeviceDirectoryEntry] {
        guard response.count >= 5, response[4] == 0x90 else { throw DeviceReadError.malformed }
        var result: [DeviceDirectoryEntry] = []
        var offset = 5
        while offset < response.count {
            guard offset + 10 < response.count else { throw DeviceReadError.malformed }
            let hash = try uint32(response, offset)
            let size = try uint32(response, offset + 4)
            let kind = response[offset + 9]
            guard kind == 0x44 || kind == 0x46 else { throw DeviceReadError.unsupported }
            let (name, next) = try string(response, at: offset + 10)
            guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else { throw DeviceReadError.malformed }
            result.append(DeviceDirectoryEntry(name: name, isFolder: kind == 0x44, size: Int(size), hash: hash))
            offset = next
        }
        return result
    }
    struct RAMEntry { let index: Int; let hash: UInt32; let size: Int }
    static func ram(_ response: [UInt8], model: DeviceModel) throws -> [RAMEntry] {
        guard response.count >= 9, response[4] == 0x97 else { throw DeviceReadError.malformed }
        let count = Int(try uint32(response, 5))
        let expected = model == .dt2 ? 1023 : 127
        guard count == expected, response.count >= 9 + count * 11 else { throw DeviceReadError.unsupported }
        var result: [RAMEntry] = []
        var seen: Set<Int> = []
        for entry in 0..<count {
            let offset = 9 + entry * 11
            let address = Int(response[offset + 8]) << 8 | Int(response[offset + 9])
            guard address == entry + 1 else { throw DeviceReadError.malformed }
            // DT2 has a reserved OFF entry at each multiple of 128.
            if address % 128 == 0 { continue }
            let index = (address / 128) * 127 + address % 128 - 1
            guard index < model.slotCount, seen.insert(index).inserted else { throw DeviceReadError.malformed }
            result.append(RAMEntry(index: index, hash: try uint32(response, offset), size: Int(try uint32(response, offset + 4))))
        }
        guard result.count == model.slotCount else { throw DeviceReadError.malformed }
        // Remaining bytes describe track references, not additional sample slots.
        return result
    }
}

// A RAM reply already carries the content identity. Resolve its path once,
// even when the sample is present in several slots or is moved repeatedly.
@MainActor final class RAMSampleResolver {
    private struct Key: Hashable { let hash: UInt32; let size: Int }
    private var cache: [Key: Sample] = [:]
    func reset() { cache.removeAll() }
    func resolve(_ entries: [ElektronReadParser.RAMEntry], model: DeviceModel,
                 lookup: (UInt32, Int) async throws -> Sample) async throws -> [RAMSlot] {
        var next: [Key: Sample] = [:]
        var slots = (0..<model.slotCount).map { RAMSlot(id: $0, sample: nil) }
        for entry in entries where entry.size > 0 {
            guard slots.indices.contains(entry.index) else { throw DeviceReadError.malformed }
            let key = Key(hash: entry.hash, size: entry.size)
            let sample: Sample
            if let known = next[key] ?? cache[key] { sample = known }
            else { sample = try await lookup(entry.hash, entry.size) }
            next[key] = sample
            slots[entry.index].sample = sample
        }
        cache = next // Bound the cache to samples currently in RAM.
        return slots
    }
}

@MainActor final class USBDigitaktDevice: SampleDevice {
    let model: DeviceModel
    let session = ElektronReadSession()
    private(set) var status = L10n.text("USB · 読み取り準備中", "USB · Preparing to read")
    private var directories: [String: [DeviceDirectoryEntry]] = [:]
    private var cachedSlots: [RAMSlot] = []
    private let ramResolver = RAMSampleResolver()
    init(model: DeviceModel) { self.model = model }
    func refresh() async throws -> LibrarySnapshot {
        ramResolver.reset() // Refresh also discovers external +Drive renames.
        try session.connect(model: model)
        let ping = try await session.request(.ping)
        guard ping.count >= 8 else { throw DeviceReadError.malformed }
        let (name, _) = try ElektronReadParser.string(ping, at: 7 + Int(ping[6]))
        guard (model == .dt2 && name == "Digitakt II") || (model == .og && name == "Digitakt") else { throw DeviceReadError.unsupported }
        let version = try await session.request(.version)
        let (os, _) = try ElektronReadParser.string(version, at: 10)
        status = L10n.text("USB · \(name) · OS \(os) · RAM編集対応", "USB · \(name) · OS \(os) · RAM editing supported")
        let root = try await readDirectory("/")
        let slots = try await readRAM()
        directories = ["/": root]
        cachedSlots = slots
        return snapshot()
    }
    func readRAM() async throws -> [RAMSlot] {
        let response = try await session.request(.ram, arguments: [255, 255, 255, 255])
        let entries = try ElektronReadParser.ram(response, model: model)
        let slots = try await ramResolver.resolve(entries, model: model) { hash, size in
            func bytes(_ value: UInt32) -> [UInt8] { [24,16,8,0].map { UInt8((value >> $0) & 255) } }
            let reply = try await self.session.request(.resolveSample, arguments: bytes(hash) + bytes(UInt32(size)))
            guard reply.count >= 15, reply[5] != 0 else { throw DeviceReadError.malformed }
            let (path, _) = try ElektronReadParser.string(reply, at: 14)
            let url = URL(fileURLWithPath: path)
            return Sample(id: path, name: url.lastPathComponent, folder: url.deletingLastPathComponent().path, seconds: 0, bytes: size)
        }
        cachedSlots = slots
        return slots
    }

    func cachedDirectoryEntry(folder: String, name: String) -> DeviceDirectoryEntry? { directories[folder]?.first { $0.name == name } }
    func readDirectory(_ path: String) async throws -> [DeviceDirectoryEntry] {
        guard let encoded = path.data(using: .windowsCP1252) else { throw DeviceReadError.unsupported }
        return try ElektronReadParser.directory(await session.request(.directory, arguments: Array(encoded) + [0]))
    }
    func loadFolder(_ path: String, force: Bool = false) async throws -> LibrarySnapshot {
        if force || directories[path] == nil { directories[path] = try await readDirectory(path) }
        return snapshot()
    }
    func snapshot() -> LibrarySnapshot {
        func path(_ parent: String, _ child: String) -> String { parent == "/" ? "/" + child : parent + "/" + child }
        func folders(_ parent: String) -> [DriveFolder] {
            (directories[parent] ?? []).filter(\.isFolder).map { entry in
                let fullPath = path(parent, entry.name)
                let children = folders(fullPath)
                return DriveFolder(id: fullPath, name: entry.name, children: children.isEmpty ? nil : children)
            }
        }
        let samples = directories.keys.sorted().flatMap { parent in
            (directories[parent] ?? []).filter { !$0.isFolder }.map { entry in
                Sample(id: path(parent, entry.name), name: entry.name, folder: parent, seconds: 0, bytes: entry.size)
            }
        }
        return LibrarySnapshot(folders: folders("/"), samples: samples, slots: cachedSlots)
    }
    func register(_ samples: [Sample], at target: Int, progress: (Int, Int) -> Void) async throws -> LibrarySnapshot {
        let fresh = try await readRAM()
        try RAMRegistration.validate(samples, at: target, slots: fresh)
        let knownPaths = Set(snapshot().samples.map(\.id))
        guard samples.allSatisfy({ knownPaths.contains($0.id) }) else { throw DeviceReadError.malformed }
        // Prepare every argument before the first change, so encoding errors cannot cause a partial batch.
        let requests = try samples.enumerated().map { try RAMRegistration.arguments(path: $0.element.id, index: target + $0.offset) }
        var completed = 0
        do {
            for (offset, sample) in samples.enumerated() {
                let index = target + offset
                let latest = try await readRAM()
                guard latest[index].sample == nil else { throw RAMRegistrationError.occupied }
                _ = try await session.request(.loadSample, arguments: requests[offset])
                var verified = false
                for _ in 0..<12 {
                    try await Task.sleep(for: .milliseconds(250))
                    let actual = try await readRAM()
                    if actual[index].sample?.id == sample.id { verified = true; break }
                }
                guard verified else { throw RAMRegistrationError.unverified }
                completed += 1
                progress(completed, samples.count)
            }
        } catch {
            // A timeout is ambiguous: reread instead of retrying a write or claiming rollback.
            do { _ = try await readRAM() } catch { cachedSlots = [] }
            throw RAMRegistrationError.partial(completed, error.localizedDescription)
        }
        return snapshot()
    }
    func recoverRAMState() async {
        do { _ = try await readRAM() } catch { cachedSlots = [] }
    }
    func replaceSlots(_ slots: [RAMSlot]) async throws { throw DeviceReadError.readOnly }
    func close() { session.close() }
}

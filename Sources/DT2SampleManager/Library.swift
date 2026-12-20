import Foundation

enum DeviceModel: String, CaseIterable, Identifiable, Codable, Sendable {
    case dt2 = "Digitakt II", og = "Digitakt OG"
    var id: String { rawValue }
    var slotCount: Int { self == .dt2 ? 1016 : 127 }
    func label(_ slot: RAMSlot) -> String { self == .dt2 ? slot.label : String(format: "%03d", slot.id + 1) }
}
struct Sample: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let name: String
    let folder: String
    let seconds: Double
    let bytes: Int
}
struct DriveFolder: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    var children: [DriveFolder]?
}
struct RAMSlot: Identifiable, Equatable, Codable, Sendable {
    let id: Int
    var sample: Sample?
    var bank: String { String(UnicodeScalar(65 + id / 127)!) }
    var label: String { String(format: "%@%03d", bank, id % 127 + 1) }
}
struct LibrarySnapshot: Sendable {
    var folders: [DriveFolder]
    var samples: [Sample]
    var slots: [RAMSlot]
}
// Match the resolved +Drive path and byte count, never just the filename.
// The device resolves RAM references to paths using its hash/size lookup.
struct RAMUsageIndex: Equatable {
    struct Key: Hashable {
        let path: String
        let bytes: Int
        init(_ sample: Sample) { path = sample.id; bytes = sample.bytes }
    }
    private var labelsBySample: [Key: [String]] = [:]
    init(slots: [RAMSlot], model: DeviceModel) {
        for slot in slots.sorted(by: { $0.id < $1.id }) {
            guard let sample = slot.sample else { continue }
            labelsBySample[Key(sample), default: []].append(model.label(slot))
        }
    }
    func labels(for sample: Sample) -> [String] { labelsBySample[Key(sample)] ?? [] }
}
enum DriveRAMFilter: String, CaseIterable, Identifiable {
    case all = "すべて", used = "RAM登録済み", unused = "未登録"
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .all: L10n.text(rawValue, "All")
        case .used: L10n.text(rawValue, "In RAM")
        case .unused: L10n.text(rawValue, "Not in RAM")
        }
    }
}
enum DriveRAMSort: String, CaseIterable, Identifiable {
    case original = "元の順序", usedFirst = "RAM登録済み優先", slot = "RAM番地順"
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .original: L10n.text(rawValue, "Original Order")
        case .usedFirst: L10n.text(rawValue, "In RAM First")
        case .slot: L10n.text(rawValue, "RAM Slot Order")
        }
    }
}
extension RAMUsageIndex {
    func displayedSamples(_ samples: [Sample], filter: DriveRAMFilter, sort: DriveRAMSort) -> [Sample] {
        let rows = samples.enumerated().compactMap { offset, sample -> (offset: Int, sample: Sample, first: String?)? in
            let first = labels(for: sample).first
            if filter == .used && first == nil || filter == .unused && first != nil { return nil }
            return (offset, sample, first)
        }
        guard sort != .original else { return rows.map(\.sample) }
        return rows.sorted { a, b in
            switch (a.first, b.first) {
            case (.some(let x), .some(let y)):
                if sort == .slot && x != y { return x < y }
            case (.some, .none): return true
            case (.none, .some): return false
            case (.none, .none): break
            }
            return a.offset < b.offset
        }.map(\.sample)
    }
    static func selectedBytes(in slots: [RAMSlot], selection: Set<Int>) -> Int {
        // Match the existing RAM free-space estimate: repeated references are counted once.
        let unique = Set(slots.compactMap { slot in
            selection.contains(slot.id) ? slot.sample.map(Key.init) : nil
        })
        return unique.reduce(0) { $0 + $1.bytes }
    }
}
enum LibraryError: LocalizedError {
    case outOfSpace, invalidDrop, hardwareNotImplemented
    var errorDescription: String? {
        switch self {
        case .outOfSpace: L10n.text("末尾の空きが足りません。開始スロットを変えてください。", "Not enough empty slots at the end. Choose a different starting slot.")
        case .invalidDrop: L10n.text("この項目はドロップできません。", "This item cannot be dropped here.")
        case .hardwareNotImplemented: L10n.text("実機のSysEx通信はまだ実装されていません。", "Hardware SysEx communication is not implemented.")
        }
    }
}
// Move samples into a free run without shifting or overwriting unrelated slots.
enum SlotOperations {
    static func assign(_ samples: [Sample], at target: Int, in slots: [RAMSlot]) throws -> [RAMSlot] {
        guard !samples.isEmpty, slots.indices.contains(target) else { throw LibraryError.invalidDrop }
        guard target + samples.count <= slots.count else { throw LibraryError.outOfSpace }
        var result = slots
        for (offset, sample) in samples.enumerated() { result[target + offset].sample = sample }
        return result
    }
    static func move(_ ids: [Int], to target: Int, in slots: [RAMSlot], end: Int? = nil) throws -> [RAMSlot] {
        let indices = Array(Set(ids)).sorted()
        guard !indices.isEmpty, slots.indices.contains(target), indices.allSatisfy({ slots.indices.contains($0) && slots[$0].sample != nil }) else { throw LibraryError.invalidDrop }
        if indices.contains(target) { return slots }
        let selected = indices.map { slots[$0].sample }
        var result = slots
        for index in indices { result[index].sample = nil }
        if let end {
            // Cross-bank moves can use separate gaps while keeping the original order.
            let destinations = (target..<min(end, result.count)).lazy
                .filter { result[$0].sample == nil }.prefix(selected.count)
            let available = Array(destinations)
            guard available.count == selected.count else { throw LibraryError.outOfSpace }
            for (index, sample) in zip(available, selected) { result[index].sample = sample }
            return result
        }
        // Skip occupied slots and gaps too small for the whole selection.
        // Plan the full move before returning, so failure cannot clear the source.
        var start = target
        while start + selected.count <= result.count {
            if let occupied = (start..<(start + selected.count)).first(where: { result[$0].sample != nil }) {
                start = occupied + 1
            } else {
                for (offset, sample) in selected.enumerated() { result[start + offset].sample = sample }
                return result
            }
        }
        throw LibraryError.outOfSpace
    }
}

// UI talks only to this boundary. Hardware implementation will resolve sample IDs on +Drive.
@MainActor protocol SampleDevice: AnyObject {
    var status: String { get }
    var model: DeviceModel { get }
    func refresh() async throws -> LibrarySnapshot
    func replaceSlots(_ slots: [RAMSlot]) async throws
}
@MainActor final class MockSampleDevice: SampleDevice {
    let status = L10n.text("MOCK · デモ接続", "MOCK · Demo connected")
    let model: DeviceModel
    private var snapshot: LibrarySnapshot
    init(model: DeviceModel = .dt2) {
        self.model = model
        let specs = [("Kicks", "SP1200_Kick", 12), ("Snares", "DMX_Snare", 9), ("Hi Hats", "909_Hat", 8), ("Weird Synths", "Analog_Texture", 7)]
        var samples: [Sample] = []
        for (folder, prefix, count) in specs {
            for n in 1...count {
                samples.append(Sample(id: "\(folder)/\(n)", name: String(format: "%@_%02d.wav", prefix, n), folder: "Samples From Mars/\(folder)", seconds: Double(n) * 0.13 + 0.2, bytes: 24000 + n * 8300))
            }
        }
        var slots = (0..<model.slotCount).map { RAMSlot(id: $0, sample: nil) }
        slots[0].sample = samples[0]; slots[1].sample = samples[6]; slots[3].sample = samples[12]
        if model == .dt2 { slots[127].sample = samples[29] }
        snapshot = LibrarySnapshot(folders: [DriveFolder(id: "Samples From Mars", name: "Samples From Mars", children: specs.map { DriveFolder(id: "Samples From Mars/\($0.0)", name: $0.0) })], samples: samples, slots: slots)
    }
    func refresh() async throws -> LibrarySnapshot { snapshot }
    func replaceSlots(_ slots: [RAMSlot]) async throws { snapshot.slots = slots }
}

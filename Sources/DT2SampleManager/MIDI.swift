import Foundation
import CoreMIDI

struct MIDIEndpoint: Identifiable, Sendable {
    let id: MIDIUniqueID
    let name: String
    let reference: MIDIEndpointRef
}
// Transport and device protocol are independent: the future codec handles request IDs,
// 7-bit packing, checksums, chunking and replies without involving any SwiftUI types.
@MainActor protocol SysExTransport: AnyObject {
    func send(_ message: Data, to destination: MIDIEndpointRef) async throws
    func incomingMessages() -> AsyncStream<Data>
}
protocol DigitaktCodec: Sendable {
    func directoryRequest(path: String, requestID: UInt16) throws -> Data
    func projectRequest(requestID: UInt16) throws -> Data
    func decode(_ message: Data) throws -> LibrarySnapshot?
}

// Real CoreMIDI endpoint discovery; intentionally never sends bytes to hardware in this MVP.
@MainActor final class CoreMIDIDiscovery {
    private var client: MIDIClientRef = 0
    private(set) var sources: [MIDIEndpoint] = []
    private(set) var destinations: [MIDIEndpoint] = []
    func start() throws {
        guard client == 0 else { refresh(); return }
        let status = MIDIClientCreateWithBlock("Digitakt Sample Manager" as CFString, &client) { @Sendable [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        refresh()
    }
    func stop() { if client != 0 { MIDIClientDispose(client); client = 0 }; sources = []; destinations = [] }
    func refresh() {
        sources = (0..<MIDIGetNumberOfSources()).map { endpoint(MIDIGetSource($0)) }
        destinations = (0..<MIDIGetNumberOfDestinations()).map { endpoint(MIDIGetDestination($0)) }
    }
    private func endpoint(_ ref: MIDIEndpointRef) -> MIDIEndpoint {
        var name: Unmanaged<CFString>?
        var uniqueID: MIDIUniqueID = 0
        MIDIObjectGetStringProperty(ref, kMIDIPropertyDisplayName, &name)
        MIDIObjectGetIntegerProperty(ref, kMIDIPropertyUniqueID, &uniqueID)
        return MIDIEndpoint(id: uniqueID, name: name?.takeRetainedValue() as String? ?? "MIDI endpoint", reference: ref)
    }
}
@MainActor final class DigitaktDevice: SampleDevice {
    let model: DeviceModel
    var status: String { L10n.text("未接続 · SysEx未実装", "Disconnected · SysEx unavailable") }
    let transport: any SysExTransport
    let codec: any DigitaktCodec
    init(model: DeviceModel, transport: any SysExTransport, codec: any DigitaktCodec) { self.model = model; self.transport = transport; self.codec = codec }
    func refresh() async throws -> LibrarySnapshot { throw LibraryError.hardwareNotImplemented }
    func replaceSlots(_ slots: [RAMSlot]) async throws { throw LibraryError.hardwareNotImplemented }
}

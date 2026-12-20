import XCTest
@testable import DT2SampleManager
final class ReadTests: XCTestCase {
    func testWireRoundtripAllByteValuesAndShortGroups() throws {
        let input = (0...255).map(UInt8.init)
        for count in [1, 5, 7, 8, 127, 256] {
            let payload = Array(input.prefix(count))
            let wire = ElektronWire.encode(payload)
            XCTAssertTrue(wire.dropFirst(6).dropLast().allSatisfy { $0 < 128 })
            XCTAssertEqual(try ElektronWire.decode(wire), payload)
        }
        XCTAssertThrowsError(try ElektronWire.decode(ElektronWire.header + [0, 0xf7]))
    }
    func testPacketBoundariesAndRealtime() {
        var framer = SysExFramer()
        XCTAssertTrue(framer.feed([0x90, 60, 100, 0xf0, 0, 0xf8]).isEmpty)
        XCTAssertEqual(framer.feed([0x20, 0xfa, 0x3c, 0xf7]), [[0xf0, 0, 0x20, 0x3c, 0xf7]])
        XCTAssertEqual(framer.feed([0xf0, 1, 0xf0, 2, 0xf7]), [[0xf0, 2, 0xf7]])
    }
    func testDirectoryNamesAndSizes() throws {
        let response: [UInt8] = [0,1,0,1,0x90] + [0,0,0,0,0,0,0,0,0,0x44] + Array("KICK".utf8) + [0]
            + [0,0,0,3,0,0,4,0,0,0x46] + Array("Kick01".utf8) + [0]
        let entries = try ElektronReadParser.directory(response)
        XCTAssertEqual(entries.map(\.name), ["KICK", "Kick01"])
        XCTAssertTrue(entries[0].isFolder)
        XCTAssertEqual(entries[1].size, 1024)
        XCTAssertThrowsError(try ElektronReadParser.directory(Array(response.dropLast())))
    }
    func testDT2RAMReservedAddressesAndTruncation() throws {
        var bytes: [UInt8] = [0,0,0,0,0x97,0,0,3,255]
        for address in 1...1023 {
            bytes += [0,0,0,0, 0,0,0,0, UInt8(address >> 8), UInt8(address & 255),0]
        }
        let entries = try ElektronReadParser.ram(bytes, model: .dt2)
        XCTAssertEqual(entries.count, 1016)
        XCTAssertEqual(entries.map(\.index), Array(0..<1016))
        XCTAssertTrue(entries.allSatisfy { $0.size == 0 })
        XCTAssertThrowsError(try ElektronReadParser.ram(Array(bytes.dropLast()), model: .dt2))
        XCTAssertThrowsError(try ElektronReadParser.ram(bytes, model: .og))
    }
    @MainActor func testHardwareMutationBlockedWithoutMIDIConnection() async {
        let device = USBDigitaktDevice(model: .dt2)
        let store = LibraryStore(device: device)
        store.drop(DragSelection(origin: .ram, sampleIDs: [], slotIDs: [0]), at: 1)
        XCTAssertNotNil(store.error)
        XCTAssertTrue(store.snapshot.slots.isEmpty)
        do { try await device.replaceSlots([]); XCTFail("Read-only device accepted a write") }
        catch { XCTAssertEqual(error.localizedDescription, DeviceReadError.readOnly.localizedDescription) }
    }
}

import XCTest
@testable import DT2SampleManager
final class RegistrationTests: XCTestCase {
    func testAllSlotAddressesSkipReservedNumbers() throws {
        let addresses = try (0..<1016).map { try RAMRegistration.address(for: $0) }
        XCTAssertEqual(Set(addresses).count, 1016)
        XCTAssertEqual(addresses[0], 1)
        XCTAssertEqual(addresses[126], 127)
        XCTAssertEqual(addresses[127], 129)
        XCTAssertEqual(addresses[1015], 1023)
        XCTAssertFalse(addresses.contains { $0 % 128 == 0 })
        XCTAssertThrowsError(try RAMRegistration.address(for: 1016))
    }
    func testLoadRequestDoesNotAssignATrack() throws {
        let bytes = try RAMRegistration.arguments(path: "/KICK/Test", index: 127)
        XCTAssertEqual(bytes, [0] + Array("/KICK/Test".utf8) + [0,255,0,129,1])
        XCTAssertThrowsError(try RAMRegistration.arguments(path: "bad", index: 0))
        XCTAssertThrowsError(try RAMRegistration.arguments(path: "/KICK/Test\0other", index: 0))
    }
    func testBatchRejectsOccupiedDestinationAndOverflow() throws {
        let sample = Sample(id: "/KICK/Test", name: "Test", folder: "/KICK", seconds: 0, bytes: 100)
        var slots = (0..<1016).map { RAMSlot(id: $0, sample: nil) }
        XCTAssertNoThrow(try RAMRegistration.validate([sample, sample], at: 126, slots: slots))
        slots[127].sample = sample
        XCTAssertThrowsError(try RAMRegistration.validate([sample, sample], at: 126, slots: slots))
        XCTAssertThrowsError(try RAMRegistration.validate([sample, sample], at: 1015, slots: slots))
        XCTAssertThrowsError(try RAMRegistration.validate([], at: 0, slots: slots))
    }
}

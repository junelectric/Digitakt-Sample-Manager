import XCTest
import AppKit
@testable import DT2SampleManager
final class SlotTests: XCTestCase {
    func sample(_ id: String) -> Sample { Sample(id: id, name: id, folder: "", seconds: 1, bytes: 1) }
    func slots(_ names: [String?]) -> [RAMSlot] { names.enumerated().map { RAMSlot(id: $0.offset, sample: $0.element.map(sample)) } }
    func testMultiAssignmentPreservesOtherSlots() throws {
        let result = try SlotOperations.assign([sample("A"), sample("B")], at: 1, in: slots(["X", nil, "Y", "Z"]))
        XCTAssertEqual(result.map { $0.sample?.id }, ["X", "A", "B", "Z"])
        XCTAssertEqual(result.map(\.id), [0, 1, 2, 3])
    }
    func testOverflowIsRejected() {
        XCTAssertThrowsError(try SlotOperations.assign([sample("A"), sample("B")], at: 2, in: slots([nil, nil, nil])))
    }
    func testMultipleMoveIntoEmptyAreaKeepsOtherAddresses() throws {
        let result = try SlotOperations.move([2, 0], to: 4, in: slots(["A", "X", "B", nil, nil, nil, "Z"]))
        XCTAssertEqual(result.map { $0.sample?.id }, [nil, "X", nil, nil, "A", "B", "Z"])
        XCTAssertEqual(result.map(\.id), Array(0..<7))
    }
    func testOccupiedTargetAppendsAfterExistingGroup() throws {
        let result = try SlotOperations.move([0, 1], to: 3, in: slots(["A", "B", nil, "X", "Y", nil, nil]))
        XCTAssertEqual(result.map { $0.sample?.id }, [nil, nil, nil, "X", "Y", "A", "B"])
    }
    func testShortGapDoesNotOverwriteNextSample() throws {
        let result = try SlotOperations.move([0, 1], to: 3, in: slots(["A", "B", nil, nil, "X", nil, nil]))
        XCTAssertEqual(result.map { $0.sample?.id }, [nil, nil, nil, nil, "X", "A", "B"])
    }
    func testMoveOverflowLeavesOriginalUntouched() throws {
        let original = slots(["A", "B", nil, "X", nil])
        XCTAssertThrowsError(try SlotOperations.move([0, 1], to: 3, in: original))
        XCTAssertEqual(original.map { $0.sample?.id }, ["A", "B", nil, "X", nil])
    }
    func testUpwardMoveAndOverlappingSource() throws {
        let result = try SlotOperations.move([3, 4], to: 2, in: slots(["X", nil, nil, "A", "B", nil]))
        XCTAssertEqual(result.map { $0.sample?.id }, ["X", nil, "A", "B", nil, nil])
    }
    func testSelfDropAndInvalidDrop() throws {
        let original = slots(["A", nil, "B"])
        XCTAssertEqual(try SlotOperations.move([0], to: 0, in: original), original)
        XCTAssertThrowsError(try SlotOperations.move([1], to: 0, in: original))
        XCTAssertThrowsError(try SlotOperations.move([-1], to: 0, in: original))
    }
    @MainActor func testOGModel() async throws {
        let device = MockSampleDevice(model: .og)
        let snapshot = try await device.refresh()
        XCTAssertEqual(snapshot.slots.count, 127)
        XCTAssertEqual(device.model.label(snapshot.slots[126]), "127")
        let result = try SlotOperations.move([0], to: 3, in: snapshot.slots)
        XCTAssertEqual(result.count, 127)
        XCTAssertEqual(result[4].sample, snapshot.slots[0].sample)
        XCTAssertNil(result[0].sample)
    }
    func testBankLabels() {
        XCTAssertEqual(RAMSlot(id: 0).label, "A001")
        XCTAssertEqual(RAMSlot(id: 126).label, "A127")
        XCTAssertEqual(RAMSlot(id: 127).label, "B001")
        XCTAssertEqual(RAMSlot(id: 1015).label, "H127")
    }
    @MainActor func testRefreshPreservesEdits() async throws {
        let device = MockSampleDevice()
        let initial = try await device.refresh()
        let updated = try SlotOperations.assign([initial.samples[4]], at: 5, in: initial.slots)
        try await device.replaceSlots(updated)
        let refreshed = try await device.refresh()
        XCTAssertEqual(refreshed.slots, updated)
    }
    @MainActor func testNativeMultiRowDragToBankB() async throws {
        let store = LibraryStore()
        await store.refresh()
        let source = SampleTable.Coordinator(store: store, pane: .drive)
        let table = NSTableView()
        source.update(table)
        let rows = [1, 2, 3]
        let data = try rows.map { row in
            let item = try XCTUnwrap(source.tableView(table, pasteboardWriterForRow: row) as? NSPasteboardItem)
            return try XCTUnwrap(item.data(forType: SampleTable.Coordinator.pasteboardType))
        }
        let payload = try XCTUnwrap(DragSelection.decodeItems(data))
        store.selectedBank = 1
        let target = try XCTUnwrap(store.slots.first).id
        store.drop(payload, at: target)
        for _ in 0..<100 where store.busy { await Task.yield() }
        XCTAssertFalse(store.busy)
        XCTAssertEqual(target, 127)
        XCTAssertEqual(Array(store.snapshot.slots[127...129]).compactMap { $0.sample?.id }, rows.map { source.samples[$0].id })
    }
    func testMalformedDragDoesNotPartiallyDecode() throws {
        let valid = try JSONEncoder().encode(DragSelection(origin: .drive, sampleIDs: ["one"], slotIDs: []))
        XCTAssertNil(DragSelection.decodeItems([valid, Data([0xff])]))
        XCTAssertNil(DragSelection.decodeItems([]))
    }

    @MainActor func testMultipleWordSearchAcrossNameAndFolder() async {
        let store = LibraryStore()
        await store.refresh()
        store.search = "07   kicks"
        XCTAssertEqual(store.samples.map(\.name), ["SP1200_Kick_07.wav"])
        store.search = "KICK　A002"
        XCTAssertEqual(store.slots.map(\.id), [1])
        store.search = "snare vinyl"
        XCTAssertTrue(store.samples.isEmpty)
        store.search = "　 "
        XCTAssertEqual(store.samples.count, 12)
    }

}

final class RAMUsageIndexTests: XCTestCase {
    func testAllBanksAndExactIdentity() {
        let sample = Sample(id: "/A/kick", name: "kick", folder: "/A", seconds: 0, bytes: 100)
        let other = Sample(id: "/B/kick", name: "kick", folder: "/B", seconds: 0, bytes: 100)
        let changed = Sample(id: sample.id, name: sample.name, folder: sample.folder, seconds: 0, bytes: 200)
        let index = RAMUsageIndex(slots: [RAMSlot(id: 1015, sample: sample), RAMSlot(id: 127, sample: sample), RAMSlot(id: 0, sample: sample), RAMSlot(id: 1, sample: nil)], model: .dt2)
        XCTAssertEqual(index.labels(for: sample), ["A001", "B001", "H127"])
        XCTAssertTrue(index.labels(for: other).isEmpty)
        XCTAssertTrue(index.labels(for: changed).isEmpty)
        XCTAssertEqual(RAMUsageIndex(slots: [RAMSlot(id: 2, sample: sample)], model: .og).labels(for: sample), ["003"])
        XCTAssertTrue(RAMUsageIndex(slots: [], model: .dt2).labels(for: sample).isEmpty)
        XCTAssertNotEqual(index, RAMUsageIndex(slots: [RAMSlot(id: 2, sample: sample)], model: .dt2))
    }
}

final class RAMListPresentationTests: XCTestCase {
    func testFilterSortAndSelectedSize() {
        let a = Sample(id: "/A/kick", name: "kick", folder: "/A", seconds: 0, bytes: 100)
        let b = Sample(id: "/B/kick", name: "kick", folder: "/B", seconds: 0, bytes: 200)
        let c = Sample(id: "/C/kick", name: "kick", folder: "/C", seconds: 0, bytes: 100)
        let slots = [RAMSlot(id: 127, sample: a), RAMSlot(id: 3, sample: b), RAMSlot(id: 128, sample: a), RAMSlot(id: 4, sample: nil)]
        let index = RAMUsageIndex(slots: slots, model: .dt2)
        let input = [c, a, b]
        XCTAssertEqual(index.displayedSamples(input, filter: .used, sort: .original), [a, b])
        XCTAssertEqual(index.displayedSamples(input, filter: .unused, sort: .slot), [c])
        XCTAssertEqual(index.displayedSamples(input, filter: .all, sort: .usedFirst), [a, b, c])
        XCTAssertEqual(index.displayedSamples(input, filter: .all, sort: .slot), [b, a, c])
        XCTAssertEqual(index.displayedSamples(input, filter: .all, sort: .original), input)
        XCTAssertEqual(RAMUsageIndex.selectedBytes(in: slots, selection: [127, 128, 3, 4]), 300)
        XCTAssertEqual(RAMUsageIndex.selectedBytes(in: slots, selection: [4]), 0)
    }
}

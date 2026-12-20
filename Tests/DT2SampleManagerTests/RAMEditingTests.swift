import XCTest
@testable import DT2SampleManager

final class RAMEditingTests: XCTestCase {
    func sample(_ name: String) -> Sample { Sample(id: "/KICK/" + name, name: name, folder: "/KICK", seconds: 0, bytes: 128) }
    func slots(_ model: DeviceModel = .dt2) -> [RAMSlot] { (0..<model.slotCount).map { RAMSlot(id: $0, sample: nil) } }
    func testMovePastOccupiedDestinationLoadsBeforeClearingSources() throws {
        var before = slots(); before[0].sample = sample("One"); before[2].sample = sample("Two"); before[5].sample = sample("Keep")
        let plan = try RAMEditPlan.move([2, 0], to: 5, slots: before, model: .dt2)
        XCTAssertEqual(plan.steps.map(\.index), [6, 7, 0, 2])
        XCTAssertEqual(plan.after[5], before[5])
        XCTAssertEqual(plan.after[6].sample, before[0].sample)
        XCTAssertEqual(plan.after[7].sample, before[2].sample)
        XCTAssertNil(plan.after[0].sample)
    }
    func testOverlappingSelectionKeepsACopyThroughEveryStep() throws {
        var before = slots(); before[5].sample = sample("One"); before[7].sample = sample("Two")
        let plan = try RAMEditPlan.move([5, 7], to: 4, slots: before, model: .dt2)
        var state = before
        let paths = Set(before.compactMap { $0.sample?.id })
        for step in plan.steps {
            state[step.index].sample = step.sample
            XCTAssertTrue(paths.isSubset(of: Set(state.compactMap { $0.sample?.id })))
        }
        XCTAssertTrue(RAMEditPlan.sameContents(state, plan.after))
        XCTAssertEqual(state[4].sample, before[5].sample)
        XCTAssertEqual(state[5].sample, before[7].sample)
    }
    func testDuplicateSamplesSelfDropAndNoSpace() throws {
        var before = slots(.og); before[0].sample = sample("One"); before[1].sample = sample("One")
        let plan = try RAMEditPlan.move([0, 1], to: 2, slots: before, model: .og)
        XCTAssertEqual(plan.after.compactMap(\.sample).count, 2)
        XCTAssertTrue(try RAMEditPlan.move([0, 1], to: 1, slots: before, model: .og).steps.isEmpty)
        XCTAssertThrowsError(try RAMEditPlan.move([0, 1], to: 126, slots: before, model: .og))
    }
    func testDeleteOnlySelectedSlotsAndFullWidthAddresses() throws {
        var before = slots(); before[0].sample = sample("Keep"); before[254].sample = sample("Remove"); before[1015].sample = sample("RemoveToo")
        let plan = try RAMEditPlan.remove([254, 1015], slots: before, model: .dt2)
        XCTAssertEqual(plan.steps.map(\.index), [254, 1015])
        XCTAssertTrue(plan.steps.allSatisfy { $0.sample == nil })
        XCTAssertEqual(plan.after[0], before[0])
        XCTAssertEqual(try RAMEditPlan.clearArguments(index: 254), [0, 0, 1, 1, 1])
        XCTAssertEqual(try RAMEditPlan.clearArguments(index: 1015), [0, 0, 1, 3, 255])
        XCTAssertThrowsError(try RAMEditPlan.remove([1016], slots: before, model: .dt2))
    }
    @MainActor func testExecutorStopsBeforeSourceRemovalWhenLoadTimesOut() async throws {
        var before = slots(.og); before[0].sample = sample("One")
        let plan = try RAMEditPlan.move([0], to: 4, slots: before, model: .og)
        let transport = FakeRAM(before); transport.ignoreWrites = true
        do { try await RAMEditExecutor.apply(plan, transport: transport, pollDelay: .zero) { _, _ in }; XCTFail("Must fail") }
        catch { }
        XCTAssertEqual(transport.writes.map(\.index), [4])
        XCTAssertEqual(transport.state, before)
    }
    @MainActor func testExecutorRejectsStaleUIWithoutWriting() async throws {
        var before = slots(.og); before[0].sample = sample("One")
        let plan = try RAMEditPlan.remove([0], slots: before, model: .og)
        let transport = FakeRAM(before); transport.state[0].sample = sample("Other")
        do { try await RAMEditExecutor.apply(plan, transport: transport, pollDelay: .zero) { _, _ in }; XCTFail("Must fail") }
        catch { }
        XCTAssertTrue(transport.writes.isEmpty)
    }
    @MainActor func testExecutorChecksUnrelatedSlotsAfterEachWrite() async throws {
        var before = slots(.og); before[0].sample = sample("One")
        let plan = try RAMEditPlan.move([0], to: 4, slots: before, model: .og)
        let transport = FakeRAM(before); transport.unrelatedChange = sample("Other")
        do { try await RAMEditExecutor.apply(plan, transport: transport, pollDelay: .zero) { _, _ in }; XCTFail("Must fail") }
        catch { }
        XCTAssertEqual(transport.writes.count, 1)
        XCTAssertEqual(transport.state[0], before[0])
    }
    @MainActor func testExecutorVerifiesWholeBatchAndDoesNotRetryAmbiguousWrite() async throws {
        var before = slots(); before[0].sample = sample("One"); before[1].sample = sample("Two")
        let plan = try RAMEditPlan.move([0, 1], to: 254, slots: before, model: .dt2)
        let transport = FakeRAM(before)
        var progress: [Int] = []
        try await RAMEditExecutor.apply(plan, transport: transport, pollDelay: .zero) { done, _ in progress.append(done) }
        XCTAssertEqual(transport.state, plan.after)
        XCTAssertEqual(progress, [1, 2, 3, 4])
        XCTAssertEqual(transport.readCount, 5, "One preflight plus one verified read per write")
        let failing = FakeRAM(before); failing.throwAfterWrite = true
        do { try await RAMEditExecutor.apply(plan, transport: failing, pollDelay: .zero) { _, _ in }; XCTFail("Must fail") }
        catch { }
        XCTAssertEqual(failing.writes.count, 1)
        XCTAssertEqual(failing.state[0], before[0])
        XCTAssertEqual(failing.state[254].sample, before[0].sample)
    }
}

@MainActor private final class FakeRAM: RAMEditTransport {
    var state: [RAMSlot]
    var writes: [RAMEditPlan.Step] = []
    var ignoreWrites = false
    var throwAfterWrite = false
    var unrelatedChange: Sample?
    var readCount = 0
    init(_ state: [RAMSlot]) { self.state = state }
    func readRAM() async throws -> [RAMSlot] { readCount += 1; return state }
    func writeRAMStep(_ step: RAMEditPlan.Step) async throws {
        writes.append(step)
        if !ignoreWrites { state[step.index].sample = step.sample }
        if let unrelatedChange { state[10].sample = unrelatedChange }
        if throwAfterWrite { throw DeviceReadError.timeout }
    }
}

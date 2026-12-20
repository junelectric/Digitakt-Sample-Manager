import Foundation

enum RAMEditError: LocalizedError {
    case changed, unverified, cannotPlan, interrupted(Int, String)
    var errorDescription: String? {
        switch self {
        case .changed: L10n.text("実機のRAMが画面の内容から変わりました。最新の一覧でやり直してください。", "Device RAM has changed since the last read. Refresh and try again.")
        case .unverified: L10n.text("実機での変更完了を確認できませんでした。Refreshで状態を確認してください。", "Could not verify the device change. Use Refresh to check its state.")
        case .cannotPlan: L10n.text("この配置への移動には空きスロットが必要です。移動先を変えてください。", "This move requires empty slots. Choose a different destination.")
        case .interrupted(let count, let reason): L10n.text("\(count)回の変更を確認したところで停止しました。移動途中の場合は同じサンプルが元と先の両方に残ることがあります。\n\(reason)", "Stopped after verifying \(count) change(s). If a move was interrupted, the same sample may remain in both the source and destination.\n\(reason)")
        }
    }
}

struct RAMEditPlan: Codable {
    struct Step: Codable {
        let index: Int
        let sample: Sample?
    }
    let model: DeviceModel
    let before: [RAMSlot]
    let after: [RAMSlot]
    let steps: [Step]

    static func sameContents(_ lhs: [RAMSlot], _ rhs: [RAMSlot]) -> Bool {
        lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.id == $1.id && $0.sample?.id == $1.sample?.id }
    }
    static func move(_ ids: [Int], to target: Int, slots: [RAMSlot], model: DeviceModel, end: Int? = nil) throws -> Self {
        try build(before: slots, after: SlotOperations.move(ids, to: target, in: slots, end: end), model: model, allowRemoval: false)
    }
    static func remove(_ ids: Set<Int>, slots: [RAMSlot], model: DeviceModel) throws -> Self {
        guard !ids.isEmpty, ids.allSatisfy({ slots.indices.contains($0) }) else { throw LibraryError.invalidDrop }
        var after = slots
        for id in ids { after[id].sample = nil }
        return try build(before: slots, after: after, model: model, allowRemoval: true)
    }
    private static func build(before: [RAMSlot], after: [RAMSlot], model: DeviceModel, allowRemoval: Bool) throws -> Self {
        guard before.count == model.slotCount, before.enumerated().allSatisfy({ $0.offset == $0.element.id }) else { throw LibraryError.invalidDrop }
        var current = before
        var steps: [Step] = []
        while !sameContents(current, after) {
            var advanced = false
            // Fill free destinations first, keeping the source until a copy is verified.
            for index in current.indices where current[index].sample == nil && after[index].sample != nil {
                let sample = after[index].sample!
                _ = try RAMRegistration.arguments(path: sample.id, index: index)
                steps.append(Step(index: index, sample: sample))
                current[index].sample = sample
                advanced = true
            }
            for index in current.indices where current[index].sample?.id != after[index].sample?.id {
                guard let sample = current[index].sample else { continue }
                let hasDestinationCopy = current.indices.contains { other in
                    other != index && current[other].sample?.id == sample.id && after[other].sample?.id == sample.id
                }
                guard allowRemoval || hasDestinationCopy else { continue }
                steps.append(Step(index: index, sample: nil))
                current[index].sample = nil
                advanced = true
            }
            guard advanced else { throw RAMEditError.cannotPlan }
        }
        return Self(model: model, before: before, after: after, steps: steps)
    }
    static func clearArguments(index: Int) throws -> [UInt8] {
        let address = try RAMRegistration.address(for: index)
        // Single-slot unload: fixed prefix followed by a big-endian slot address.
        return [0, 0, 1, UInt8(address >> 8), UInt8(address & 255)]
    }
    func saveRecoveryCopy() throws {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Digitakt Sample Manager/RAM Backups", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString).json")
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: file, options: .atomic)
    }
}

@MainActor protocol RAMEditTransport: AnyObject {
    func readRAM() async throws -> [RAMSlot]
    func writeRAMStep(_ step: RAMEditPlan.Step) async throws
}

@MainActor enum RAMEditExecutor {
    static func apply(_ plan: RAMEditPlan, transport: any RAMEditTransport,
                      pollDelay: Duration = .milliseconds(250), progress: (Int, Int) -> Void) async throws {
        var expected = plan.before
        guard RAMEditPlan.sameContents(try await transport.readRAM(), expected) else { throw RAMEditError.changed }
        var completed = 0
        do {
            for step in plan.steps {
                try Task.checkCancellation()
                // The initial read or preceding verified reply is the preflight.
                // No suspension occurs between verification and the next write.
                let previous = expected
                expected[step.index].sample = step.sample
                try await transport.writeRAMStep(step)
                var verified = false
                for attempt in 0..<13 {
                    // The acknowledgment may already mean the RAM is ready.
                    // Only wait when a read still shows the previous state.
                    if attempt > 0 { try await Task.sleep(for: pollDelay) }
                    let actual = try await transport.readRAM()
                    if RAMEditPlan.sameContents(actual, expected) { verified = true; break }
                    guard RAMEditPlan.sameContents(actual, previous) else { throw RAMEditError.changed }
                }
                guard verified else { throw RAMEditError.unverified }
                completed += 1
                progress(completed, plan.steps.count)
            }
        } catch {
            // Never retry an ambiguous write or automatically undo a partial change.
            throw RAMEditError.interrupted(completed, error.localizedDescription)
        }
    }
}

extension USBDigitaktDevice: RAMEditTransport {
    func writeRAMStep(_ step: RAMEditPlan.Step) async throws {
        guard (0..<model.slotCount).contains(step.index) else { throw LibraryError.invalidDrop }
        if let sample = step.sample {
            _ = try await session.request(.loadSample, arguments: RAMRegistration.arguments(path: sample.id, index: step.index))
        } else {
            _ = try await session.request(.clearSample, arguments: RAMEditPlan.clearArguments(index: step.index))
        }
    }
    func editRAM(_ plan: RAMEditPlan, progress: (Int, Int) -> Void) async throws -> LibrarySnapshot {
        guard plan.model == model else { throw DeviceReadError.unsupported }
        guard !plan.steps.isEmpty else { return snapshot() }
        try plan.saveRecoveryCopy()
        do {
            try await RAMEditExecutor.apply(plan, transport: self, progress: progress)
        } catch {
            await recoverRAMState()
            throw error
        }
        return snapshot()
    }
}

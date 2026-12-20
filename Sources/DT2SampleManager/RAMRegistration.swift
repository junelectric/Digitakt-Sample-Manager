import Foundation

enum RAMRegistrationError: LocalizedError {
    case occupied, unverified, partial(Int, String)
    var errorDescription: String? {
        switch self {
        case .occupied: L10n.text("登録先にサンプルがあります。空きスロットへドロップしてください。", "The destination contains a sample. Drop onto an empty slot.")
        case .unverified: L10n.text("実機での登録完了を確認できませんでした。Refreshで状態を再取得してください。", "Could not verify that registration completed on the device. Use Refresh to reload its state.")
        case .partial(let count, let reason): L10n.text("\(count)件の登録を確認したところで処理が止まりました。画面は再取得した実機の状態です。未取得の場合はRefreshしてください。\n\(reason)", "Stopped after verifying \(count) registration(s). The display reflects the reloaded device state. If it could not be retrieved, use Refresh.\n\(reason)")
        }
    }
}
enum RAMRegistration {
    static func address(for index: Int) throws -> UInt16 {
        guard (0..<1016).contains(index) else { throw LibraryError.invalidDrop }
        return UInt16((index / 127) * 128 + index % 127 + 1)
    }
    static func arguments(path: String, index: Int) throws -> [UInt8] {
        let address = try address(for: index)
        guard path.hasPrefix("/"), !path.utf8.contains(0), let bytes = path.data(using: .windowsCP1252), bytes.count <= 1000 else { throw DeviceReadError.unsupported }
        // RAM only (track FF), slot address is big-endian, final flag is required by the device.
        return [0] + Array(bytes) + [0, 0xff, UInt8(address >> 8), UInt8(address & 255), 1]
    }
    static func validate(_ samples: [Sample], at target: Int, slots: [RAMSlot]) throws {
        guard !samples.isEmpty, slots.indices.contains(target) else { throw LibraryError.invalidDrop }
        guard target + samples.count <= slots.count else { throw LibraryError.outOfSpace }
        guard slots[target..<target + samples.count].allSatisfy({ $0.sample == nil }) else { throw RAMRegistrationError.occupied }
    }
}

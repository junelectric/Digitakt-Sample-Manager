import Foundation

enum DriveDeletionError: LocalizedError {
    case changed, rejected, unverified
    var errorDescription: String? {
        switch self {
        case .changed: L10n.text("OGのファイル一覧が変わりました。Refreshして選び直してください。", "The OG file list has changed. Refresh and select the files again.")
        case .rejected: L10n.text("OGが削除を受け付けませんでした。", "The OG rejected the deletion.")
        case .unverified: L10n.text("削除後の状態を確認できませんでした。再送せず停止しました。Refreshで確認してください。", "Could not verify the device state after deletion. Stopped without retrying. Use Refresh to check.")
        }
    }
}
@MainActor enum DriveDeletion {
    static func run(folder: String, entries: [DeviceDirectoryEntry],
                    read: () async throws -> [DeviceDirectoryEntry],
                    remove: (String) async throws -> Void,
                    progress: (Int) -> Void) async throws {
        guard !entries.isEmpty, entries.allSatisfy({ !$0.isFolder }), Set(entries.map(\.name)).count == entries.count else { throw DriveDeletionError.changed }
        let paths = try entries.map { try OGSample.destination(folder: folder, name: $0.name) }
        func validate(_ actual: [DeviceDirectoryEntry], _ expected: [DeviceDirectoryEntry]) throws {
            guard expected.allSatisfy({ actual.contains($0) }) else { throw DriveDeletionError.changed }
        }
        try validate(try await read(), entries)
        for (index, entry) in entries.enumerated() {
            try validate(try await read(), [entry])
            try await remove(paths[index])
            guard !(try await read()).contains(where: { $0.name == entry.name }) else { throw DriveDeletionError.unverified }
            progress(index + 1)
        }
    }
}
extension USBDigitaktDevice {
    func deleteDriveSamples(_ samples: [Sample], folder: String, progress: (Int) -> Void) async throws {
        guard model == .og else { throw DeviceReadError.unsupported }
        let entries = try samples.map { sample in
            guard sample.folder == folder, sample.id == (try OGSample.destination(folder: folder, name: sample.name)),
                  let entry = cachedDirectoryEntry(folder: folder, name: sample.name), !entry.isFolder else { throw DriveDeletionError.changed }
            return entry
        }
        try await DriveDeletion.run(folder: folder, entries: entries, read: { try await self.readDirectory(folder) }, remove: { path in
            guard let bytes = path.data(using: .windowsCP1252) else { throw DriveCopyError.path }
            let response = try await self.session.request(.deleteSample, arguments: Array(bytes) + [0])
            guard response.count >= 6, response[5] == 1 else { throw DriveDeletionError.rejected }
        }, progress: progress)
        _ = try await loadFolder(folder, force: true)
    }
}

import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct DragSelection: Codable {
    enum Origin: String, Codable { case drive, ram }
    let origin: Origin
    let sampleIDs: [String]
    let slotIDs: [Int]
    static func decodeItems(_ items: [Data]) -> DragSelection? {
        guard !items.isEmpty else { return nil }
        let parts = items.compactMap { try? JSONDecoder().decode(Self.self, from: $0) }
        guard parts.count == items.count, let first = parts.first,
              parts.allSatisfy({ $0.origin == first.origin }) else { return nil }
        return DragSelection(origin: first.origin, sampleIDs: parts.flatMap(\.sampleIDs), slotIDs: Array(Set(parts.flatMap(\.slotIDs))).sorted())
    }
}
@MainActor final class LibraryStore: ObservableObject {
    static let listFontSizes = [11, 13, 14, 16]
    static let defaultListFontSize = 14
    private static let listFontKey = "sampleListFontSize"
    @Published private(set) var listFontSize: Int = {
        let saved = UserDefaults.standard.integer(forKey: "sampleListFontSize")
        return [11, 13, 14, 16].contains(saved) ? saved : 14
    }()
    func setListFontSize(_ size: Int) {
        guard Self.listFontSizes.contains(size), size != listFontSize else { return }
        listFontSize = size
        UserDefaults.standard.set(size, forKey: Self.listFontKey)
    }
    func stepListFontSize(_ direction: Int) {
        guard let index = Self.listFontSizes.firstIndex(of: listFontSize) else { return }
        setListFontSize(Self.listFontSizes[max(0, min(Self.listFontSizes.count - 1, index + direction))])
    }

    private static let skipMonoConfirmationKey = "skipMonoConversionConfirmation"
    @Published private(set) var confirmMonoConversion = !UserDefaults.standard.bool(forKey: "skipMonoConversionConfirmation")
    func setConfirmMonoConversion(_ confirm: Bool) {
        confirmMonoConversion = confirm
        UserDefaults.standard.set(!confirm, forKey: Self.skipMonoConfirmationKey)
    }

    @Published var snapshot = LibrarySnapshot(folders: [], samples: [], slots: []) {
        didSet { if driveRAMFilter != .all { sampleSelection.formIntersection(Set(samples.map(\.id))) } }
    }
    @Published var driveRAMFilter: DriveRAMFilter = .all {
        didSet { if oldValue != driveRAMFilter { sampleSelection.formIntersection(Set(samples.map(\.id))) } }
    }
    @Published var driveRAMSort: DriveRAMSort = .original
    var ramUsageAvailable: Bool { snapshot.slots.count == model.slotCount }
    func selectRegisteredDriveSamples() {
        guard ramUsageAvailable, !busy else { return }
        let index = RAMUsageIndex(slots: snapshot.slots, model: model)
        sampleSelection = Set(samples.filter { !index.labels(for: $0).isEmpty }.map(\.id))
    }
    var selectedRAMBytes: Int { RAMUsageIndex.selectedBytes(in: slots, selection: slotSelection) }
    var selectedRAMCount: Int { slots.filter { slotSelection.contains($0.id) && $0.sample != nil }.count }
    @Published var folder: String? = "Samples From Mars/Kicks"
    @Published var sampleSelection: Set<String> = []
    @Published var slotSelection: Set<Int> = []
    @Published var search = ""
    @Published var selectedBank = 0 {
        didSet { if selectedBank != oldValue { slotSelection.removeAll() } }
    }
    @Published var showOGDrive = false
    @Published var ogSnapshot = LibrarySnapshot(folders: [], samples: [], slots: [])
    @Published var ogFolder: String? = "/"
    @Published var ogSelection: Set<String> = []
    @Published private(set) var ogDevice: USBDigitaktDevice?
    @Published var copying = false
    private var cancelCopy = false
    var ogSamples: [Sample] { ogSnapshot.samples.filter { $0.folder == ogFolder } }
    var canCopyToOG: Bool { isHardware && model == .dt2 && ogDevice != nil && !busy && ogFolder != nil }
    func requestOGDeletion() {
        guard !busy, showOGDrive, let target = ogDevice, let path = ogFolder else { return }
        let selected = ogSamples.filter { ogSelection.contains($0.id) }
        guard !selected.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = L10n.text("OGの+Driveから\(selected.count)件を削除しますか？", "Delete \(selected.count) sample(s) from the OG +Drive?")
        alert.informativeText = selected.map(\.name).joined(separator: "\n") + L10n.text("\n\n本体の実ファイルを完全に削除します。取り消しはできません。これらを使う保存済みプロジェクトにも影響します。DT2の元ファイルは残ります。", "\n\nThis permanently deletes files from the hardware. It cannot be undone and may affect saved projects that use them. The original DT2 files are preserved.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.text("キャンセル", "Cancel"))
        let deleteButton = alert.addButton(withTitle: L10n.text("削除", "Delete"))
        deleteButton.hasDestructiveAction = true
        guard let window = NSApp.keyWindow else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn, let self, !self.busy, self.ogDevice === target else { return }
            self.stopAudition(); self.busy = true
            self.message = L10n.text("OGから削除中 · 0 / \(selected.count)", "Deleting from OG · 0 / \(selected.count)")
            Task { @MainActor in
                var completed = 0
                defer { self.busy = false; self.ogSnapshot = target.snapshot(); self.ogSelection.removeAll() }
                do {
                    try await target.deleteDriveSamples(selected, folder: path) {
                        completed = $0; self.message = L10n.text("OGから削除中 · \($0) / \(selected.count)", "Deleting from OG · \($0) / \(selected.count)")
                    }
                    self.message = L10n.text("OGの+Driveから\(completed)件を削除しました", "Deleted \(completed) sample(s) from the OG +Drive")
                } catch {
                    _ = try? await target.loadFolder(path, force: true)
                    self.error = error.localizedDescription
                    self.message = L10n.text("削除停止 · 削除確認済み \(completed)件 · Refreshで状態を確認", "Deletion stopped · \(completed) verified · Refresh to check device")
                }
            }
        }
    }
    func stopCopy() { cancelCopy = true; message = L10n.text("コピーを停止中 · 転送済みのファイルは保持します", "Stopping copy · Transferred files are preserved") }
    func loadOGFolder() async {
        guard showOGDrive, isHardware, model == .dt2, let path = ogFolder else { return }
        while busy {
            do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
        }
        guard showOGDrive, isHardware, model == .dt2, ogFolder == path else { return }
        busy = true; defer { busy = false }
        do {
            if ogDevice == nil {
                let reader = USBDigitaktDevice(model: .og)
                do { ogSnapshot = try await reader.refresh(); ogDevice = reader }
                catch { reader.close(); throw error }
            }
            if let ogDevice { ogSnapshot = try await ogDevice.loadFolder(path) }
            message = L10n.text("DT2から右のOG +Driveへドラッグでコピー · ステレオは自動でモノラル化", "Drag from DT2 to OG +Drive to copy · Stereo is converted to mono")
        } catch { self.error = error.localizedDescription; message = L10n.text("OGに接続できませんでした · USB接続を確認してRefresh", "Could not connect to OG · Check USB and Refresh") }
    }
    func copyToOG(_ ids: [String]? = nil) {
        guard canCopyToOG, let source = device as? USBDigitaktDevice, let target = ogDevice, let path = ogFolder else { return }
        let selected = ids ?? samples.filter { sampleSelection.contains($0.id) }.map(\.id)
        let batch = selected.compactMap { id in snapshot.samples.first { $0.id == id } }
        guard !batch.isEmpty, batch.count == selected.count, Set(selected).count == selected.count else { return }
        do { for sample in batch { _ = try OGSample.destination(folder: path, name: sample.name) } }
        catch { self.error = error.localizedDescription; return }
        stopAudition(); busy = true; copying = true; cancelCopy = false
        Task {
            var copied = 0, skipped = 0
            defer { busy = false; copying = false; ogSnapshot = target.snapshot() }
            do {
                for (index, sample) in batch.enumerated() {
                    if cancelCopy { throw CancellationError() }
                    let prefix = "\(index + 1)/\(batch.count) · \(sample.name)"
                    // Skip before downloading; the uploader checks again immediately before writing.
                    if OGSample.conflicts(sample.name, entries: try await target.readDirectory(path)) { skipped += 1; continue }
                    let raw = try await source.downloadRawSample(sample.id, cancelled: { self.cancelCopy }) {
                        self.message = L10n.text("読み込み \(Int($0 * 100))% · ", "Reading \(Int($0 * 100))% · ") + prefix
                    }
                    let mono = try OGSample.mono(raw)
                    if try await target.copySampleToDrive(mono, name: sample.name, folder: path, cancelled: { self.cancelCopy }, progress: {
                        self.message = "\($0) \(Int($1 * 100))% · " + prefix
                    }) { copied += 1 } else { skipped += 1 }
                }
                _ = try await target.loadFolder(path, force: true)
                message = L10n.text("OGへコピー・音声確認済み \(copied)件 · 同名スキップ \(skipped)件", "Copied to OG and verified: \(copied) · Name conflicts skipped: \(skipped)")
            } catch {
                message = L10n.text("コピー停止 · 確認済み \(copied)件 · 同名スキップ \(skipped)件", "Copy stopped · Verified: \(copied) · Name conflicts skipped: \(skipped)")
                if !(error is CancellationError) { self.error = error.localizedDescription }
                // A disconnected writer or uncertain close is never automatically retried.
                _ = try? await target.loadFolder(path, force: true)
            }
        }
    }
    @Published private(set) var channelInfo: [String: SampleChannelInfo] = [:]
    private var channelCache = ChannelMetadataCache()
    private func channelKey(_ sample: Sample, reader: USBDigitaktDevice) -> ChannelCacheKey? {
        guard let entry = reader.cachedDirectoryEntry(folder: sample.folder, name: sample.name),
              !entry.isFolder, entry.size == sample.bytes else { return nil }
        return ChannelCacheKey(model: reader.model, path: sample.id, hash: entry.hash, size: entry.size)
    }
    private func restoreChannelInfo() {
        guard let reader = device as? USBDigitaktDevice, model == .dt2 else { channelInfo.removeAll(); return }
        var restored: [String: SampleChannelInfo] = [:]
        for sample in snapshot.samples {
            if let key = channelKey(sample, reader: reader), let info = channelCache[key] { restored[sample.id] = info }
        }
        channelInfo = restored
    }
    private func rememberChannelInfo(_ info: SampleChannelInfo, sample: Sample, reader: USBDigitaktDevice) {
        channelInfo[sample.id] = info
        if let key = channelKey(sample, reader: reader) { channelCache[key] = info }
    }
    private func saveChannelCache() {
        do { try channelCache.save() }
        catch { self.error = L10n.text("音声形式キャッシュを保存できません: ", "Could not save channel metadata cache: ") + error.localizedDescription }
    }
    func clearChannelCache() {
        guard !busy else { return }
        do { try channelCache.clear(); channelInfo.removeAll(); message = L10n.text("音声形式キャッシュを消去しました", "Channel metadata cache cleared") }
        catch { self.error = error.localizedDescription }
    }
    var selectedDriveSamples: [Sample] { samples.filter { sampleSelection.contains($0.id) } }
    var canConvertMono: Bool { isHardware && model == .dt2 && !busy && !selectedDriveSamples.isEmpty }
    var selectedMonoSaving: Int? {
        let selected = selectedDriveSamples
        guard !selected.isEmpty, selected.allSatisfy({ channelInfo[$0.id] != nil }) else { return nil }
        return selected.reduce(0) { $0 + (channelInfo[$1.id]?.saving ?? 0) }
    }
    func inspectSelectedChannels() {
        guard canConvertMono, let reader = device as? USBDigitaktDevice else { return }
        let batch = selectedDriveSamples
        stopAudition(); busy = true; copying = true; cancelCopy = false
        Task {
            defer { saveChannelCache(); busy = false; copying = false }
            var done = 0, failed = 0
            for sample in batch {
                if cancelCopy { break }
                message = L10n.text("音声形式確認中 · \(done + failed + 1)/\(batch.count) · \(sample.name)", "Checking format · \(done + failed + 1)/\(batch.count) · \(sample.name)")
                do {
                    let info = try await reader.inspectSample(sample.id, cancelled: { self.cancelCopy })
                    rememberChannelInfo(info, sample: sample, reader: reader); done += 1
                } catch {
                    if cancelCopy { break }
                    channelInfo.removeValue(forKey: sample.id)
                    if let key = channelKey(sample, reader: reader) { channelCache[key] = nil }
                    failed += 1
                }
            }
            message = L10n.text("音声形式確認済み \(done)件 · 未確認 \(batch.count - done)件", "Formats checked: \(done) · Unknown: \(batch.count - done)")
        }
    }
    func requestMonoConversion() {
        guard canConvertMono, let reader = device as? USBDigitaktDevice else { return }
        let batch = selectedDriveSamples
        if !confirmMonoConversion {
            convertMono(batch, reader: reader)
            return
        }
        let alert = NSAlert()
        alert.messageText = L10n.text("Convert to Mono · \(batch.count)件", "Convert to Mono · \(batch.count) sample(s)")
        alert.informativeText = L10n.text("同じ+Driveフォルダに _MONO の別名で保存します。元ファイルとRAMスロットは変更しません。同名・既にMONOの素材はスキップします。転送停止は開始済みの1件の照合後に有効になります。", "Creates separate _MONO files in the same +Drive folder. Originals and RAM slots are unchanged. Existing mono samples and name conflicts are skipped. Stopping a transfer takes effect after verification of the current file.")
        alert.addButton(withTitle: L10n.text("キャンセル", "Cancel"))
        alert.addButton(withTitle: L10n.text("変換", "Convert"))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = L10n.text("今後は表示しない", "Do not show again")
        let suppressionButton = alert.suppressionButton
        guard let window = NSApp.keyWindow else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn, let self, !self.busy,
                  (self.device as? USBDigitaktDevice) === reader else { return }
            if suppressionButton?.state == .on { self.setConfirmMonoConversion(false) }
            self.convertMono(batch, reader: reader)
        }
    }
    private func convertMono(_ batch: [Sample], reader: USBDigitaktDevice) {
        stopAudition(); busy = true; copying = true; cancelCopy = false
        Task {
            var converted = 0, monoSkipped = 0, conflicts = 0, saved = 0
            var touched = Set<String>()
            defer { snapshot = reader.snapshot(); restoreChannelInfo(); saveChannelCache(); busy = false; copying = false }
            do {
                for (index, sample) in batch.enumerated() {
                    if cancelCopy { throw CancellationError() }
                    let prefix = "\(index + 1)/\(batch.count) · \(sample.name)"
                    let name = OGSample.monoName(sample.name)
                    let destination = try OGSample.destination(folder: sample.folder, name: name)
                    let info = try await reader.inspectSample(sample.id, cancelled: { self.cancelCopy })
                    rememberChannelInfo(info, sample: sample, reader: reader)
                    if info.channels == 1 { monoSkipped += 1; continue }
                    if OGSample.conflicts(name, entries: try await reader.readDirectory(sample.folder)) { conflicts += 1; continue }
                    let raw = try await reader.downloadRawSample(sample.id, cancelled: { self.cancelCopy }) {
                        self.message = L10n.text("読み込み \(Int($0 * 100))% · ", "Reading \(Int($0 * 100))% · ") + prefix
                    }
                    let actual = try SampleChannelInfo(header: raw)
                    rememberChannelInfo(actual, sample: sample, reader: reader)
                    if actual.channels == 1 { monoSkipped += 1; continue }
                    let mono = try OGSample.mono(raw)
                    touched.insert(sample.folder)
                    // Never change the source file or existing RAM assignments.
                    if try await reader.writeDT2Mono(mono, source: sample, cancelled: { self.cancelCopy }, progress: {
                        self.message = "\($0) \(Int($1 * 100))% · " + prefix
                    }) {
                        converted += 1; saved += actual.saving
                        snapshot = reader.snapshot()
                        if let output = snapshot.samples.first(where: { $0.id == destination }) {
                            rememberChannelInfo(try SampleChannelInfo(header: mono), sample: output, reader: reader)
                        }
                    } else { conflicts += 1 }
                }
                let amount = ByteCountFormatter.string(fromByteCount: Int64(saved), countStyle: .memory)
                message = L10n.text("変換・照合済み \(converted)件 · MONO \(monoSkipped)件 / 同名 \(conflicts)件スキップ · RAM節約可能 \(amount)", "Converted and verified: \(converted) · Skipped: \(monoSkipped) mono / \(conflicts) name conflicts · Potential RAM savings \(amount)")
            } catch {
                for folder in touched { _ = try? await reader.loadFolder(folder, force: true) }
                let amount = ByteCountFormatter.string(fromByteCount: Int64(saved), countStyle: .memory)
                message = L10n.text("変換停止 · 照合済み \(converted)件 · RAM節約可能 \(amount) · Refreshで確認", "Conversion stopped · Verified: \(converted) · Potential RAM savings \(amount) · Refresh to check")
                if !(error is CancellationError) { self.error = error.localizedDescription }
            }
        }
    }
    @Published var auditionName: String?
    private var auditionGeneration = 0
    private let auditionPlayer = AuditionPlayer()
    private let audioCache = AuditionCache()
    func stopAudition() {
        auditionGeneration += 1
        auditionPlayer.stop()
        auditionName = nil
    }
    func audition(_ sample: Sample, onOG: Bool = false, mode: AuditionMode = .quick) {
        guard !copying else { return }
        guard let reader = onOG ? ogDevice : device as? USBDigitaktDevice else {
            message = L10n.text("モックデータには音声がありません。USB接続した実機で試聴できます。", "Demo data has no audio. Connect a Digitakt via USB to audition samples.")
            return
        }
        stopAudition()
        let generation = auditionGeneration
        auditionName = sample.name
        message = L10n.text("試聴を準備中 · \(sample.name)", "Preparing audition · \(sample.name)")
        Task { [self] in
            while busy {
                try? await Task.sleep(for: .milliseconds(30))
                guard generation == auditionGeneration else { return }
            }
            guard generation == auditionGeneration, (onOG ? ogDevice : device as? USBDigitaktDevice) === reader else { return }
            busy = true
            defer { busy = false }
            do {
                // Directory metadata is small compared with the sample and detects replacements.
                let cacheKey = try await reader.auditionCacheKey(sample)
                guard generation == auditionGeneration else { return }
                auditionPlayer.onFinish = { [weak self] in
                    guard let self, self.auditionGeneration == generation else { return }
                    self.auditionName = nil; self.message = L10n.text("試聴終了 · \(sample.name)", "Audition finished · \(sample.name)")
                }
                let quick = mode == .quick
                let quickKey = AuditionCache.quickKey(cacheKey)
                let playbackLabel = quick ? L10n.text("クイック試聴中", "Quick audition") : L10n.text("全編試聴中", "Full audition")
                for key in quick ? [cacheKey, quickKey] : [cacheKey] {
                    guard let file = audioCache.lookup(key) else { continue }
                    do {
                        try auditionPlayer.play(file: file, limit: quick ? AuditionMode.quickSeconds : nil)
                        message = L10n.text("\(playbackLabel)（Macに保存済み）· \(sample.name)", "\(playbackLabel) (cached on Mac) · \(sample.name)")
                        return
                    } catch { audioCache.remove(key) }
                }
                let cancelled = { generation != self.auditionGeneration }
                let progress: (Double) -> Void = { progress in
                    guard generation == self.auditionGeneration else { return }
                    let label = quick ? L10n.text("冒頭を読み込み中", "Reading preview") : L10n.text("全編を読み込み中", "Reading full sample")
                    self.message = "\(label) \(Int(progress * 100))% · \(sample.name)"
                }
                let wave: Data
                let complete: Bool
                if quick {
                    (wave, complete) = try await reader.downloadQuickSample(sample.id, cancelled: cancelled, progress: progress)
                } else {
                    wave = try await reader.downloadSample(sample.id, cancelled: cancelled, progress: progress)
                    complete = true
                }
                guard generation == auditionGeneration else { return }
                let currentKey = try await reader.auditionCacheKey(sample)
                guard generation == auditionGeneration else { return }
                guard currentKey == cacheKey else { throw DeviceReadError.malformed }
                try auditionPlayer.play(wave)
                message = "\(playbackLabel) · \(sample.name)"
                // A short sample read in full can also serve a later full audition.
                _ = try? audioCache.save(wave, key: complete ? cacheKey : quickKey)
            } catch {
                guard generation == auditionGeneration else { return }
                auditionName = nil
                self.error = error.localizedDescription
                message = L10n.text("試聴できませんでした · \(sample.name)", "Could not audition · \(sample.name)")
            }
        }
    }
    @Published var busy = false
    @Published var error: String?
    @Published var message = L10n.text("左から右へドラッグしてサンプルを登録", "Drag samples from left to right to load into RAM")
    @Published private(set) var device: any SampleDevice
    private var mockDevices: [DeviceModel: MockSampleDevice] = [:]
    var model: DeviceModel { device.model }
    var isHardware: Bool { device is USBDigitaktDevice }
    var canRegisterHardware: Bool { isHardware }
    func stopHardware() { channelInfo.removeAll(); stopAudition(); (device as? USBDigitaktDevice)?.close(); ogDevice?.close(); ogDevice = nil; showOGDrive = false; ogFolder = "/"; ogSnapshot = LibrarySnapshot(folders: [], samples: [], slots: []) }
    func connectHardware() async {
        guard !busy else { return }
        if let mock = device as? MockSampleDevice { mockDevices[model] = mock }
        stopHardware()
        device = USBDigitaktDevice(model: model)
        snapshot = LibrarySnapshot(folders: [], samples: [], slots: [])
        folder = "/"; search = ""; sampleSelection = []; slotSelection = []
        await refresh()
    }
    func useMock() {
        guard !busy else { return }
        let selectedModel = model
        stopHardware()
        device = mockDevices[selectedModel] ?? MockSampleDevice(model: selectedModel)
        folder = "Samples From Mars/Kicks"; search = ""; sampleSelection = []; slotSelection = []
        Task { await refresh() }
    }
    func loadSelectedFolder() async {
        guard let reader = device as? USBDigitaktDevice, let path = folder else { return }
        while busy {
            do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
        }
        guard folder == path, (device as? USBDigitaktDevice) === reader else { return }
        busy = true; defer { busy = false }
        do { snapshot = try await reader.loadFolder(path); restoreChannelInfo(); message = showOGDrive ? L10n.text("\(path) · 右のOG +Driveへドラッグでコピー", "\(path) · Drag to the OG +Drive to copy") : L10n.text("\(path) · \(canRegisterHardware ? "空きRAMスロットへドラッグで登録" : "読み取り専用")", "\(path) · \(canRegisterHardware ? "Drag to empty RAM slots to load" : "Read only")") }
        catch { self.error = error.localizedDescription }
    }
    func label(_ slot: RAMSlot) -> String { model.label(slot) }
    func switchModel(_ model: DeviceModel) {
        guard !busy else { return }
        if let mock = device as? MockSampleDevice { mockDevices[device.model] = mock }
        let hardware = isHardware
        stopHardware()
        device = hardware ? USBDigitaktDevice(model: model) : (mockDevices[model] ?? MockSampleDevice(model: model))
        snapshot = LibrarySnapshot(folders: [], samples: [], slots: [])
        folder = hardware ? "/" : "Samples From Mars/Kicks"
        sampleSelection = []; slotSelection = []; search = ""
        Task { await refresh() }
    }
    init(device: any SampleDevice = MockSampleDevice()) { self.device = device }
    var searchTerms: [String] { search.split(whereSeparator: { $0.isWhitespace }).map(String.init) }
    func matchesSearch(_ text: String) -> Bool { searchTerms.allSatisfy { text.localizedStandardContains($0) } }
    var samples: [Sample] {
        let candidates = snapshot.samples.filter { sample in
            if !searchTerms.isEmpty { return matchesSearch(sample.name + " " + sample.folder) }
            guard let folder, !folder.isEmpty else { return true }
            return sample.folder == folder || (!isHardware && sample.folder.hasPrefix(folder + "/"))
        }
        // An unread project cannot establish whether samples are unused.
        guard ramUsageAvailable else { return driveRAMFilter == .all ? candidates : [] }
        guard driveRAMFilter != .all || driveRAMSort != .original else { return candidates }
        return RAMUsageIndex(slots: snapshot.slots, model: model)
            .displayedSamples(candidates, filter: driveRAMFilter, sort: driveRAMSort)
    }
    var estimatedDT2RAMFree: (mib: Int, percent: Int)? {
        guard isHardware, model == .dt2, snapshot.slots.count == model.slotCount else { return nil }
        let bytesPerMiB = 1024 * 1024
        // Elektron's 400 MB / 72:49 of 48 kHz mono PCM16 corresponds to 400 MiB.
        let capacity = 400 * bytesPerMiB
        struct SampleIdentity: Hashable { let path: String; let bytes: Int }
        let unique = Set(snapshot.slots.compactMap { slot in
            slot.sample.map { SampleIdentity(path: $0.id, bytes: $0.bytes) }
        })
        let used = unique.reduce(0) { $0 + $1.bytes }
        let free = max(0, capacity - used)
        return (free / bytesPerMiB, free * 100 / capacity)
    }

    var slots: [RAMSlot] { slots(in: selectedBank) }

    func slots(in bank: Int?) -> [RAMSlot] {
        snapshot.slots.filter { slot in
            let inBank = model == .og || slot.id / 127 == bank
            let matches = matchesSearch(label(slot) + " " + (slot.sample?.name ?? ""))
            return inBank && (matches || (canRegisterHardware && slot.sample == nil))
        }
    }
    func refresh() async {
        guard !busy else { return }; busy = true; defer { busy = false; if showOGDrive && ogDevice == nil { Task { await loadOGFolder() } } }
        stopAudition()
        channelInfo.removeAll()
        do {
            if isHardware { snapshot = LibrarySnapshot(folders: [], samples: [], slots: []) }
            snapshot = try await device.refresh()
            if let reader = device as? USBDigitaktDevice, let folder, folder != "/" { snapshot = try await reader.loadFolder(folder) }
            restoreChannelInfo()
            if showOGDrive, let ogDevice {
                ogSnapshot = try await ogDevice.refresh()
                if let ogFolder { ogSnapshot = try await ogDevice.loadFolder(ogFolder) }
            }
            message = isHardware ? L10n.text("実機から取得しました · \(canRegisterHardware ? "空きスロットへ登録できます" : "読み取り専用")", "Device data loaded · \(canRegisterHardware ? "Ready to load into empty slots" : "Read only")") : L10n.text("一覧を更新しました", "List refreshed")
        } catch { self.error = error.localizedDescription; message = L10n.text("取得に失敗しました · Refreshで再試行", "Could not read device · Refresh to try again") }
    }
    func driveDrag(_ sample: Sample) -> DragSelection {
        let ids = sampleSelection.contains(sample.id) ? samples.filter { sampleSelection.contains($0.id) }.map(\.id) : [sample.id]
        return DragSelection(origin: .drive, sampleIDs: ids, slotIDs: [])
    }
    func ramDrag(_ slot: RAMSlot) -> DragSelection {
        let ids = slotSelection.contains(slot.id) ? snapshot.slots.filter { slotSelection.contains($0.id) && $0.sample != nil }.map(\.id) : [slot.id]
        return DragSelection(origin: .ram, sampleIDs: [], slotIDs: ids)
    }
    func canDragRAM(_ payload: DragSelection) -> Bool {
        !busy && (!isHardware || canRegisterHardware) && payload.origin == .ram &&
            !payload.slotIDs.isEmpty && payload.slotIDs.allSatisfy {
                snapshot.slots.indices.contains($0) && snapshot.slots[$0].sample != nil
            }
    }
    private func ramMoveLimit(_ payload: DragSelection, target: Int) -> Int? {
        let bank = target / 127
        guard model == .dt2, payload.slotIDs.contains(where: { $0 / 127 != bank }) else { return nil }
        return (bank + 1) * 127
    }
    func drop(_ payload: DragSelection, at target: Int) {
        guard !busy else { return }
        if let hardware = device as? USBDigitaktDevice {
            if payload.origin == .ram {
                do { performRAMEdit(try RAMEditPlan.move(payload.slotIDs, to: target, slots: snapshot.slots, model: model, end: ramMoveLimit(payload, target: target)), hardware: hardware, deleting: false) }
                catch { self.error = error.localizedDescription }
                return
            }
            guard canRegisterHardware else { error = DeviceReadError.readOnly.localizedDescription; return }
            let samples = payload.sampleIDs.compactMap { id in snapshot.samples.first { $0.id == id } }
            guard samples.count == payload.sampleIDs.count else { error = LibraryError.invalidDrop.localizedDescription; return }
            do { try RAMRegistration.validate(samples, at: target, slots: snapshot.slots) }
            catch { self.error = error.localizedDescription; return }
            stopAudition()
            busy = true
            message = L10n.text("実機RAMへ登録中 · 0 / \(samples.count)", "Loading into device RAM · 0 / \(samples.count)")
            Task {
                defer { busy = false }
                do {
                    snapshot = try await hardware.register(samples, at: target) { done, count in self.message = L10n.text("実機RAMへ登録中 · \(done) / \(count)", "Loading into device RAM · \(done) / \(count)") }
                    slotSelection = Set(target..<target + samples.count)
                    message = L10n.text("実機RAMへの登録を確認しました · \(samples.count)件", "Verified \(samples.count) RAM registration(s)")
                } catch {
                    snapshot = hardware.snapshot()
                    self.error = error.localizedDescription
                    message = L10n.text("登録を停止しました · 実機の状態を確認してください", "Registration stopped · Check the device state")
                }
            }
            return
        }
        do {
            let result: [RAMSlot]
            switch payload.origin {
            case .drive:
                let samples = payload.sampleIDs.compactMap { id in snapshot.samples.first { $0.id == id } }
                guard samples.count == payload.sampleIDs.count else { throw LibraryError.invalidDrop }
                result = try SlotOperations.assign(samples, at: target, in: snapshot.slots)
            case .ram: result = try SlotOperations.move(payload.slotIDs, to: target, in: snapshot.slots, end: ramMoveLimit(payload, target: target))
            }
            commit(result, message: payload.origin == .drive ? L10n.text("\(label(snapshot.slots[target]))へ登録しました", "Loaded into \(label(snapshot.slots[target]))") : L10n.text("選択したサンプルを空きスロットへ移動しました", "Moved selected samples into empty slots"))
        } catch { self.error = error.localizedDescription }
    }
    func removeSelected() {
        guard !busy else { return }
        if let hardware = device as? USBDigitaktDevice {
            let ids = Set(slotSelection.filter { snapshot.slots.indices.contains($0) && snapshot.slots[$0].sample != nil })
            guard !ids.isEmpty else { return }
            do { performRAMEdit(try RAMEditPlan.remove(ids, slots: snapshot.slots, model: model), hardware: hardware, deleting: true) }
            catch { self.error = error.localizedDescription }
            return
        }
        var slots = snapshot.slots
        for id in slotSelection where slots.indices.contains(id) { slots[id].sample = nil }
        commit(slots, message: L10n.text("RAMから外しました（+Driveのファイルは保持）", "Removed from RAM (+Drive files preserved)"))
    }
    private func performRAMEdit(_ plan: RAMEditPlan, hardware: USBDigitaktDevice, deleting: Bool) {
        guard !plan.steps.isEmpty else { return }
        stopAudition()
        busy = true
        message = deleting ? L10n.text("実機RAMから解除中", "Removing from device RAM") : L10n.text("実機RAM内を移動中", "Moving within device RAM")
        Task {
            defer { busy = false }
            do {
                snapshot = try await hardware.editRAM(plan) { done, count in
                    self.message = L10n.text("実機RAMを更新中 · \(done) / \(count)", "Updating device RAM · \(done) / \(count)")
                }
                slotSelection = deleting ? [] : Set(plan.after.indices.filter {
                    plan.after[$0].sample != nil && plan.before[$0].sample?.id != plan.after[$0].sample?.id
                })
                message = deleting ? L10n.text("RAMから外しました（+Driveのファイルは保持）", "Removed from RAM (+Drive files preserved)") : L10n.text("実機RAM内の移動を確認しました", "Verified RAM move on device")
            } catch {
                snapshot = hardware.snapshot()
                slotSelection.removeAll()
                self.error = error.localizedDescription
                message = L10n.text("操作を停止しました · 実機の状態を確認してください", "Operation stopped · Check the device state")
            }
        }
    }
    private func commit(_ slots: [RAMSlot], message: String) {
        busy = true
        Task {
            defer { busy = false }
            do { try await device.replaceSlots(slots); snapshot.slots = slots; self.message = message }
            catch { self.error = error.localizedDescription }
        }
    }
}

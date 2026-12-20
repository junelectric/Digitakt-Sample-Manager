import SwiftUI
import AppKit

// Use the native table drag destination: row-level SwiftUI drops inside List
// are not reliably forwarded by the backing macOS table.
struct SampleTable: NSViewRepresentable {
    enum Pane { case drive, ram, ogDrive }
    @ObservedObject var store: LibraryStore
    let pane: Pane
    var bank: Int? = nil
    func makeCoordinator() -> Coordinator { Coordinator(store: store, pane: pane, bank: bank) }
    func makeNSView(context: Context) -> NSScrollView {
        let table = SampleNSTableView()
        table.headerView = nil
        table.rowHeight = CGFloat(store.listFontSize + 19)
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.style = .inset
        table.backgroundColor = .clear
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("sample"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.target = context.coordinator
        table.doubleAction = #selector(Coordinator.doubleClick(_:))
        table.setDraggingSourceOperationMask(pane == .ram ? .move : .copy, forLocal: true)
        table.setDraggingSourceOperationMask([], forLocal: false)
        if pane != .drive {
            table.registerForDraggedTypes([Coordinator.pasteboardType])
            if pane == .ram { table.removeSelection = { [weak store] in store?.removeSelected() } }
        }
        table.contextMenuProvider = { [weak coordinator = context.coordinator] row in
            coordinator?.contextMenu(at: row)
        }
        if pane == .ogDrive {
            table.removeSelection = { [weak store] in store?.requestOGDeletion() }
        }
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.isHidden = bank.map { $0 != store.selectedBank } ?? false
        context.coordinator.update(table)
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        scroll.isHidden = bank.map { $0 != store.selectedBank } ?? false
        context.coordinator.update(table)
    }
    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        static let pasteboardType = NSPasteboard.PasteboardType("com.dt2samplemanager.selection")
        let store: LibraryStore
        let pane: Pane
        var samples: [Sample] = []
        var slots: [RAMSlot] = []
        var updating = false
        var displayedFontSize = 0
        var displayedChannelInfo: [String: SampleChannelInfo] = [:]
        var displayedRAMUsage = RAMUsageIndex(slots: [], model: .dt2)
        let bank: Int?
        var isActiveBank: Bool { bank.map { $0 == store.selectedBank } ?? true }
        init(store: LibraryStore, pane: Pane, bank: Int?) {
            self.store = store
            self.pane = pane
            self.bank = bank
        }
        func update(_ table: NSTableView) {
            updating = true
            defer { updating = false }
            let newSamples = pane == .drive ? store.samples : (pane == .ogDrive ? store.ogSamples : [])
            let newSlots = pane == .ram ? store.slots(in: bank) : []
            // Always index the full project, independent of search and selected RAM bank.
            let newRAMUsage = pane == .drive
                ? RAMUsageIndex(slots: store.snapshot.slots, model: store.model)
                : RAMUsageIndex(slots: [], model: store.model)
            let fontChanged = displayedFontSize != store.listFontSize
            if fontChanged {
                displayedFontSize = store.listFontSize
                table.rowHeight = CGFloat(displayedFontSize + 19)
            }
            if fontChanged || samples != newSamples || slots != newSlots || displayedChannelInfo != store.channelInfo || displayedRAMUsage != newRAMUsage {
                displayedRAMUsage = newRAMUsage
                displayedChannelInfo = store.channelInfo
                samples = newSamples; slots = newSlots
                table.reloadData()
            }
            guard isActiveBank else { return }
            let indices = pane != .ram
                ? IndexSet(samples.indices.filter { (pane == .drive ? store.sampleSelection : store.ogSelection).contains(samples[$0].id) })
                : IndexSet(slots.indices.filter { store.slotSelection.contains(slots[$0].id) })
            if table.selectedRowIndexes != indices { table.selectRowIndexes(indices, byExtendingSelection: false) }
        }
        private func sample(at row: Int) -> Sample? {
            if pane == .ram { return slots.indices.contains(row) ? slots[row].sample : nil }
            return samples.indices.contains(row) ? samples[row] : nil
        }
        func contextMenu(at row: Int) -> NSMenu? {
            let menu = NSMenu()
            menu.autoenablesItems = false
            if let sample = sample(at: row), store.isHardware {
                let item = NSMenuItem(title: L10n.text("全編を試聴", "Audition Full Sample"), action: #selector(auditionFull(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = sample
                menu.addItem(item)
            }
            if pane == .drive && store.isHardware && store.model == .dt2 {
                if menu.items.count > 0 { menu.addItem(.separator()) }
                let inspect = NSMenuItem(title: L10n.text("MONO / STEREO を確認", "Inspect MONO / STEREO"), action: #selector(inspectChannels(_:)), keyEquivalent: "")
                inspect.target = self; inspect.isEnabled = store.canConvertMono; menu.addItem(inspect)
                let convert = NSMenuItem(title: store.confirmMonoConversion ? "Convert to Mono…" : "Convert to Mono", action: #selector(convertMono(_:)), keyEquivalent: "")
                convert.target = self; convert.isEnabled = store.canConvertMono; menu.addItem(convert)
            }
            if pane != .drive {
                if menu.items.count > 0 { menu.addItem(.separator()) }
                let item: NSMenuItem
                if pane == .ogDrive {
                    item = NSMenuItem(title: L10n.text("選択したサンプルをOGから削除…", "Delete Selected Samples from OG…"), action: #selector(deleteOG(_:)), keyEquivalent: "")
                    item.isEnabled = !store.busy && !store.ogSelection.isEmpty
                } else {
                    item = NSMenuItem(title: L10n.text("選択をRAMから外す", "Remove Selection from RAM"), action: #selector(removeRAM(_:)), keyEquivalent: "")
                    item.isEnabled = !store.busy && !store.slotSelection.isEmpty
                }
                item.target = self
                menu.addItem(item)
            }
            return menu.items.isEmpty ? nil : menu
        }
        @objc func inspectChannels(_ sender: Any?) { store.inspectSelectedChannels() }
        @objc func convertMono(_ sender: Any?) { store.requestMonoConversion() }
        @objc func deleteOG(_ sender: Any?) { store.requestOGDeletion() }
        @objc func removeRAM(_ sender: Any?) { store.removeSelected() }
        @objc func auditionFull(_ sender: NSMenuItem) {
            guard let sample = sender.representedObject as? Sample else { return }
            store.audition(sample, onOG: pane == .ogDrive, mode: .full)
        }
        @objc func doubleClick(_ table: NSTableView) {
            guard let sample = sample(at: table.clickedRow) else { return }
            store.audition(sample, onOG: pane == .ogDrive)
        }
        func numberOfRows(in tableView: NSTableView) -> Int { pane != .ram ? samples.count : slots.count }
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let cell = NSStackView()
            cell.orientation = .horizontal
            cell.distribution = .fill
            cell.spacing = 10
            cell.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 8)
            let sample = pane != .ram ? samples[row] : slots[row].sample
            let ramLabels = pane == .drive ? sample.map { displayedRAMUsage.labels(for: $0) } ?? [] : []
            let prefix = NSTextField(labelWithString: pane != .ram ? (ramLabels.isEmpty ? "♫" : "●") : store.label(slots[row]))
            prefix.font = .monospacedSystemFont(ofSize: CGFloat(displayedFontSize), weight: .medium)
            prefix.textColor = ramLabels.isEmpty ? .secondaryLabelColor : .systemGreen
            if !ramLabels.isEmpty { prefix.toolTip = "Project RAM: " + ramLabels.joined(separator: ", ") }
            prefix.widthAnchor.constraint(equalToConstant: pane != .ram ? 20 : CGFloat(max(52, displayedFontSize * 4))).isActive = true
            cell.addArrangedSubview(prefix)
            let name = NSTextField(labelWithString: sample?.name ?? "— empty —")
            name.font = .systemFont(ofSize: CGFloat(displayedFontSize))
            name.textColor = sample == nil ? .tertiaryLabelColor : .labelColor
            name.lineBreakMode = .byTruncatingMiddle
            name.toolTip = sample?.name
            name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            name.setContentHuggingPriority(.defaultLow, for: .horizontal)
            cell.addArrangedSubview(name)
            if let first = ramLabels.first {
                let address = NSTextField(labelWithString: ramLabels.count == 1 ? first : "\(first) +\(ramLabels.count - 1)")
                address.font = .monospacedSystemFont(ofSize: CGFloat(max(10, displayedFontSize - 2)), weight: .medium)
                address.textColor = .systemGreen
                address.toolTip = "Project RAM: " + ramLabels.joined(separator: ", ")
                address.setContentCompressionResistancePriority(.required, for: .horizontal)
                cell.addArrangedSubview(address)
                name.toolTip = (sample?.name ?? "") + "\nProject RAM: " + ramLabels.joined(separator: ", ")
            }
            if pane != .ogDrive, store.isHardware, store.model == .dt2, let sample {
                let format = NSTextField(labelWithString: displayedChannelInfo[sample.id]?.label ?? "—")
                format.font = .monospacedSystemFont(ofSize: CGFloat(max(10, displayedFontSize - 2)), weight: .medium)
                format.textColor = .secondaryLabelColor
                cell.addArrangedSubview(format)
            }
            if let sample {
                let showBytes = pane == .ram || store.isHardware
                let duration = NSTextField(labelWithString: showBytes ? ByteCountFormatter.string(fromByteCount: Int64(sample.bytes), countStyle: .file) : String(format: "%.2f s", sample.seconds))
                if showBytes { duration.toolTip = "\(sample.bytes) bytes" }
                duration.alignment = .right
                duration.setContentCompressionResistancePriority(.required, for: .horizontal)
                duration.font = .monospacedDigitSystemFont(ofSize: CGFloat(max(10, displayedFontSize - 2)), weight: .regular)
                duration.textColor = .secondaryLabelColor
                cell.addArrangedSubview(duration)
            }
            return cell
        }
        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updating, isActiveBank, let table = notification.object as? NSTableView else { return }
            if pane == .drive { store.sampleSelection = Set(table.selectedRowIndexes.compactMap { samples.indices.contains($0) ? samples[$0].id : nil }) }
            else if pane == .ogDrive { store.ogSelection = Set(table.selectedRowIndexes.compactMap { samples.indices.contains($0) ? samples[$0].id : nil }) }
            else { store.slotSelection = Set(table.selectedRowIndexes.compactMap { slots.indices.contains($0) ? slots[$0].id : nil }) }
        }
        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            guard pane != .ogDrive, !store.busy, !store.isHardware || store.canRegisterHardware else { return nil }
            let payload: DragSelection
            if pane == .drive {
                payload = DragSelection(origin: .drive, sampleIDs: [samples[row].id], slotIDs: [])
            } else {
                guard slots[row].sample != nil else { return nil }
                // Freeze the entire selection in each item before switching banks.
                payload = store.ramDrag(slots[row])
            }
            guard let data = try? JSONEncoder().encode(payload) else { return nil }
            let item = NSPasteboardItem()
            item.setData(data, forType: Self.pasteboardType)
            return item
        }
        static func payload(from info: any NSDraggingInfo) -> DragSelection? {
            let items = (info.draggingPasteboard.pasteboardItems ?? []).compactMap { $0.data(forType: Self.pasteboardType) }
            return DragSelection.decodeItems(items)
        }
        func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
            if pane == .ogDrive {
                guard store.canCopyToOG, let payload = Self.payload(from: info), payload.origin == .drive,
                      !payload.sampleIDs.isEmpty,
                      payload.sampleIDs.allSatisfy({ id in store.snapshot.samples.contains { $0.id == id } }) else { return [] }
                tableView.setDropRow(-1, dropOperation: .on)
                return .copy
            }
            guard pane == .ram, isActiveBank, !store.busy, slots.indices.contains(row), let payload = Self.payload(from: info) else { return [] }
            if payload.origin == .ram {
                guard store.canDragRAM(payload) else { return [] }
            } else if store.isHardware {
                guard store.canRegisterHardware else { return [] }
                let samples = payload.sampleIDs.compactMap { id in store.snapshot.samples.first { $0.id == id } }
                guard samples.count == payload.sampleIDs.count,
                      (try? RAMRegistration.validate(samples, at: slots[row].id, slots: store.snapshot.slots)) != nil else { return [] }
            }
            tableView.setDropRow(row, dropOperation: .on)
            return payload.origin == .drive ? .copy : .move
        }
        func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
            if pane == .ogDrive {
                guard store.canCopyToOG, let payload = Self.payload(from: info), payload.origin == .drive else { return false }
                store.copyToOG(payload.sampleIDs)
                return true
            }
            guard pane == .ram, isActiveBank, !store.busy, slots.indices.contains(row), let payload = Self.payload(from: info) else { return false }
            if store.isHardware && !store.canRegisterHardware { return false }
            store.drop(payload, at: slots[row].id)
            return true
        }
    }
}
final class SampleNSTableView: NSTableView {
    var removeSelection: (() -> Void)?
    var contextMenuProvider: ((Int) -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let contextMenuProvider else { return super.menu(for: event) }
        let clicked = row(at: convert(event.locationInWindow, from: nil))
        guard clicked >= 0 else { return nil }
        // Right-clicking inside the selection preserves the whole batch.
        if !selectedRowIndexes.contains(clicked) { selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false) }
        return contextMenuProvider(clicked)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 51 || event.keyCode == 117), let removeSelection { removeSelection() }
        else { super.keyDown(with: event) }
    }
}


struct RAMBankSelector: NSViewRepresentable {
    @ObservedObject var store: LibraryStore

    func makeNSView(context: Context) -> RAMBankControl {
        let control = RAMBankControl()
        control.store = store
        control.segmentCount = 8
        control.segmentStyle = .rounded
        control.trackingMode = .selectOne
        control.setAccessibilityLabel(L10n.text("RAMバンク", "RAM Bank"))
        for bank in 0..<8 {
            control.setLabel(String(UnicodeScalar(65 + bank)!), forSegment: bank)
        }
        control.target = control
        control.action = #selector(RAMBankControl.selectBank(_:))
        control.registerForDraggedTypes([SampleTable.Coordinator.pasteboardType])
        return control
    }

    func updateNSView(_ control: RAMBankControl, context: Context) {
        control.selectedSegment = store.selectedBank
        control.isEnabled = !store.busy
    }
}

final class RAMBankControl: NSSegmentedControl {
    weak var store: LibraryStore?

    @objc func selectBank(_ sender: NSSegmentedControl) {
        guard sender.selectedSegment >= 0 else { return }
        store?.selectedBank = sender.selectedSegment
    }

    private func bank(at info: any NSDraggingInfo) -> Int? {
        let point = convert(info.draggingLocation, from: nil)
        guard bounds.contains(point), bounds.width > 0 else { return nil }
        let position = (point.x - bounds.minX) / bounds.width
        let index = min(segmentCount - 1, Int(position * CGFloat(segmentCount)))
        return userInterfaceLayoutDirection == .rightToLeft ? segmentCount - 1 - index : index
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let store, let bank = bank(at: sender),
              let payload = SampleTable.Coordinator.payload(from: sender),
              store.canDragRAM(payload) else { return [] }
        if store.selectedBank != bank { store.selectedBank = bank }
        return payload.slotIDs.allSatisfy { $0 / 127 != bank } ? .move : []
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let store, let bank = bank(at: sender),
              let payload = SampleTable.Coordinator.payload(from: sender),
              store.canDragRAM(payload),
              payload.slotIDs.allSatisfy({ $0 / 127 != bank }) else { return false }
        store.selectedBank = bank
        store.drop(payload, at: bank * 127)
        return true
    }
}

import SwiftUI
import UniformTypeIdentifiers

@main struct DT2SampleManagerApp: App {
    @StateObject private var store = LibraryStore()
    var body: some Scene {
        WindowGroup {
            ContentView(store: store).frame(minWidth: 900, minHeight: 580)
        }
        .defaultSize(width: 1160, height: 740)
         .commands {
            CommandGroup(after: .newItem) { Button("Refresh") { Task { await store.refresh() } }.keyboardShortcut("r").disabled(store.busy) }
            CommandMenu(L10n.text("表示", "View")) {
                Button(L10n.text("文字を大きく", "Increase Text Size")) { store.stepListFontSize(1) }
                    .keyboardShortcut("+", modifiers: .command)
                    .disabled(store.listFontSize == 16)
                Button(L10n.text("文字を大きく（= キー）", "Increase Text Size (= key)")) { store.stepListFontSize(1) }
                    .keyboardShortcut("=", modifiers: .command)
                    .disabled(store.listFontSize == 16)
                Button(L10n.text("文字を小さく", "Decrease Text Size")) { store.stepListFontSize(-1) }
                    .keyboardShortcut("-", modifiers: .command)
                    .disabled(store.listFontSize == 11)
                Button(L10n.text("標準サイズ（14 pt）", "Default Size (14 pt)")) { store.setListFontSize(14) }
                    .keyboardShortcut("0", modifiers: .command)
                Divider()
                Picker(L10n.text("リストの文字サイズ", "List Text Size"), selection: Binding(get: { store.listFontSize }, set: { store.setListFontSize($0) })) {
                    ForEach(LibraryStore.listFontSizes, id: \.self) { size in Text("\(size) pt").tag(size) }
                }
            }
        }
        Settings {
            Form {
                Toggle(L10n.text("モノラル変換前に確認する", "Confirm before converting to mono"), isOn: Binding(
                    get: { store.confirmMonoConversion },
                    set: { store.setConfirmMonoConversion($0) }
                ))
                Text(L10n.text("オフの場合、Convert to Mono を選ぶとすぐに変換します。元ファイルは保持され、同名ファイルは上書きしません。", "When off, Convert to Mono starts immediately. Originals are preserved and existing filenames are never overwritten."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Divider()
                Button(L10n.text("MONO / STEREO 判定キャッシュを消去", "Clear MONO / STEREO Cache")) { store.clearChannelCache() }
                    .disabled(store.busy)
                Text(L10n.text("判定結果はMacに保存され、次回も表示されます。音声や本体のファイルは変更しません。", "Channel metadata is saved on your Mac and reused next time. Audio and device files are not changed."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
            .frame(width: 440)
        }
    }
}
struct ContentView: View {
    @ObservedObject var store: LibraryStore
    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                drivePane.frame(minWidth: 410)
                VStack(spacing: 0) {
                    if store.isHardware && store.model == .dt2 {
                        Picker(L10n.text("右ペイン", "Right Pane"), selection: $store.showOGDrive) {
                            Text("Project RAM").tag(false)
                            Text("OG +Drive").tag(true)
                        }.pickerStyle(.segmented).labelsHidden().padding(10).disabled(store.busy)
                        Divider()
                    }
                    if store.showOGDrive { ogPane } else { ramPane }
                }.frame(minWidth: 380)
            }
            Divider()
            HStack(spacing: 8) {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                Text(store.message).lineLimit(1)
                if store.auditionName != nil {
                    Button { store.stopAudition(); store.message = L10n.text("試聴を停止しました", "Audition stopped") } label: { Label(L10n.text("停止", "Stop"), systemImage: "stop.fill") }
                        .buttonStyle(.borderless)
                }
                if store.copying { Button(L10n.text("転送・確認停止", "Stop Transfer")) { store.stopCopy() }.buttonStyle(.borderless) }
                Spacer()
                Text(store.isHardware ? (store.showOGDrive ? "USB · DT2 → OG" : (store.canRegisterHardware ? "USB · RAM EDIT" : "READ ONLY")) : "MOCK DATA").font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(.secondary)
            }.font(.system(size: 11)).padding(.horizontal, 14).frame(height: 30)
        }
        .navigationTitle("Digitakt Sample Manager")
        .toolbar {
            ToolbarItem { Picker(L10n.text("機種", "Device"), selection: Binding(get: { store.model }, set: { store.switchModel($0) })) { ForEach(DeviceModel.allCases) { Text($0.rawValue).tag($0) } }.frame(width: 130).disabled(store.busy) }
            ToolbarItem { Button(store.isHardware ? L10n.text("デモに戻す", "Demo Mode") : L10n.text("USBから読み込む", "Connect via USB")) {
                if store.isHardware { store.useMock() } else { Task { await store.connectHardware() } }
            }.disabled(store.busy) }
            ToolbarItem(placement: .navigation) {
                HStack(spacing: 6) { Circle().fill(store.isHardware && !store.snapshot.slots.isEmpty ? Color.green : Color.orange).frame(width: 7, height: 7); Text(store.device.status).font(.system(size: 12)) }
            }
            ToolbarItem { HStack { Image(systemName: "magnifyingglass").foregroundStyle(.secondary); TextField(L10n.text("検索（空白で絞り込み）", "Search samples"), text: $store.search).help(L10n.text("空白区切りですべての単語に一致する項目を検索。実機の+Driveは読み込み済みフォルダが対象です。", "Separate words with spaces to match all terms. Hardware +Drive search covers loaded folders.")).textFieldStyle(.plain).frame(width: 200); if !store.search.isEmpty { Button { store.search = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain) } }.padding(6).background(.quaternary, in: RoundedRectangle(cornerRadius: 6)) }
            ToolbarItem {
                Menu {
                    ForEach(LibraryStore.listFontSizes, id: \.self) { size in
                        Button { store.setListFontSize(size) } label: {
                            if size == store.listFontSize { Label("\(size) pt", systemImage: "checkmark") }
                            else { Text("\(size) pt") }
                        }
                    }
                } label: { Label("\(store.listFontSize) pt", systemImage: "textformat.size") }
                .help(L10n.text("リストの文字サイズ（⌘+ / ⌘− / ⌘0）", "List text size (⌘+ / ⌘− / ⌘0)"))
            }
            ToolbarItem { Button { Task { await store.refresh() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }.disabled(store.busy).help(L10n.text("一覧を再取得（⌘R）", "Reload lists (⌘R)")) }
        }
        .onChange(of: store.folder) { _, _ in store.sampleSelection.removeAll(); Task { await store.loadSelectedFolder() } }
        .onChange(of: store.showOGDrive) { _, value in if value { Task { await store.loadOGFolder() } } }
        .onChange(of: store.ogFolder) { _, _ in store.ogSelection.removeAll(); Task { await store.loadOGFolder() } }
        .onChange(of: store.search) { _, _ in store.sampleSelection.removeAll(); store.slotSelection.removeAll() }
        .task { await store.connectHardware() }
        .alert(L10n.text("操作できませんでした", "Operation Failed"), isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) { Button("OK") { store.error = nil } } message: { Text(store.error ?? "") }
    }
    private func heading(_ title: String, subtitle: String, icon: String) -> some View {
        HStack { Image(systemName: icon).foregroundStyle(.secondary); VStack(alignment: .leading, spacing: 3) { Text(title).font(.system(size: 13, weight: .bold, design: .monospaced)); Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary) }; Spacer() }.padding(14).frame(height: 64)
    }
    private var drivePane: some View {
        VStack(spacing: 0) {
            heading("+DRIVE", subtitle: store.snapshot.slots.isEmpty ? L10n.text("サンプルライブラリ · RAM未取得", "Sample library · RAM not loaded") : L10n.text("サンプルライブラリ · ● RAM登録済み（⌘Rで同期）", "Sample library · ● In RAM (⌘R to sync)"), icon: "externaldrive")
            Divider()
            HStack(spacing: 8) {
                Picker(L10n.text("RAM絞り込み", "RAM Filter"), selection: $store.driveRAMFilter) {
                    ForEach(DriveRAMFilter.allCases) { Text($0.displayName).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
                Menu {
                    Picker(L10n.text("並び替え", "Sort"), selection: $store.driveRAMSort) {
                        ForEach(DriveRAMSort.allCases) { Text($0.displayName).tag($0) }
                    }
                    Divider()
                    Button(L10n.text("表示中のRAM登録済みを一括選択", "Select All Visible Samples in RAM")) { store.selectRegisteredDriveSamples() }
                } label: { Image(systemName: "arrow.up.arrow.down") }
                .fixedSize()
                .help(L10n.text("並び替え・RAM登録済みの一括選択（現在の一覧のみ）", "Sort and select samples in RAM (visible list only)"))
            }.padding(.horizontal, 10).padding(.vertical, 6)
                .disabled(store.busy || !store.ramUsageAvailable)
            Divider()
            HSplitView {
                List(selection: $store.folder) {
                    Label(store.isHardware ? "+Drive" : L10n.text("すべてのサンプル", "All Samples"), systemImage: "externaldrive").tag(store.isHardware ? "/" : "")
                    OutlineGroup(store.snapshot.folders, children: \.children) { folder in
                        Label(folder.name, systemImage: "folder").tag(folder.id)
                    }
                }.font(.system(size: CGFloat(store.listFontSize))).listStyle(.sidebar).frame(minWidth: 155, idealWidth: 175, maxWidth: 240)
                VStack(spacing: 0) {
                    HStack { Text(L10n.text("名前", "Name")); Spacer(); Text(store.isHardware ? L10n.text("サイズ", "Size") : L10n.text("長さ", "Duration")) }.font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 12).frame(height: 27)
                    Divider()
                    SampleTable(store: store, pane: .drive)
                        .overlay { if store.samples.isEmpty { ContentUnavailableView(L10n.text("サンプルがありません", "No Samples"), systemImage: "magnifyingglass") } }
                }.frame(minWidth: 230)
            }
            Divider()
            HStack { Text("\(store.samples.count) samples"); Spacer(); if let saved = store.selectedMonoSaving { Text(L10n.text("RAM節約可能 \(ByteCountFormatter.string(fromByteCount: Int64(saved), countStyle: .memory))", "Potential RAM savings \(ByteCountFormatter.string(fromByteCount: Int64(saved), countStyle: .memory))")) }; Text(L10n.text("\(store.sampleSelection.count) 選択", "\(store.sampleSelection.count) selected")) }.font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 14).frame(height: 28)
        }
    }
    private var ogPane: some View {
        VStack(spacing: 0) {
            heading("DIGITAKT OG · +DRIVE", subtitle: store.ogDevice == nil ? L10n.text("OGをUSB接続してください", "Connect the OG via USB") : L10n.text("コピー先 · ステレオは自動でモノラル化 · 同名はスキップ", "Destination · Stereo to mono · Skip existing names"), icon: "externaldrive")
            Divider()
            HSplitView {
                List(selection: $store.ogFolder) {
                    Label("+Drive", systemImage: "externaldrive").tag("/")
                    OutlineGroup(store.ogSnapshot.folders, children: \.children) { folder in
                        Label(folder.name, systemImage: "folder").tag(folder.id)
                    }
                }.font(.system(size: CGFloat(store.listFontSize))).listStyle(.sidebar).frame(minWidth: 130, idealWidth: 150, maxWidth: 210).disabled(store.busy)
                SampleTable(store: store, pane: .ogDrive)
                    .overlay { if store.ogSamples.isEmpty {
                        Text(store.ogDevice == nil ? L10n.text("OG接続待ち", "Waiting for OG") : L10n.text("ここへドラッグしてコピー", "Drag here to copy"))
                            .foregroundStyle(.secondary).allowsHitTesting(false)
                    } }.frame(minWidth: 220)
            }
            Divider()
            HStack {
                Text("\(store.ogSamples.count) samples").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button(L10n.text("選択をOGへコピー", "Copy Selection to OG")) { store.copyToOG() }
                    .disabled(!store.canCopyToOG || store.sampleSelection.isEmpty)
            }.padding(.horizontal, 12).frame(height: 36)
        }
    }
    private var ramPane: some View {
        VStack(spacing: 0) {
            heading("PROJECT RAM", subtitle: "\(store.isHardware ? L10n.text("作曲前のRAM整理 · パターン参照は変更しません", "Before composing · Pattern references unchanged") : "Demo Project · " + store.model.rawValue) · \(store.model.slotCount) slots", icon: "square.stack.3d.up")
            Divider()
            if store.model == .dt2 {
                RAMBankSelector(store: store)
                    .frame(width: 240, height: 24)
                    .padding(.vertical, 10)
                    .help(L10n.text("タブにドラッグするとバンクを表示。タブにドロップすると最初の空きへ移動。", "Drag over a tab to show its bank. Drop on a tab to move into the first empty slots."))
                Divider()
            }
            HStack {
                Text(L10n.text("スロット", "Slot")).frame(width: 62, alignment: .leading)
                Text(L10n.text("サンプル", "Sample"))
                Spacer()
                if let free = store.estimatedDT2RAMFree {
                    Text(L10n.text("RAM空き（概算） \(free.percent)% · \(free.mib) MiB", "RAM free (est.) \(free.percent)% · \(free.mib) MiB"))
                        .monospacedDigit()
                        .help(L10n.text("DT2の全バンクに登録されたサンプルのサイズから計算。同じサンプルは1件として数えます。", "Estimated from sample sizes across all DT2 banks, counting repeated samples only once."))
                }
                Text(L10n.text("サイズ", "Size")).frame(width: 66, alignment: .trailing)
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .frame(height: 27)
            Divider()
            Group {
                if store.model == .dt2 {
                    ZStack {
                        ForEach(0..<8, id: \.self) { bank in
                            SampleTable(store: store, pane: .ram, bank: bank)
                                .opacity(store.selectedBank == bank ? 1 : 0)
                                .allowsHitTesting(store.selectedBank == bank)
                                .accessibilityHidden(store.selectedBank != bank)
                        }
                    }
                } else {
                    SampleTable(store: store, pane: .ram)
                }
            }
                .overlay { if store.slots.isEmpty { ContentUnavailableView(L10n.text("一致するスロットがありません", "No Matching Slots"), systemImage: "magnifyingglass") } }
            Divider()
            HStack {
                Text(store.snapshot.slots.isEmpty ? L10n.text("未取得", "Not loaded") : "\(store.snapshot.slots.filter { $0.sample != nil }.count) / \(store.model.slotCount) used")
                Spacer()
                if store.selectedRAMCount > 0 {
                    Text(L10n.text("\(store.selectedRAMCount) 選択 · \(ByteCountFormatter.string(fromByteCount: Int64(store.selectedRAMBytes), countStyle: .file))", "\(store.selectedRAMCount) selected · \(ByteCountFormatter.string(fromByteCount: Int64(store.selectedRAMBytes), countStyle: .file))"))
                        .monospacedDigit()
                        .help(L10n.text("選択中のサンプル容量。同じ素材の複数スロット参照は1件として計算。解除で必ず空く容量ではありません。", "Size of selected samples, counting duplicate references once. Removing them may not free this amount."))
                } else {
                    Text(store.isHardware ? (store.canRegisterHardware ? L10n.text("⇧ 複数選択 · ドラッグで移動 · delete 解除", "⇧ Select · Drag to move · Delete to remove") : L10n.text("実機 · 読み取り専用", "Device · Read only")) : L10n.text("⌘ / ⇧ 複数選択 · delete 解除", "⌘ / ⇧ Select · Delete to remove"))
                }
            }.font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 14).frame(height: 28)
        }
    }
}
@MainActor final class ToggleState: ObservableObject {
    @Published var value: Bool
    init(value: Bool) { self.value = value }
}

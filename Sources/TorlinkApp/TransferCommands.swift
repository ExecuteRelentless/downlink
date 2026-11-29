import SwiftUI
import TorlinkKit

/// The menu bar. Commands are hosted outside every window, so model and window state are
/// passed in explicitly.
struct TransferCommands: Commands {
    let model: AppModel
    let ui: MainWindowState
    @Environment(\.openWindow) private var openWindow
    @AppStorage("compactRows") private var compact = false
    @AppStorage("showStatusBar") private var showStatusBar = true
    @AppStorage("showFilterBar") private var showFilterBar = true
    @AppStorage("sortKey") private var sortKey = TransferSort.queueOrder.rawValue
    @AppStorage("sortReversed") private var sortReversed = false

    private var running: Bool { model.enginePhase == .running }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open Torrent File…") { ui.chooseTorrentFiles(model) }
                .keyboardShortcut("o")
                .disabled(!running)
            Button("Open Magnet Link…") { ui.openMagnetSheet() }
                .keyboardShortcut("u")
                .disabled(!running)
            Button("Find Torrents…") { openWindow(id: "search") }
                .keyboardShortcut("f")
                .disabled(!running)
        }
        CommandGroup(before: .toolbar) {
            Toggle("Compact View", isOn: $compact)
                .keyboardShortcut("t")
            Menu("Sort Transfers By") {
                Picker("Sort Transfers By", selection: $sortKey) {
                    ForEach(TransferSort.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                Divider()
                Toggle("Reverse Order", isOn: $sortReversed)
            }
            Divider()
            Button(showStatusBar ? "Hide Status Bar" : "Show Status Bar") { showStatusBar.toggle() }
                .keyboardShortcut("b")
            Button(showFilterBar ? "Hide Filter Bar" : "Show Filter Bar") { showFilterBar.toggle() }
            Button("Filter Transfers") {
                showFilterBar = true
                ui.filterFocusRequest += 1
            }
            .keyboardShortcut("f", modifiers: [.command, .option])
            Divider()
        }
        CommandGroup(after: .windowArrangement) {
            Divider()
            Button("Next Filter") { stepFilter(1) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            Button("Previous Filter") { stepFilter(-1) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
        }
    }

    private func stepFilter(_ step: Int) {
        let all = TransferFilter.allCases
        let index = all.firstIndex(of: ui.filter) ?? 0
        ui.filter = all[(index + step + all.count) % all.count]
        showFilterBar = true
    }
}

import SwiftUI
import DownlinkKit

/// The transfer list, or the empty state that teaches how to fill it.
struct TransferListView: View {
    /// Filtered and sorted.
    let rows: [TransferRow]
    @Environment(\.appModel) private var model
    @Environment(\.windowState) private var ui
    @Environment(\.openWindow) private var openWindow
    @AppStorage(ViewPrefs.compactRows) private var compact = false

    var body: some View {
        @Bindable var ui = ui
        Group {
            if model.transfers.isEmpty {
                if model.enginePhase == .starting {
                    Color.clear
                } else {
                    empty.contextMenu { TransferContextMenu(ids: [], model: model, ui: ui) }
                }
            } else if rows.isEmpty {
                ContentUnavailableView {
                    Label("No transfers match", systemImage: "line.3.horizontal.decrease.circle")
                } actions: {
                    Button("Show All") {
                        ui.filterSelection = .transfer(.all)
                        ui.filterText = ""
                    }
                }
            } else {
                List(selection: $ui.selection) {
                    ForEach(rows) { row in
                        TransferRowView(row: row, compact: compact)
                            .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
                    }
                }
                .listStyle(.inset)
                .alternatingRowBackgrounds(compact ? .disabled : .enabled)
                .environment(\.defaultMinListRowHeight, compact ? 22 : 62)
                .contextMenu(forSelectionType: String.self) { ids in
                    TransferContextMenu(ids: ids, model: model, ui: ui)
                } primaryAction: { ids in
                    primaryAction(ids)
                }
                .onDeleteCommand { ui.requestRemoval(of: ui.selection, deleteFiles: false, model) }
                .onKeyPress(.space) {
                    ui.toggleQuickLook(ui.selection, model)
                    return .handled
                }
                .onExitCommand { ui.selection = [] }
                .onCopyCommand {
                    let magnets = ui.selectedRows(model).map(MainWindowState.magnet)
                    return magnets.isEmpty ? [] : [NSItemProvider(object: magnets.joined(separator: "\n") as NSString)]
                }
            }
        }
        .onChange(of: rows.map(\.id)) { _, visible in
            // A row that leaves the list (removed, or filtered out) leaves the selection too.
            ui.selection.formIntersection(visible)
        }
    }

    /// Double-click: open a finished item; anything else goes to the inspector.
    private func primaryAction(_ ids: Set<String>) {
        let rows = model.transfers(ids)
        if rows.count == 1, MainWindowState.isOpenable(rows[0]) {
            ui.open(rows[0], model)
        } else if !rows.isEmpty {
            openWindow(id: "inspector")
        }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("No transfers", systemImage: "arrow.down.circle")
        } description: {
            Text("Find something to download, paste a Spotify link in Music, open a .torrent file, or paste a magnet link. \(PrivacyNote.exposure)")
        } actions: {
            Button("Find Torrents") { ui.mainMode = .search }
                .keyboardShortcut(.defaultAction)
                .disabled(model.enginePhase != .running)
            Button("Music") { ui.mainMode = .music }
            Button("Open Torrent File…") { ui.chooseTorrentFiles(model) }
                .disabled(model.enginePhase != .running)
        }
    }
}

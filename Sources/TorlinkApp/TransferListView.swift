import SwiftUI
import TorlinkKit

/// The transfer list, or the empty state that teaches how to fill it.
struct TransferListView: View {
    /// Filtered and sorted.
    let rows: [TransferRow]
    @Environment(\.appModel) private var model
    @Environment(\.windowState) private var ui
    @Environment(\.openWindow) private var openWindow
    @AppStorage("compactRows") private var compact = false

    var body: some View {
        @Bindable var ui = ui
        Group {
            if model.transfers.isEmpty {
                if model.enginePhase == .starting { Color.clear } else { empty }
            } else if rows.isEmpty {
                ContentUnavailableView {
                    Label("No transfers match", systemImage: "line.3.horizontal.decrease.circle")
                } actions: {
                    Button("Show All") {
                        ui.filter = .all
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
            }
        }
        .onChange(of: rows.map(\.id)) { _, visible in
            // A row that leaves the list (removed, or filtered out) leaves the selection too.
            ui.selection.formIntersection(visible)
        }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("No transfers", systemImage: "arrow.down.circle")
        } description: {
            Text("Find something to download, open a .torrent file, or paste a magnet link. \(PrivacyNote.exposure)")
        } actions: {
            Button("Find Torrents") { openWindow(id: "search") }
                .keyboardShortcut(.defaultAction)
                .disabled(model.enginePhase != .running)
            Button("Open Torrent File…") { ui.chooseTorrentFiles(model) }
                .disabled(model.enginePhase != .running)
        }
    }
}

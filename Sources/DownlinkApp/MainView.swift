import QuickLook
import SwiftUI
import DownlinkKit

/// The main window once the engine can run: banners, the list, the notice and status bars.
struct MainView: View {
    @Environment(\.appModel) private var model
    @Environment(\.windowState) private var ui
    @AppStorage(ViewPrefs.showStatusBar) private var showStatusBar = true
    @AppStorage(ViewPrefs.showFilterBar) private var showFilterBar = true
    @AppStorage(ViewPrefs.sort) private var sort = TransferSort.queueOrder
    @AppStorage(ViewPrefs.sortReversed) private var sortReversed = false
    @State private var dropTargeted = false

    private var rows: [TransferRow] {
        TransferQuery.apply(model.transfers, filter: ui.filter, text: ui.filterText,
                       sort: sort, reversed: sortReversed)
    }

    var body: some View {
        @Bindable var ui = ui
        let rows = rows
        VStack(spacing: 0) {
            if ui.showingSearch {
                SearchView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if showFilterBar { FilterBar() }
                Banners()
                TransferListView(rows: rows)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            NoticeBar()
            if showStatusBar { StatusBar(shown: rows.count) }
        }
        .onChange(of: showFilterBar) { _, shown in
            // A hidden filter must not keep hiding rows.
            if !shown { (ui.filter, ui.filterText) = (.all, "") }
        }
        .quickLookPreview($ui.quickLookURL)
        .sheet(item: $ui.addSheet) { AddMagnetSheet(prefill: $0.prefill) }
        .sheet(item: Binding(get: { model.filePick }, set: { if $0 == nil { model.cancelFilePick() } })) { FilePickSheet(pick: $0) }
        .alert(
            ui.pendingRemoval?.prompt.title ?? "",
            isPresented: Binding(get: { ui.pendingRemoval != nil }, set: { if !$0 { ui.pendingRemoval = nil } }),
            presenting: ui.pendingRemoval
        ) { pending in
            Button(pending.prompt.confirm, role: pending.prompt.destructive ? .destructive : nil) {
                ui.remove(pending.ids, deleteFiles: pending.deleteFiles, model)
            }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text(pending.prompt.message)
        }
        .onPasteCommand(of: [.plainText]) { _ in
            if let magnet = AddMagnetSheet.clipboardMagnet() { ui.addSheet = AddRequest(prefill: magnet) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let torrents = urls.filter { $0.pathExtension.lowercased() == "torrent" }
            torrents.forEach { model.addTorrentFile($0) }
            return !torrents.isEmpty
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.downlink, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                    .padding(6)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

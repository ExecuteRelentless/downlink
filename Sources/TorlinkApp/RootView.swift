import SwiftUI
import TorlinkKit

enum Pane: Hashable {
    case search, downloads, finished
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var pane: Pane? = .search
    @State private var addSheet: AddRequest?
    @State private var dropTargeted = false

    var body: some View {
        switch model.toolPhase {
        case .locating:
            Color.clear
        case .setup(let status):
            SetupView(status: status)
        case .ready:
            if case .failed(let message, let tail) = model.enginePhase {
                EngineFailedView(message: message, stderrTail: tail)
            } else {
                main
            }
        }
    }

    private var main: some View {
        NavigationSplitView {
            List(selection: $pane) {
                Label("Search", systemImage: "magnifyingglass").tag(Pane.search)
                Label("Downloads", systemImage: "arrow.down.circle")
                    .badge(model.downloads.count)
                    .tag(Pane.downloads) // after .badge: a tag inside the badge leaves the row unselectable
                Label("Finished", systemImage: "checkmark.circle").tag(Pane.finished)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 240)
        } detail: {
            switch pane ?? .search {
            case .search: SearchView()
            case .downloads: DownloadsView()
            case .finished: FinishedView()
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                NoticeBar()
                FooterBar()
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let version = model.untestedTorlnk {
                Text("Untested torlink version \(version.description): newer than this app was built for. It still runs; report anything odd.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(.yellow.opacity(0.12))
                    .overlay(alignment: .bottom) { Divider() }
            }
        }
        .toolbar {
            if let version = model.availableUpdate {
                ToolbarItem(placement: .automatic) { UpdateButton(version: version) }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    addSheet = AddRequest(prefill: AddMagnetSheet.clipboardMagnet() ?? "")
                } label: {
                    Label("Add Magnet Link", systemImage: "plus")
                }
                .help("Add a magnet link")
                .disabled(model.enginePhase != .running)
            }
        }
        .sheet(item: $addSheet) { AddMagnetSheet(prefill: $0.prefill) }
        .onPasteCommand(of: [.plainText]) { _ in
            if let magnet = AddMagnetSheet.clipboardMagnet() { addSheet = AddRequest(prefill: magnet) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let torrents = urls.filter { $0.pathExtension.lowercased() == "torrent" }
            torrents.forEach(model.addTorrentFile)
            if !torrents.isEmpty { pane = .downloads }
            return !torrents.isEmpty
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.torlink, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                    .padding(6)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

struct AddRequest: Identifiable {
    let id = UUID()
    let prefill: String
}

/// The result of the last action, when it needs saying ("Already in your list").
private struct NoticeBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let notice = model.notice {
            HStack(spacing: 8) {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                Text(notice).lineLimit(2)
                Spacer()
                Button("OK") { model.notice = nil }.buttonStyle(.link)
            }
            .font(.callout)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
            .task(id: notice) {
                try? await Task.sleep(for: .seconds(5))
                if model.notice == notice { model.notice = nil }
            }
        }
    }
}

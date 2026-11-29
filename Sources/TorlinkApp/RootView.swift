import SwiftUI
import TorlinkKit

enum Pane: Hashable {
    case search, downloads, finished
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var pane: Pane? = .search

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
                Label("Downloads", systemImage: "arrow.down.circle").tag(Pane.downloads)
                    .badge(model.downloads.count)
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
    }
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

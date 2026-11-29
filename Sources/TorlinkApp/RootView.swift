import SwiftUI
import TorlinkKit

enum Pane: Hashable {
    case search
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
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 240)
        } detail: {
            switch pane ?? .search {
            case .search: SearchView()
            }
        }
    }
}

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
            Text(String(describing: status))
        case .ready:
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
}

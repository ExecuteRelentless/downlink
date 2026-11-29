import SwiftUI
import TorlinkKit

/// The main window's content for each tool and engine phase. The toolbar stays in every
/// phase; its engine-dependent items disable themselves.
struct RootView: View {
    @Environment(\.appModel) private var model
    @Environment(\.windowState) private var ui

    var body: some View {
        Group {
            switch model.toolPhase {
            case .locating:
                Color.clear
            case .setup(let status):
                SetupView(status: status)
            case .ready:
                if case .failed(let message, let tail) = model.enginePhase {
                    EngineFailedView(message: message, stderrTail: tail)
                } else {
                    MainView()
                }
            }
        }
        .toolbar { TransferToolbar(model: model, ui: ui) }
        .toolbar(removing: .title)
    }
}

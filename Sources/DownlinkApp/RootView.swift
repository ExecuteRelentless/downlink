import SwiftUI
import DownlinkKit

/// The main window's content for each tool and engine phase. The toolbar stays in every
/// phase; its engine-dependent items disable themselves.
struct RootView: View {
    @Environment(\.appModel) private var model
    @Environment(\.windowState) private var ui

    var body: some View {
        @Bindable var ui = ui
        VStack(spacing: 0) {
            AppUpdateBanner()
            phaseContent
        }
        .toolbar { TransferToolbar(model: model, ui: ui) }
        .toolbar(removing: .title)
        .sheet(isPresented: $ui.showingAppUpdate) { AppUpdateSheet() }
    }

    @ViewBuilder private var phaseContent: some View {
        Group {
            switch model.toolPhase {
            case .locating:
                Color.clear
            case .damaged:
                SetupView()
            case .ready:
                if case .failed(let message, let tail) = model.enginePhase {
                    EngineFailedView(message: message, stderrTail: tail)
                } else {
                    MainView()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

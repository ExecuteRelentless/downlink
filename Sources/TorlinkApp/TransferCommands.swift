import SwiftUI
import TorlinkKit

/// The menu bar. Commands are hosted outside every window, so model and window state are
/// passed in explicitly.
struct TransferCommands: Commands {
    let model: AppModel
    let ui: MainWindowState
    @Environment(\.openWindow) private var openWindow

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
    }
}

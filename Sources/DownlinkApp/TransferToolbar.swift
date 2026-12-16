import SwiftUI
import DownlinkKit

/// The main window's toolbar. Model and window state are passed in rather than read from the
/// environment: toolbar items are hosted outside the window's view graph.
struct TransferToolbar: ToolbarContent {
    let model: AppModel
    let ui: MainWindowState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    private var running: Bool { model.enginePhase == .running }
    private var all: Set<String> { Set(model.transfers.map(\.id)) }

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button { ui.chooseTorrentFiles(model) } label: {
                Label("Open", systemImage: "folder")
            }
            .help("Open a .torrent file")
            .disabled(!running)
        }
        ToolbarItem(placement: .navigation) {
            Button { ui.openMagnetSheet() } label: {
                Label("Open Address", systemImage: "link")
            }
            .help("Open a magnet link")
            .disabled(!running)
        }
        ToolbarItem(placement: .navigation) {
            Button { ui.requestRemoval(of: ui.selection, deleteFiles: false, model) } label: {
                Label("Remove", systemImage: "nosign")
            }
            .help("Remove the selected transfers from the list")
            .disabled(ui.selection.isEmpty)
        }
        if #available(macOS 26, *) {
            ToolbarSpacer(.fixed, placement: .navigation)
        }
        ToolbarItem(placement: .navigation) {
            ControlGroup {
                Button { model.apply(.pause, to: ui.selection) } label: {
                    Label("Pause", systemImage: "pause.fill")
                }
                .help("Pause or cancel the selected transfers")
                .disabled(!model.can(.pause, ui.selection))
                Button { model.apply(.resume, to: ui.selection) } label: {
                    Label("Resume", systemImage: "play.fill")
                }
                .help("Resume or retry the selected transfers")
                .disabled(!model.can(.resume, ui.selection))
            } label: {
                Label("Pause or Resume", systemImage: "playpause")
            }
        }
        ToolbarItem(placement: .navigation) {
            ControlGroup {
                Button { model.apply(.pause, to: all) } label: {
                    Label("Pause All", systemImage: "pause.circle")
                }
                .help("Pause or cancel every active transfer")
                .disabled(!model.can(.pause, all))
                Button { model.apply(.resume, to: all) } label: {
                    Label("Resume All", systemImage: "play.circle")
                }
                .help("Resume every paused or failed download")
                .disabled(!model.can(.resume, all))
            } label: {
                Label("Pause or Resume All", systemImage: "playpause.circle")
            }
        }
        if let version = model.availableUpdate {
            ToolbarItem(placement: .automatic) { UpdateButton(version: version) }
        }
        ToolbarItem(placement: .automatic) {
            Button {
                ui.mainMode = ui.mainMode == .music ? .transfers : .music
            } label: {
                if ui.mainMode == .music {
                    Label("Transfers", systemImage: "list.bullet").labelStyle(.titleAndIcon)
                } else {
                    Label("Music", systemImage: "music.note").labelStyle(.titleAndIcon)
                }
            }
            .help(ui.mainMode == .music ? "Back to your transfers" : "Download music from a Spotify link")
        }
        ToolbarItem(placement: .automatic) {
            Button {
                ui.mainMode = ui.mainMode == .search ? .transfers : .search
            } label: {
                if ui.mainMode == .search {
                    Label("Transfers", systemImage: "list.bullet").labelStyle(.titleAndIcon)
                } else {
                    Label("Find Torrents", systemImage: "magnifyingglass").labelStyle(.titleAndIcon)
                }
            }
            .help(ui.mainMode == .search ? "Back to your transfers" : "Search every source for something to download")
            .disabled(!running && ui.mainMode != .search)
        }
        ToolbarItem(placement: .automatic) {
            Button { ui.toggleQuickLook(ui.selection, model) } label: {
                Label("Quick Look", systemImage: "eye")
            }
            .help("Quick Look the selected item")
            .disabled(!ui.canQuickLook(ui.selection, model))
        }
        ToolbarItem(placement: .automatic) {
            Button { ui.toggleInspector(openWindow, dismissWindow) } label: {
                Label("Inspector", systemImage: "info.circle")
            }
            .help(ui.inspectorOpen ? "Hide the Transfer Inspector" : "Show the Transfer Inspector")
        }
    }
}

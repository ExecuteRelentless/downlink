import SwiftUI
import DownlinkKit

/// The menu bar icon (owner 2026-11-29): what's going on at a glance, and the common actions.
/// It lives only while the app runs; closing the main window still quits.
struct MenuBarLabel: View {
    @Environment(\.appModel) private var model

    var body: some View {
        let active = model.transfers.contains { $0.state == .downloading || $0.moveFraction != nil }
        Image(systemName: active ? "arrow.down.circle.fill" : "arrow.down.circle")
            .accessibilityLabel(active ? "Downlink, downloading" : "Downlink")
    }
}

struct MenuBarMenu: View {
    @Environment(\.appModel) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.windowState) private var ui

    private var ids: Set<String> { Set(model.transfers.map(\.id)) }

    var body: some View {
        let downloading = model.transfers.filter { $0.state == .downloading }.count
        let moving = model.transfers.filter(\.isMoving).count
        Text(summary(downloading: downloading, moving: moving))
        Divider()
        Button("Open Downlink") { show("main") }
        Button("Find Torrents…") { ui.mainMode = .search; show("main") }
        Button("Music…") { ui.mainMode = .music; show("main") }
        Divider()
        Button("Pause All") { model.apply(.pause, to: ids) }.disabled(!model.can(.pause, ids))
        Button("Resume All") { model.apply(.resume, to: ids) }.disabled(!model.can(.resume, ids))
        Divider()
        if let version = model.appUpdater.offeredVersion {
            Button("Update to Downlink \(version)…") { AppUpdateActions.showWhatsNew(ui) { show("main") } }
        } else {
            Button("Check for Updates…") { AppUpdateActions.checkNow(model, ui) { show("main") } }
                .disabled(model.appUpdater.disabledReason != nil || model.appUpdater.checking)
        }
        Button("Quit Downlink") { NSApp.terminate(nil) }
    }

    private func summary(downloading: Int, moving: Int) -> String {
        var parts: [String] = []
        if downloading > 0 { parts.append("Downloading \(downloading) · ↓ \(Format.rate(model.totals.download))") }
        if moving > 0 { parts.append(moving == 1 ? "Moving 1 to a drive" : "Moving \(moving) to drives") }
        return parts.isEmpty ? "Nothing downloading" : parts.joined(separator: " · ")
    }

    private func show(_ id: String) {
        openWindow(id: id)
        NSApp.activate()
    }
}

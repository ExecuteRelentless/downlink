import SwiftUI
import DownlinkKit

/// The menu bar. Commands are hosted outside every window, so model and window state are
/// passed in explicitly.
struct TransferCommands: Commands {
    let model: AppModel
    let ui: MainWindowState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @AppStorage(ViewPrefs.compactRows) private var compact = false
    @AppStorage(ViewPrefs.showStatusBar) private var showStatusBar = true
    @AppStorage(ViewPrefs.showFilterBar) private var showFilterBar = true
    @AppStorage(ViewPrefs.sort) private var sort = TransferSort.queueOrder
    @AppStorage(ViewPrefs.sortReversed) private var sortReversed = false

    private var running: Bool { model.enginePhase == .running }

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { AppUpdateActions.checkNow(model, ui) { openWindow(id: "main") } }
                .disabled(model.appUpdater.disabledReason != nil || model.appUpdater.checking)
        }
        CommandGroup(replacing: .newItem) {
            Button("Open Torrent File…") { ui.chooseTorrentFiles(model) }
                .keyboardShortcut("o")
                .disabled(!running)
            Button("Open Magnet Link…") { ui.openMagnetSheet() }
                .keyboardShortcut("u")
                .disabled(!running)
            Button("Find Torrents…") { ui.mainMode = .search }
                .keyboardShortcut("f")
                .disabled(!running)
            Button("Music…") { ui.mainMode = .music }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Divider()
            Button("Quick Look") { ui.toggleQuickLook(ui.selection, model) }
                .keyboardShortcut("y")
                .disabled(!ui.canQuickLook(ui.selection, model))
            Button("Copy Magnet Link") { ui.copyMagnets(ui.selection, model) }
                .disabled(ui.selectedRows(model).allSatisfy(\.isMusic))
        }
        CommandMenu("Transfers") {
            Button("Pause Selected") { model.apply(.pause, to: ui.selection) }
                .keyboardShortcut(".")
                .disabled(!model.can(.pause, ui.selection))
            Button("Resume Selected") { model.apply(.resume, to: ui.selection) }
                .keyboardShortcut("/")
                .disabled(!model.can(.resume, ui.selection))
            Divider()
            Button("Share") { model.apply(.share, to: ui.selection) }
                .disabled(!model.can(.share, ui.selection))
                .help(onlineOnly(ui.selection) ? Self.onlineShareHelp : "")
            Button("Stop Sharing") { model.apply(.stopSharing, to: ui.selection) }
                .disabled(!model.can(.stopSharing, ui.selection))
            Divider()
            // No bare ⌫ here: a menu key equivalent would take Delete away from text fields.
            // ⌫ removes through the list's delete command instead.
            Button("Remove From List") { ui.requestRemoval(of: ui.selection, deleteFiles: false, model) }
                .disabled(ui.selection.isEmpty)
            Button("Remove and Delete Files…") { ui.requestRemoval(of: ui.selection, deleteFiles: true, model) }
                .keyboardShortcut(.delete, modifiers: [.command, .option])
                .disabled(!model.can(.delete, ui.selection))
            Button("Remove All Finished From List") { ui.remove(finishedIds, deleteFiles: false, model) }
                .disabled(finishedIds.isEmpty)
            Divider()
            Button("Choose Files…") { ui.selection.first.map { ui.chooseFiles($0, openWindow) } }
                .disabled(!MainWindowState.canChooseFiles(ui.selectedRows(model), model))
            Button("Show in Finder") { ui.selectedRows(model).forEach { ui.reveal($0, model) } }
                .keyboardShortcut("r")
                .disabled(ui.selection.isEmpty)
            if let drive = model.activeDrive(ui.selection) {
                Button("Pause Downloads on \(DestinationText.quoted(drive.name))") { model.pauseDownloads(on: drive) }
            }
            Divider()
            Button("Pause All") { model.apply(.pause, to: allIds) }
                .keyboardShortcut(".", modifiers: [.command, .option])
                .disabled(!model.can(.pause, allIds))
            Button("Resume All") { model.apply(.resume, to: allIds) }
                .keyboardShortcut("/", modifiers: [.command, .option])
                .disabled(!model.can(.resume, allIds))
            Button("Stop All Sharing") { model.stopAllSharing() }
                .disabled(model.sharingCount == 0)
        }
        CommandGroup(before: .toolbar) {
            Toggle("Compact View", isOn: $compact)
                .keyboardShortcut("t")
            Menu("Sort Transfers By") {
                Picker("Sort Transfers By", selection: $sort) {
                    ForEach(TransferSort.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                Divider()
                Toggle("Reverse Order", isOn: $sortReversed)
            }
            Divider()
            Button(ui.inspectorOpen ? "Hide Inspector" : "Show Inspector") { ui.toggleInspector(openWindow, dismissWindow) }
                .keyboardShortcut("i", modifiers: [.command, .option])
            Button(showStatusBar ? "Hide Status Bar" : "Show Status Bar") { showStatusBar.toggle() }
                .keyboardShortcut("b")
            Button(showFilterBar ? "Hide Filter Bar" : "Show Filter Bar") { showFilterBar.toggle() }
            Button("Filter Transfers") {
                showFilterBar = true
                ui.filterFocusRequest += 1
            }
            .keyboardShortcut("f", modifiers: [.command, .option])
            Divider()
        }
        CommandGroup(after: .windowArrangement) {
            Divider()
            Button("Next Filter") { stepFilter(1) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            Button("Previous Filter") { stepFilter(-1) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
        }
    }

    private var allIds: Set<String> { Set(model.transfers.map(\.id)) }

    static let onlineShareHelp = "Items moved to another drive after downloading can't be shared from here."

    /// Everything selected is bound for an online drive, which is why Share is off.
    private func onlineOnly(_ ids: Set<String>) -> Bool {
        let rows = model.transfers(ids)
        return !rows.isEmpty && rows.allSatisfy { $0.placement?.staged == true }
    }

    /// Finished and missing items: nothing is moving, so nothing to confirm.
    private var finishedIds: Set<String> {
        Set(model.transfers.filter { $0.state == .finished || $0.state == .missing }.map(\.id))
    }

    private func stepFilter(_ step: Int) {
        let all = FilterBarSelection.allChoices
        let index = all.firstIndex(of: ui.filterSelection) ?? 0
        ui.filterSelection = all[(index + step + all.count) % all.count]
        showFilterBar = true
    }
}

extension TransferAction {
    var title: String {
        switch self {
        case .pause: "Pause"
        case .resume: "Resume"
        case .retry: "Retry"
        case .share: "Share"
        case .stopSharing: "Stop Sharing"
        case .remove: "Remove From List"
        case .delete: "Remove and Delete Files…"
        }
    }
}

/// Right-click on rows (`ids`) or, with no ids, on the empty part of the list.
struct TransferContextMenu: View {
    let ids: Set<String>
    let model: AppModel
    let ui: MainWindowState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if ids.isEmpty {
            Button("Open Torrent File…") { ui.chooseTorrentFiles(model) }
            Button("Open Magnet Link…") { ui.openMagnetSheet() }
            Button("Find Torrents…") { ui.mainMode = .search }
            Button("Music…") { ui.mainMode = .music }
            Divider()
            Button("Show Inspector") { openWindow(id: "inspector") }
        } else {
            let rows = model.transfers(ids)
            ForEach(applicable(rows), id: \.self) { action in
                Button(title(action, rows)) { model.apply(action, to: ids) }
            }
            if !model.can(.share, ids), rows.contains(where: { !$0.isMusic && $0.state == .finished && $0.placement?.staged == true }) {
                Button("Share") {}
                    .disabled(true)
                    .help(TransferCommands.onlineShareHelp)
            }
            Divider()
            if MainWindowState.canChooseFiles(rows, model) {
                Button("Choose Files…") { ui.chooseFiles(rows[0].id, openWindow) }
            }
            Button("Open") { rows.first.map { ui.open($0, model) } }
                .disabled(!(rows.count == 1 && MainWindowState.isOpenable(rows[0])))
            Button("Show in Finder") { rows.forEach { ui.reveal($0, model) } }
            Button("Quick Look") { ui.toggleQuickLook(ids, model) }
                .disabled(!ui.canQuickLook(ids, model))
            if rows.contains(where: { !$0.isMusic }) {
                Divider()
                Button("Copy Magnet Link") { ui.copyMagnets(ids, model) }
                Button("Copy Info Hash") { ui.copy(rows.filter { !$0.isMusic }.map(\.id)) }
            } else if let yt = rows.first?.music?.youtubeURL, rows.count == 1 {
                Divider()
                Button("Copy YouTube Match Link") { ui.copy([yt]) }
            }
            Divider()
            Button("Remove From List") { ui.requestRemoval(of: ids, deleteFiles: false, model) }
            Button("Remove and Delete Files…") { ui.requestRemoval(of: ids, deleteFiles: true, model) }
                .disabled(!model.can(.delete, ids))
            if let drive = model.activeDrive(ids) {
                Divider()
                Button("Pause Downloads on \(DestinationText.quoted(drive.name))") { model.pauseDownloads(on: drive) }
            }
            Divider()
            Button("Show Inspector") {
                if !ids.isSubset(of: ui.selection) { ui.selection = ids }
                openWindow(id: "inspector")
            }
        }
    }

    /// Retry on a failed move reads "Try Again"; Pause on music reads "Cancel".
    private func title(_ action: TransferAction, _ rows: [TransferRow]) -> String {
        if action == .pause, rows.allSatisfy(\.isMusic) { return "Cancel" }
        guard action == .retry, rows.allSatisfy({ $0.state == .finished }) else { return action.title }
        return "Try Again"
    }

    /// Row actions that apply. On a failed row Resume and Retry do the same thing, so only
    /// Retry is offered unless something paused is selected too.
    private func applicable(_ rows: [TransferRow]) -> [TransferAction] {
        let ids = Set(rows.map(\.id))
        return [TransferAction.pause, .resume, .retry, .share, .stopSharing].filter { action in
            model.can(action, ids) && (action != .resume || rows.contains { !$0.isMusic && $0.state == .paused })
        }
    }
}

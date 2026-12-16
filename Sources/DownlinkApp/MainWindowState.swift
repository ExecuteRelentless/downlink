import AppKit
import Observation
import SwiftUI
import DownlinkKit
import UniformTypeIdentifiers

enum InspectorTab: String, CaseIterable {
    case general, activity, files
}

enum MainMode: Equatable {
    case transfers, search, music
}

enum FilterBarSelection: Equatable, Hashable {
    case transfer(TransferFilter)
    case music

    static var allChoices: [FilterBarSelection] {
        TransferFilter.allCases.map(FilterBarSelection.transfer) + [.music]
    }
}

/// A confirmation waiting on the user before Remove or Remove and Delete runs.
struct PendingRemoval {
    let prompt: Prompt
    let ids: Set<String>
    let deleteFiles: Bool
}

/// UserDefaults keys for the window's view choices, shared by the views and the menus.
enum ViewPrefs {
    static let compactRows = "compactRows"
    static let showStatusBar = "showStatusBar"
    static let showFilterBar = "showFilterBar"
    static let sort = "sortKey"
    static let sortReversed = "sortReversed"
}

struct AddRequest: Identifiable {
    let id = UUID()
    let prefill: String
}

/// What the main window shows and has selected. The toolbar, menus, inspector and status bar
/// all act on it, and it lives as long as the app because the main window is a single
/// `Window` scene.
@MainActor @Observable
final class MainWindowState {
    static let shared = MainWindowState()

    var selection: Set<String> = []
    var filterSelection: FilterBarSelection = .transfer(.all)
    var filterText = ""
    /// Active content mode inside the main window: transfer list, Find Torrents, or Music.
    var mainMode: MainMode = .transfers
    /// What's New for a Downlink update (the app itself, not torlink).
    var showingAppUpdate = false
    var addSheet: AddRequest?
    var pendingRemoval: PendingRemoval?
    var quickLookURL: URL?
    var inspectorTab: InspectorTab = .general
    /// Kept by the inspector window itself, so the toggle knows which way to go.
    var inspectorOpen = false
    /// Bumped to move focus to the filter field.
    var filterFocusRequest = 0

    func selectedRows(_ model: AppModel) -> [TransferRow] { model.transfers(selection) }

    // MARK: Inspector

    func toggleInspector(_ open: OpenWindowAction, _ dismiss: DismissWindowAction) {
        if inspectorOpen { dismiss(id: "inspector") } else { open(id: "inspector") }
    }

    /// Choose Files…: the inspector on its Files tab for this one transfer.
    func chooseFiles(_ id: String, _ open: OpenWindowAction) {
        selection = [id]
        inspectorTab = .files
        open(id: "inspector")
    }

    /// One unfinished torrent transfer, on an engine that picks files.
    static func canChooseFiles(_ rows: [TransferRow], _ model: AppModel) -> Bool {
        rows.count == 1 && !rows[0].isMusic && rows[0].isUnfinished && model.canPickFiles
    }

    // MARK: Adding

    func openMagnetSheet() {
        addSheet = AddRequest(prefill: AddMagnetSheet.clipboardMagnet() ?? "")
    }

    func chooseTorrentFiles(_ model: AppModel) {
        let panel = NSOpenPanel()
        panel.title = "Open Torrent File"
        panel.allowedContentTypes = [UTType(filenameExtension: "torrent") ?? .data]
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = true
        let choice = DestinationChoice()
        panel.accessoryView = NSHostingView(rootView: DestinationAccessory(choice: choice))
        panel.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK else { return }
        let single = panel.urls.count == 1
        for url in panel.urls { model.addTorrentFile(url, to: choice.destination, offerChoice: single) }
    }

    // MARK: Removing

    /// Removes at once unless `TransferActions.removePrompt` says to ask first.
    func requestRemoval(of ids: Set<String>, deleteFiles: Bool, _ model: AppModel) {
        let rows = model.transfers(ids)
        guard !rows.isEmpty else { return }
        if let prompt = TransferActions.removePrompt(rows: rows, deleteFiles: deleteFiles) {
            pendingRemoval = PendingRemoval(prompt: prompt, ids: ids, deleteFiles: deleteFiles)
        } else {
            remove(ids, deleteFiles: deleteFiles, model)
        }
    }

    func remove(_ ids: Set<String>, deleteFiles: Bool, _ model: AppModel) {
        model.apply(deleteFiles ? .delete : .remove, to: ids)
        selection.subtract(ids)
    }

    // MARK: Files

    func reveal(_ row: TransferRow, _ model: AppModel) {
        switch model.locate(row) {
        case .file(let url), .folder(let url, _): NSWorkspace.shared.activateFileViewerSelecting([url])
        case .missing:
            let folder = model.folder(for: row)
            if model.isConnected(folder) {
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                NSWorkspace.shared.open(folder)
            }
        }
    }

    /// A file opens; a folder opens its largest video or audio file, or the folder itself.
    func open(_ row: TransferRow, _ model: AppModel) {
        switch model.locate(row) {
        case .file(let url): NSWorkspace.shared.open(url)
        case .folder(let url, let media): NSWorkspace.shared.open(media ?? url)
        case .missing: reveal(row, model)
        }
    }

    /// Finished and on a drive that is there.
    static func isOpenable(_ row: TransferRow) -> Bool {
        if let music = row.music {
            return music.stage == .finished && music.outputPath != nil
        }
        return (row.state == .finished || row.state == .seeding) && row.placement?.connected != false
    }

    /// Whether Quick Look has something to try. Cheap enough for menus, which re-evaluate on
    /// every poll: no disk access.
    func canQuickLook(_ ids: Set<String>, _ model: AppModel) -> Bool {
        quickLookURL != nil || model.transfers(ids).contains(where: Self.isOpenable)
    }

    /// The item Quick Look shows: the first of these finished items that is on disk.
    func quickLookTarget(_ ids: Set<String>, _ model: AppModel) -> URL? {
        for row in model.transfers(ids) where Self.isOpenable(row) {
            switch model.locate(row) {
            case .file(let url), .folder(let url, _): return url
            case .missing: continue
            }
        }
        return nil
    }

    func toggleQuickLook(_ ids: Set<String>, _ model: AppModel) {
        quickLookURL = quickLookURL == nil ? quickLookTarget(ids, model) : nil
    }

    func copyMagnets(_ ids: Set<String>, _ model: AppModel) {
        let links = model.transfers(ids).filter { !$0.isMusic }.map(Self.magnet)
        copy(links)
    }

    // MARK: Pasteboard

    static func magnet(_ row: TransferRow) -> String { row.magnet ?? "magnet:?xt=urn:btih:\(row.id)" }

    func copy(_ text: [String]) {
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text.joined(separator: "\n"), forType: .string)
    }
}

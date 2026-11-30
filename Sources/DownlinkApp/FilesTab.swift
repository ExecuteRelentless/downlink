import SwiftUI
import DownlinkKit

/// The inspector's Files tab: every file of one transfer, with a checkbox while it can still
/// change. A toggle applies on its own, a moment after the last click.
struct FilesFields: View {
    let row: TransferRow
    @Environment(\.appModel) private var model

    /// The checkboxes as shown; ahead of the engine while an edit waits to be sent.
    @State private var selection: FileSelection?
    @State private var pending: Task<Void, Never>?
    @State private var live: [Int: EngineFile] = [:]

    private var files: [TorrentFile]? { model.torrentFiles[row.id] }
    private var editable: Bool { row.isUnfinished && model.canPickFiles && files != nil }

    var body: some View {
        if let files {
            let shown = selection ?? FileSelection(lengths: files.map(\.length), selected: row.selectedFiles)
            VStack(alignment: .leading, spacing: 8) {
                header(shown)
                FileChecklist(files: files, selection: shown, editable: editable, live: live,
                              downloading: row.isUnfinished) { index in toggle(index, in: shown) }
                footer(shown)
            }
            .onChange(of: row.selectedFiles) { if pending == nil { selection = nil } }
            // Restarts when the item finishes, so a finished item stops polling.
            .task(id: row.isUnfinished) { await follow() }
        } else {
            Text(row.isUnfinished ? "The file list arrives with the torrent's details from its peers." : "No file list for this item.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func header(_ shown: FileSelection) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(shown.chosenCount) of \(shown.count) files · \(Format.bytes(shown.chosenBytes)) of \(Format.bytes(shown.totalBytes))")
                .foregroundStyle(.secondary)
            if editable {
                HStack(spacing: 6) {
                    Button("Select All") { change(shown) { $0.selectAll() } }
                        .disabled(shown.allChosen)
                    Button("Select None") { change(shown) { $0.selectNone() } }
                        .disabled(shown.chosenCount == 0)
                }
                .controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private func footer(_ shown: FileSelection) -> some View {
        if editable && shown.chosenCount == 0 {
            Label("Check at least one file. Until you do, Downlink keeps getting the files it had.", systemImage: "exclamationmark.circle")
                .foregroundStyle(.secondary)
        } else if !row.isUnfinished && row.isPartial {
            Text("Finished. To get other files, remove it from the list and add it again.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func toggle(_ index: Int, in shown: FileSelection) {
        change(shown) { $0.toggle(index) }
    }

    /// Updates the checkboxes now and sends the result once clicks stop for 400 ms. Nothing is
    /// sent while no file is checked.
    private func change(_ shown: FileSelection, _ edit: (inout FileSelection) -> Void) {
        var next = shown
        edit(&next)
        guard next != shown else { return }
        selection = next
        pending?.cancel()
        guard next.chosenCount > 0 else { pending = nil; return }
        let id = row.id
        pending = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            let applied = await model.chooseFiles(id, next.payload)
            guard !Task.isCancelled else { return }
            pending = nil
            // Refused (no space, engine gone): the checkboxes go back to what the engine has.
            if !applied { selection = nil }
        }
    }

    /// The engine's per-file progress, every second while the tab shows an unfinished item.
    private func follow() async {
        while !Task.isCancelled {
            guard row.isUnfinished else { return }
            if let list = await model.liveFiles(row.id) {
                live = Dictionary(list.map { ($0.index, $0) }, uniquingKeysWith: { a, _ in a })
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }
}

/// The list itself, also used by the add sheet: checkbox, name (middle-truncated) with its
/// folder beneath, size, and progress or "Skipped".
struct FileChecklist: View {
    let files: [TorrentFile]
    let selection: FileSelection
    let editable: Bool
    var live: [Int: EngineFile] = [:]
    var downloading = false
    let toggle: (Int) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(files.indices, id: \.self) { index in
                    FileLine(file: files[index], chosen: selection.isChosen(index), editable: editable,
                             progress: progress(index), toggle: { toggle(index) })
                    if index < files.count - 1 { Divider().padding(.leading, 26) }
                }
            }
        }
        .frame(minHeight: 120, idealHeight: CGFloat(min(files.count, 9)) * 38, maxHeight: 520)
        .background(.background.secondary, in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
    }

    /// Percent of a chosen file while it downloads; "Skipped" for one left out.
    private func progress(_ index: Int) -> String? {
        guard selection.isChosen(index) else { return "Skipped" }
        guard downloading, let file = live[index], file.length > 0 else { return nil }
        return "\(Int((Double(file.downloaded) / Double(file.length) * 100).rounded(.down)))%"
    }
}

private struct FileLine: View {
    let file: TorrentFile
    let chosen: Bool
    let editable: Bool
    let progress: String?
    let toggle: () -> Void

    /// "Show/S1/e1.mkv" reads as "e1.mkv" in "S1"; the torrent's own folder is left out.
    private var parts: (name: String, folder: String) {
        let inside = TorrentFile.inside(file.path)
        return (inside.last ?? file.path, inside.dropLast().joined(separator: "/"))
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Toggle(isOn: Binding(get: { chosen }, set: { _ in toggle() })) {
                Text("\(parts.name), \(Format.bytes(file.length))")
            }
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(!editable)
            .accessibilityHint(progress ?? "")
            VStack(alignment: .leading, spacing: 1) {
                Text(parts.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(chosen ? .primary : .secondary)
                if !parts.folder.isEmpty {
                    Text(parts.folder)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            .help(file.path)
            .accessibilityHidden(true)
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 1) {
                Text(Format.bytes(file.length))
                    .font(.caption)
                    .foregroundStyle(chosen ? .primary : .secondary)
                if let progress {
                    Text(progress).font(.caption).foregroundStyle(.secondary)
                }
            }
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }
}

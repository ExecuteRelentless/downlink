import AppKit
import SwiftUI
import TorlinkKit

struct FinishedView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.finished.isEmpty {
                ContentUnavailableView {
                    Label("Nothing finished yet", systemImage: "checkmark.circle")
                } description: {
                    Text("Finished downloads land here, ready to open.")
                }
            } else {
                List(model.finished) { row in
                    FinishedRowView(row: row, onDisk: model.exists(row))
                }
                .listStyle(.inset(alternatesRowBackgrounds: false))
            }
        }
        .navigationTitle("Finished")
    }
}

private struct FinishedRowView: View {
    @Environment(AppModel.self) private var model
    let row: FinishedRow
    let onDisk: Bool
    @State private var confirmDelete = false

    private var missing: Bool { !onDisk || row.sharing == .missing }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: missing ? "questionmark.folder" : "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(missing ? Color.secondary : Color.torlink)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(row.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(row.name)
                HStack(spacing: 6) {
                    if let size = row.sizeBytes, size > 0 {
                        Text(Format.bytes(size)).foregroundStyle(.secondary)
                        Text("·").foregroundStyle(.tertiary)
                    }
                    status
                }
                .font(.callout)
                .monospacedDigit()
            }
            Spacer(minLength: 12)
            Button("Open", action: open)
                .disabled(missing)
            Button {
                reveal()
            } label: {
                Label("Show in Finder", systemImage: "magnifyingglass").labelStyle(.iconOnly)
            }
            .help("Show in Finder")
            sharingToggle
            Menu {
                rowMenu
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More actions for \(row.name)")
        }
        .padding(.vertical, 6)
        .contextMenu { rowMenu }
        .confirmationDialog("Delete the files for \u{201C}\(row.name)\u{201D}?", isPresented: $confirmDelete) {
            Button("Delete Files", role: .destructive) { model.deleteFiles(row.id) }
        } message: {
            Text("They are deleted from disk, not moved to the Trash, and the item leaves this list.")
        }
    }

    @ViewBuilder private var status: some View {
        if missing {
            Text("Files not found").foregroundStyle(.orange)
        } else if case .sharing(let peers, let uploaded, _) = row.sharing {
            Text("Sharing · \(peers == 1 ? "1 peer" : "\(peers) peers") · \(Format.bytes(uploaded)) sent this session")
                .foregroundStyle(Color.torlink)
        } else {
            Text("Not sharing").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var sharingToggle: some View {
        if row.isSharing {
            Button("Stop Sharing") { model.stopSharing(row.id) }
        } else {
            Button("Share") { model.share(row.id) }
                .disabled(missing)
                .help("Upload this to other people until you stop it")
        }
    }

    @ViewBuilder private var rowMenu: some View {
        Button("Remove from List") { model.remove(row.id) }
        Button("Delete Files…", role: .destructive) { confirmDelete = true }
            .disabled(missing)
    }

    private func open() {
        switch model.locate(row) {
        case .file(let url): NSWorkspace.shared.open(url)
        case .folder(let url, let media): NSWorkspace.shared.open(media ?? url)
        case .missing: reveal()
        }
    }

    private func reveal() {
        switch model.locate(row) {
        case .file(let url), .folder(let url, _):
            NSWorkspace.shared.activateFileViewerSelecting([url])
        case .missing:
            let dir = URL(fileURLWithPath: row.dir ?? model.settings.downloadDir.path, isDirectory: true)
            NSWorkspace.shared.open(dir)
        }
    }
}

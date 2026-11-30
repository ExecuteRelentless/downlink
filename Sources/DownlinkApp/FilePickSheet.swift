import SwiftUI
import DownlinkKit

/// Which files to download: for a .torrent opened on its own (with where it goes), and for an
/// item added with Choose Files… once its file list is in. Everything starts checked.
struct FilePickSheet: View {
    let pick: FilePick
    @Environment(\.appModel) private var model
    @State private var selection: FileSelection
    @State private var destination: URL?

    init(pick: FilePick) {
        self.pick = pick
        _selection = State(initialValue: FileSelection(lengths: pick.files.map(\.length), selected: nil))
        _destination = State(initialValue: pick.destination)
    }

    private var opened: Bool { if case .torrent = pick.kind { true } else { false } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Choose Files to Download").font(.headline)
                Text(pick.name)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            HStack(alignment: .firstTextBaseline) {
                Text("\(selection.chosenCount) of \(selection.count) files · \(Format.bytes(selection.chosenBytes)) of \(Format.bytes(selection.totalBytes))")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Button("Select All") { selection.selectAll() }
                    .disabled(selection.allChosen)
                Button("Select None") { selection.selectNone() }
                    .disabled(selection.chosenCount == 0)
            }
            .controlSize(.small)
            FileChecklist(files: pick.files, selection: selection, editable: true) { selection.toggle($0) }
            if opened {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Download to:").accessibilityHidden(true)
                    DestinationPicker(destination: $destination)
                }
            }
            HStack {
                Spacer()
                Button(opened ? "Cancel" : "Remove Download", role: .cancel) { model.cancelFilePick() }
                    .keyboardShortcut(.cancelAction)
                Button(opened ? "Add" : "Start") { model.confirmFilePick(selection.payload, to: destination) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selection.chosenCount == 0)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}

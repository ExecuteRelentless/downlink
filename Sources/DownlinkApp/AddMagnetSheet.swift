import AppKit
import SwiftUI
import DownlinkKit

struct AddMagnetSheet: View {
    @Environment(\.appModel) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var destination: URL?

    init(prefill: String) {
        _text = State(initialValue: prefill)
    }

    private var valid: Bool { MagnetInput.isMagnetOrHash(text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add a Magnet Link").font(.headline)
            TextField("magnet:?xt=urn:btih:…", text: $text, axis: .vertical)
                .font(.body.monospaced())
                .lineLimit(3...6)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Magnet link or info hash")
            Text(valid || text.isEmpty
                 ? "A magnet link or a 40-character info hash. You can also drop a .torrent file on the window."
                 : "That doesn't look like a magnet link or info hash.")
                .font(.callout)
                .foregroundStyle(valid || text.isEmpty ? Color.secondary : Color.orange)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Download to:").accessibilityHidden(true)
                DestinationPicker(destination: $destination)
            }
            HStack {
                if model.canPickFiles {
                    Button("Choose Files…") {
                        model.addMagnet(text, to: destination, chooseFiles: true)
                        dismiss()
                    }
                    .disabled(!valid)
                    .help("Get the file list first, then pick what to download")
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add") {
                    model.addMagnet(text, to: destination)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!valid)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    /// The clipboard's text when it holds a magnet link or hash.
    static func clipboardMagnet() -> String? {
        NSPasteboard.general.string(forType: .string).flatMap { MagnetInput.isMagnetOrHash($0) ? $0 : nil }
    }
}

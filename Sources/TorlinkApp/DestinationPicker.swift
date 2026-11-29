import AppKit
import SwiftUI
import TorlinkKit

/// The items every "Download to" menu offers: the default folder, recent folders (those on a
/// drive that isn't connected are disabled), then Choose Folder…. `nil` means the default.
struct DestinationMenuItems: View {
    let onPick: (URL?) -> Void
    @Environment(\.appModel) private var model

    var body: some View {
        Button { onPick(nil) } label: {
            Label("Downloads folder (default)", systemImage: symbol(model.downloadDir))
        }
        ForEach(model.recentDestinations, id: \.self) { url in
            let connected = model.isConnected(url)
            Button { onPick(url) } label: {
                Label(connected ? Destinations.name(url, model) : "\(Destinations.name(url, model)) – not connected",
                      systemImage: symbol(url))
            }
            .disabled(!connected)
        }
        Divider()
        Button("Choose Folder…") {
            if let url = Destinations.chooseFolder(title: "Download To", startingAt: model.downloadDir) { onPick(url) }
        }
    }

    private func symbol(_ url: URL) -> String {
        model.place(url).map { DestinationText.symbol($0.kind) } ?? "folder"
    }
}

/// A pop-up showing the chosen place, with a one-line caption under it.
struct DestinationPicker: View {
    @Binding var destination: URL?
    var showsCaption = true
    @Environment(\.appModel) private var model

    private var shown: URL { destination ?? model.downloadDir }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Menu {
                DestinationMenuItems { picked in
                    destination = picked
                    if let picked { Task { await model.inspect(picked) } }
                }
            } label: {
                Label(destination == nil ? "Downloads folder" : Destinations.name(shown, model),
                      systemImage: model.place(shown).map { DestinationText.symbol($0.kind) } ?? "folder")
            }
            .fixedSize()
            .accessibilityLabel("Download to")
            .accessibilityValue(Destinations.name(shown, model))
            if showsCaption, let caption = model.place(shown).flatMap(DestinationText.caption) {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { await model.inspectPlaces() }
    }
}

enum Destinations {
    /// "Movies on “Elements”", or the folder's name until its drive has been read.
    @MainActor static func name(_ url: URL, _ model: AppModel) -> String {
        model.place(url).map(DestinationText.label) ?? url.lastPathComponent
    }

    @MainActor static func chooseFolder(title: String, startingAt: URL) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = startingAt
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// Holds the Open panel's choice while the panel is up.
@MainActor @Observable
final class DestinationChoice {
    var destination: URL?
}

/// The Open panel's accessory: "Download to:" and the picker.
struct DestinationAccessory: View {
    @Bindable var choice: DestinationChoice

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Download to:")
            DestinationPicker(destination: $choice.destination)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }
}

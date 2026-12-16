import AppKit
import SwiftUI
import DownlinkKit

/// The items every "Download to" menu offers: the default folder, recent folders (those on a
/// drive that isn't connected are disabled), then Choose Folder…. `nil` means the default.
/// Used by Find Torrents' Download button, where picking is the action.
struct DestinationMenuItems: View {
    let onPick: (URL?) -> Void
    @Environment(\.appModel) private var model

    var body: some View {
        Button { onPick(nil) } label: {
            Label("Downloads folder (default)", systemImage: Destinations.symbol(model.downloadDir, model))
        }
        ForEach(model.recentDestinations, id: \.self) { url in
            Button { onPick(url) } label: {
                Label(Destinations.menuName(url, model), systemImage: Destinations.symbol(url, model))
            }
            .disabled(!model.isConnected(url))
        }
        Divider()
        Button("Choose Folder…") {
            if let url = Destinations.chooseFolder(title: "Download To", startingAt: model.downloadDir) { onPick(url) }
        }
    }
}

/// A pop-up button showing the chosen place (checkmarked in its menu), with a one-line
/// caption under it: free space, the online-drive note, or a speed hint.
struct DestinationPicker: View {
    @Binding var destination: URL?
    var defaultLabel: String = "Downloads folder (default)"
    var defaultDirectoryURL: URL? = nil
    @Environment(\.appModel) private var model

    private enum Choice: Hashable { case standard, folder(URL), choose }

    private var normalizedDestination: URL? {
        destination.map { URL(fileURLWithPath: $0.standardizedFileURL.path, isDirectory: true) }
    }

    private var shown: URL { normalizedDestination ?? defaultDirectoryURL ?? model.downloadDir }

    /// Recents, plus a folder just chosen that isn't one yet.
    private var folders: [URL] {
        let recents = model.recentDestinations.map { URL(fileURLWithPath: $0.standardizedFileURL.path, isDirectory: true) }
        guard let dest = normalizedDestination,
              !recents.contains(where: { $0.path == dest.path }) else { return recents }
        return [dest] + recents
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Picker("Download to", selection: Binding(get: { normalizedDestination.map(Choice.folder) ?? .standard }, set: pick)) {
                Label(defaultLabel, systemImage: Destinations.symbol(model.downloadDir, model)).tag(Choice.standard)
                ForEach(folders, id: \.self) { url in
                    Label(Destinations.menuName(url, model), systemImage: Destinations.symbol(url, model))
                        .tag(Choice.folder(url))
                        .disabled(!model.isConnected(url))
                }
                Divider()
                Text("Choose Folder…").tag(Choice.choose)
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(maxWidth: 340, alignment: .leading)
            if let destination, !model.isConnected(destination) {
                let drive = DestinationText.driveName(ofPath: destination.path) ?? destination.lastPathComponent
                Text("\(DestinationText.quoted(drive)) isn't connected.")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if model.isConnected(shown), let caption = model.place(shown).flatMap(DestinationText.caption) {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task {
            await model.inspectPlaces()
            if let destination, model.isConnected(destination) {
                _ = await model.inspect(destination)
            }
        }
    }

    private func pick(_ choice: Choice) {
        switch choice {
        case .standard: destination = nil
        case .folder(let url):
            let normalized = URL(fileURLWithPath: url.standardizedFileURL.path, isDirectory: true)
            destination = normalized
            Task { await model.inspect(normalized) }
        case .choose:
            let start = shown
            // Wait for the menu to dismiss before opening NSOpenPanel so AppKit folder creation
            // and external volume navigation work without menu-tracking conflicts.
            Task { @MainActor in
                await Task.yield()
                guard let url = Destinations.chooseFolder(title: "Download To", startingAt: start) else { return }
                let normalized = URL(fileURLWithPath: url.standardizedFileURL.path, isDirectory: true)
                destination = normalized
                await model.inspect(normalized)
            }
        }
    }
}

enum Destinations {
    /// "Movies on “Elements”", or the folder's name until its drive has been read.
    @MainActor static func name(_ url: URL, _ model: AppModel) -> String {
        if let place = model.place(url) { return DestinationText.label(place) }
        if let drive = DestinationText.driveName(ofPath: url.path) {
            return "\(url.lastPathComponent) on \(DestinationText.quoted(drive))"
        }
        return url.lastPathComponent
    }

    /// `name`, suffixed when its drive isn't connected.
    @MainActor static func menuName(_ url: URL, _ model: AppModel) -> String {
        model.isConnected(url) ? name(url, model) : "\(name(url, model)) – not connected"
    }

    @MainActor static func symbol(_ url: URL, _ model: AppModel) -> String {
        guard model.isConnected(url) else { return "externaldrive.badge.xmark" }
        return model.place(url).map { DestinationText.symbol($0.kind) } ?? "folder"
    }

    @MainActor static func makeFolderPanel(title: String, startingAt: URL) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.resolvesAliases = true
        panel.directoryURL = MusicPath.nearestExistingDirectory(startingAt)
        return panel
    }

    @MainActor static func chooseFolder(title: String, startingAt: URL) -> URL? {
        let panel = makeFolderPanel(title: title, startingAt: startingAt)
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
            Text("Download to:").accessibilityHidden(true)
            DestinationPicker(destination: $choice.destination)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }
}

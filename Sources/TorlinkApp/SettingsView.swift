import AppKit
import SwiftUI
import TorlinkKit

struct SettingsView: View {
    @Environment(\.appModel) private var model

    private func chooseFolder() {
        guard let url = Destinations.chooseFolder(title: "Choose Downloads Folder", startingAt: model.downloadDir) else { return }
        Task { await model.setDownloadDir(url) }
    }

    private var place: DestinationInfo? { model.place(model.downloadDir) }
    private var connected: Bool { model.isConnected(model.downloadDir) }

    var body: some View {
        Form {
            Section {
                LabeledContent("Downloads folder") {
                    HStack(spacing: 8) {
                        Image(systemName: Destinations.symbol(model.downloadDir, model))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(folderLine)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                            .help(model.downloadDir.path(percentEncoded: false))
                        Button("Choose…", action: chooseFolder)
                    }
                }
                Text(caption)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !model.recentDestinations.isEmpty {
                    Button("Clear Recent Folders") { model.clearRecentDestinations() }
                }
            }
            Section {
                Toggle("Keep sharing after a download finishes", isOn: Binding(
                    get: { model.settings.keepSharing },
                    set: { model.setKeepSharing($0) }))
                Text("When this is off, each download stops sharing within about 30 seconds of finishing. You can still share a finished item yourself.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Label(PrivacyNote.exposure, systemImage: "exclamationmark.shield")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section {
                @Bindable var model = model
                Toggle("Show transfer speeds on the Dock icon", isOn: $model.dockBadge)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .task { await model.inspectPlaces() }
    }

    /// "Movies on “Elements” · 412 GB free", or "Downloads/torlink · 212 GB free".
    private var folderLine: String {
        guard connected, let place else {
            return DestinationText.homeRelative(model.downloadDir.path, home: model.environment.home)
        }
        return [DestinationText.label(place), DestinationText.free(place)].compactMap { $0 }.joined(separator: " · ")
    }

    private var caption: String {
        DestinationText.settingsCaption(place, connected: connected, dir: model.downloadDir,
                                        fallback: model.environment.defaultDownloadDir, home: model.environment.home)
    }
}

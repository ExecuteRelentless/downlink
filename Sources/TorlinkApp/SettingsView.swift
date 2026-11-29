import AppKit
import SwiftUI
import TorlinkKit

struct SettingsView: View {
    @Environment(\.appModel) private var model

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose Downloads Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = model.downloadDir
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.setDownloadDir(url) }
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Downloads folder") {
                    HStack(spacing: 8) {
                        Text(model.downloadDir.path(percentEncoded: false).replacingOccurrences(
                            of: FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false), with: "~/"))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button("Choose…", action: chooseFolder)
                    }
                }
                Text("New downloads go here. Items already in your list keep their own folder.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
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
    }
}

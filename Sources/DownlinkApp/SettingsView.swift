import AppKit
import SwiftUI
import DownlinkKit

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
                Toggle("Play a sound when a download finishes", isOn: $model.completionSound)
            }
            MusicSettingsSection()
            AppUpdateSection()
            EngineSection()
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .task { await model.inspectPlaces() }
    }

    /// "Movies on “Elements” · 412 GB free", or "Downloads/Downlink · 212 GB free".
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

/// Which torlink runs, a manual update check, the way back to the built-in engine, and the
/// licences of everything bundled.
private struct EngineSection: View {
    @Environment(\.appModel) private var model
    @State private var checking = false
    @State private var checked = false

    private var tools: Tools? { if case .ready(let tools) = model.toolPhase { tools } else { nil } }
    private var updated: Bool { model.activeEngine?.origin == .update }

    var body: some View {
        Section {
            LabeledContent("Download engine") {
                Text(versionLine).foregroundStyle(.secondary).textSelection(.enabled)
            }
            HStack(spacing: 8) {
                Button(checking ? "Checking…" : "Check Now") {
                    checking = true
                    Task {
                        await model.checkForUpdate(force: true)
                        checking = false
                        checked = true
                    }
                }
                .disabled(checking || tools == nil || model.environment.developerOverride)
                if updated {
                    Button("Revert to Built-In") { Task { await model.revertToBuiltIn() } }
                        .disabled(model.updatePhase == .running)
                        .help("Delete the downloaded torlink and use the one that came with the app")
                }
                Spacer()
                if let notices = model.acknowledgements {
                    Button("Acknowledgements") { NSWorkspace.shared.open(notices) }
                        .help("Licences of Node.js, npm and every package torlink uses")
                }
            }
            if let caption {
                Text(caption)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// "torlink 1.12.0 (updated) · Node 24.22.3".
    private var versionLine: String {
        guard let tools else { return "Not running" }
        let origin = model.environment.developerOverride ? " (developer)" : updated ? " (updated)" : ""
        return "torlink \(tools.torlnkVersion)\(origin) · Node \(tools.nodeVersion)"
    }

    private var caption: String? {
        if model.environment.developerOverride { return "DOWNLINK_ENGINE is set, so updates are off." }
        guard checked, !checking else { return nil }
        if let offer = model.availableUpdate {
            return "torlink \(offer) is available. Use the button in the toolbar to update."
        }
        if let upcoming = model.upcomingTorlnk {
            return "torlink \(upcoming) is out. It arrives with the next Downlink update."
        }
        return "No newer torlink was found."
    }
}

private struct MusicSettingsSection: View {
    @Environment(\.appModel) private var model
    @State private var checking = false
    @State private var checked = false

    var body: some View {
        @Bindable var music = model.music
        Section {
            Picker("Music format", selection: $music.format) {
                Text("M4A (AAC, no re-encode when possible)").tag(MusicFormat.m4a)
                Text("MP3 (320 kbps VBR)").tag(MusicFormat.mp3)
            }
            Text("Music saves single tracks in Music/, and playlists, albums, or artists into their own folder inside Music/.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            LabeledContent("Music tools") {
                Text(toolsLine)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            HStack(spacing: 8) {
                Button(checking ? "Checking…" : "Check yt-dlp") {
                    checking = true
                    Task {
                        await music.checkYtDlpUpdate(force: true)
                        checking = false
                        checked = true
                    }
                }
                .disabled(checking || music.tools == nil || model.environment.ytDlpDeveloperOverride || music.ytDlpUpdatePhase == .running)
                if let offer = music.availableYtDlpUpdate {
                    Button(music.ytDlpUpdatePhase == .running ? "Updating…" : "Update yt-dlp (\(offer.version.description))") {
                        Task { await music.runYtDlpUpdate() }
                    }
                    .disabled(music.ytDlpUpdatePhase == .running)
                }
                if music.activeYtDlpOrigin == .update {
                    Button("Revert to Built-In") {
                        Task { await music.revertYtDlpToBuiltIn() }
                    }
                    .disabled(music.ytDlpUpdatePhase == .running || music.hasActiveWorkers)
                }
            }
            if let statusLine {
                Text(statusLine)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var toolsLine: String {
        guard let tools = model.music.tools else { return "Not available" }
        let ytdlp = tools.ytDlpVersion.map(\.description) ?? "unknown"
        let origin = model.environment.ytDlpDeveloperOverride ? " (developer)" : model.music.activeYtDlpOrigin == .update ? " (updated)" : ""
        let ff = tools.ffmpegVersion ?? "unknown"
        return "yt-dlp \(ytdlp)\(origin) · FFmpeg \(ff)"
    }

    private var statusLine: String? {
        if model.environment.ytDlpDeveloperOverride { return "DOWNLINK_YTDLP is set, so yt-dlp updates are off." }
        switch model.music.ytDlpUpdatePhase {
        case .running: return "Downloading and checking yt-dlp…"
        case .failed(let msg): return "yt-dlp update failed: \(msg)"
        case .rejected(let reason): return "That yt-dlp update failed self-test (\(reason)) and was kept out."
        case .idle: break
        }
        if model.music.activeYtDlpOrigin == .update && model.music.hasActiveWorkers {
            return "Finish or cancel active music downloads before reverting yt-dlp."
        }
        guard checked, !checking else { return nil }
        if let offer = model.music.availableYtDlpUpdate {
            return "yt-dlp \(offer.version) is available."
        }
        return "yt-dlp is up to date."
    }
}

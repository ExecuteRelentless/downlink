import SwiftUI
import DownlinkKit

/// Spotify link importer embedded in the main window, matching `SearchView` and Transmission-style restraint.
struct MusicView: View {
    @Environment(\.appModel) private var model
    @Environment(\.windowState) private var ui
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var fieldFocused: Bool
    @State private var selectedTrackIDs: Set<String> = []

    var body: some View {
        @Bindable var music = model.music
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    SpotifyLinkField(
                        text: $music.linkInput,
                        focused: $fieldFocused,
                        isLoading: music.fetchPhase == .loading,
                        onSubmit: { Task { await music.submitLink() } },
                        onCancel: { music.cancelFetch() }
                    )
                    Button("Fetch") {
                        Task { await music.submitLink() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(music.linkInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || music.fetchPhase == .loading)
                }

                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("Download to:")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        DestinationPicker(
                            destination: $music.destination,
                            defaultLabel: "Music folder (default)",
                            defaultDirectoryURL: model.defaultMusicDir
                        )
                    }
                    Spacer(minLength: 0)
                }
                Text("Download only music you have the rights to.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Divider()

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.18), value: phaseTag)
        }
        .onAppear {
            fieldFocused = true
            syncSelection(for: model.music.fetchPhase)
        }
        .onChange(of: model.music.fetchPhase) { _, phase in
            syncSelection(for: phase)
        }
    }

    private var phaseTag: String {
        switch model.music.fetchPhase {
        case .idle: "idle"
        case .loading: "loading"
        case .loaded(let c): "loaded-\(c.id)-\(c.tracks.count)"
        case .failed: "failed"
        }
    }

    private func syncSelection(for phase: MusicFetchPhase) {
        if case .loaded(let collection) = phase {
            selectedTrackIDs = Set(collection.tracks.map(\.id))
        } else {
            selectedTrackIDs = []
        }
    }

    @ViewBuilder private var content: some View {
        switch model.music.fetchPhase {
        case .idle:
            ContentUnavailableView {
                Label("Download music from Spotify", systemImage: "music.note.list")
            } description: {
                Text("Paste a Spotify track, album, playlist, or artist link above and press Return.")
            }
        case .loading:
            VStack(spacing: 10) {
                ProgressView()
                Text("Reading Spotify track list…")
                    .foregroundStyle(.secondary)
                Button("Cancel") { model.music.cancelFetch() }
                    .buttonStyle(.link)
                    .keyboardShortcut(.cancelAction)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn't read Spotify link", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
                    .font(.callout)
                    .lineLimit(4)
            } actions: {
                Button("Try Again") { Task { await model.music.submitLink() } }
            }
        case .loaded(let collection):
            if collection.tracks.isEmpty {
                ContentUnavailableView {
                    Label("No tracks found", systemImage: "music.note")
                } description: {
                    Text("This Spotify link didn't return any downloadable tracks.")
                }
            } else {
                CollectionLoadedView(
                    collection: collection,
                    selectedTrackIDs: $selectedTrackIDs
                )
            }
        }
    }
}

private struct CollectionLoadedView: View {
    let collection: SpotifyCollection
    @Binding var selectedTrackIDs: Set<String>
    @Environment(\.appModel) private var model
    @Environment(\.windowState) private var ui

    private var selectedTracks: [SpotifyTrack] {
        collection.tracks.filter { selectedTrackIDs.contains($0.id) }
    }

    private var allSelected: Bool {
        !collection.tracks.isEmpty && selectedTrackIDs.count == collection.tracks.count
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(.background.secondary)

            if let warning = collection.warning {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle").foregroundStyle(.orange)
                    Text(warning).font(.callout).foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 6)
                .background(.orange.opacity(0.08))
            }

            Divider()

            List {
                ForEach(Array(collection.tracks.enumerated()), id: \.element.id) { index, track in
                    SpotifyTrackRow(
                        index: index + 1,
                        track: track,
                        showArtwork: collection.kind == .playlist || collection.kind == .artist,
                        selected: Binding(
                            get: { selectedTrackIDs.contains(track.id) },
                            set: { on in
                                if on { selectedTrackIDs.insert(track.id) } else { selectedTrackIDs.remove(track.id) }
                            }
                        )
                    )
                }
            }
            .listStyle(.inset)
            .alternatingRowBackgrounds(.enabled)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            CoverArtView(url: collection.coverArtURL, size: 56)

            VStack(alignment: .leading, spacing: 3) {
                Text(collection.title)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(collection.title)
                HStack(spacing: 6) {
                    if !collection.subtitle.isEmpty {
                        Text(collection.subtitle)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text("·").foregroundStyle(.tertiary)
                    }
                    let count = collection.tracks.count
                    Text("\(count.formatted()) \(count == 1 ? "track" : "tracks")")
                        .monospacedDigit()
                        .fixedSize()
                    Text("·").foregroundStyle(.tertiary)
                    Text(model.music.format.rawValue.uppercased())
                        .fixedSize()
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                if collection.tracks.count > 1 {
                    Button(allSelected ? "Select None" : "Select All") {
                        if allSelected {
                            selectedTrackIDs.removeAll()
                        } else {
                            selectedTrackIDs = Set(collection.tracks.map(\.id))
                        }
                    }
                    .controlSize(.small)
                }

                Button {
                    let tracks = selectedTracks
                    let chosenDestination = model.music.destination
                    Task {
                        if await model.downloadMusic(tracks, collection: collection, to: chosenDestination) {
                            ui.mainMode = .transfers
                        }
                    }
                } label: {
                    let count = selectedTracks.count
                    let label = count == 1 ? "Download Track" : "Download \(count.formatted()) Tracks"
                    Text(label)
                }
                .buttonStyle(PressScaleProminentStyle())
                .disabled(selectedTracks.isEmpty || model.music.tools == nil)
                .help(model.music.tools == nil ? "Music tools (yt-dlp / ffmpeg) aren't available in this build" : "Queue selected tracks")
            }
            .fixedSize()
        }
    }
}

private struct SpotifyTrackRow: View {
    let index: Int
    let track: SpotifyTrack
    let showArtwork: Bool
    @Binding var selected: Bool

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: $selected)
                .toggleStyle(.checkbox)
                .labelsHidden()
                .accessibilityLabel("Select \(track.title)")

            Text("\(track.trackNumber ?? index)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 24, alignment: .trailing)
                .fixedSize()

            if showArtwork {
                CoverArtView(url: track.coverArtURL, size: 28)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(track.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(track.title)
                let subtitleLine = track.album.flatMap { $0.isEmpty ? nil : "\(track.artistDisplay) · \($0)" } ?? track.artistDisplay
                Text(subtitleLine)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(subtitleLine)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            Text(formatDuration(track.durationMs))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        .padding(.vertical, 3)
    }

    private func formatDuration(_ ms: Int) -> String {
        let total = max(0, ms / 1000)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct SpotifyLinkField: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    var isLoading: Bool
    var onSubmit: () -> Void
    var onCancel: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "music.note")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Paste a Spotify link (track, album, playlist, or artist)", text: $text)
                .textFieldStyle(.plain)
                .font(.title3)
                .focused(focused)
                .onSubmit(onSubmit)
                .accessibilityLabel("Spotify link")
            if isLoading {
                Button("Cancel", action: onCancel)
                    .buttonStyle(.link)
                    .controlSize(.small)
            } else if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear link")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(focused.wrappedValue ? Color.downlink.opacity(0.6) : Color.primary.opacity(0.08))
        }
    }
}

/// Fixed-dimension cover artwork with calm fallback so missing or slow images cause zero layout shift.
struct CoverArtView: View {
    let url: URL?
    let size: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size >= 32 ? 6 : 3, style: .continuous)
        Group {
            if let url {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        placeholder
                    }
                }
                .id(url)
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5) }
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        ZStack {
            Color.primary.opacity(0.06)
            Image(systemName: "music.note")
                .font(.system(size: max(9, size * 0.45), weight: .medium))
                .foregroundStyle(.secondary)
        }
    }
}

/// Emil-style subtle press scale feedback (`scale(0.97)` on press, opacity under Reduce Motion).
private struct PressScaleProminentStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(.white)
            .background(Color.downlink.opacity(isEnabled ? 1 : 0.4), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? 0.97 : 1))
            .opacity(reduceMotion && configuration.isPressed ? 0.78 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

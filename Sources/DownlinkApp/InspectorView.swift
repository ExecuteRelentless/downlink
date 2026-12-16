import SwiftUI
import DownlinkKit

/// The floating Transfer Inspector: follows the main window's selection.
struct InspectorView: View {
    @Environment(\.appModel) private var model
    @Environment(\.windowState) private var ui

    var body: some View {
        @Bindable var ui = ui
        let rows = ui.selectedRows(model)
        VStack(alignment: .leading, spacing: 12) {
            InspectorHeader(rows: rows)
            if rows.count == 1 {
                Picker("Section", selection: $ui.inspectorTab) {
                    Label("General", systemImage: "info.circle").tag(InspectorTab.general)
                    Label("Activity", systemImage: "waveform.path.ecg").tag(InspectorTab.activity)
                    if !rows[0].isMusic {
                        Label("Files", systemImage: "list.bullet").tag(InspectorTab.files)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            if !rows.isEmpty {
                Divider()
                Group {
                    if rows.count > 1 {
                        SummaryFields(rows: rows)
                    } else if let music = rows[0].music {
                        switch ui.inspectorTab {
                        case .general, .files: MusicGeneralFields(row: rows[0], music: music)
                        case .activity: MusicActivityFields(row: rows[0], music: music)
                        }
                    } else {
                        switch ui.inspectorTab {
                        case .general: GeneralFields(row: rows[0])
                        case .activity: ActivityFields(row: rows[0])
                        // A fresh tab per item: its pending checkboxes and progress are that item's.
                        case .files: FilesFields(row: rows[0]).id(rows[0].id)
                        }
                    }
                }
                .font(.callout)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(width: 300)
        .frame(minHeight: 200, alignment: .top)
        .monospacedDigit()
        .onAppear { ui.inspectorOpen = true }
        .onDisappear { ui.inspectorOpen = false }
    }
}

private struct InspectorHeader: View {
    let rows: [TransferRow]

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if rows.count == 1 {
                if let music = rows[0].music {
                    CoverArtView(url: music.coverArtURL, size: 32)
                } else {
                    FileIcon(name: rows[0].name, size: 32, caution: rows[0].needsAttention)
                }
            } else {
                Image(systemName: rows.isEmpty ? "tray" : "square.stack")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                if !rows.isEmpty {
                    Text(Format.bytes(rows.totalSize))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var title: String {
        switch rows.count {
        case 0: "No transfers selected"
        case 1: rows[0].name
        default: "\(rows.count) transfers selected"
        }
    }
}

/// Label on the left, value on the right, in one aligned column.
private struct Field<Value: View>: View {
    let label: String
    @ViewBuilder let value: () -> Value

    init(_ label: String, @ViewBuilder value: @escaping () -> Value) {
        self.label = label
        self.value = value
    }

    var body: some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(label)
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            value()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct GeneralFields: View {
    let row: TransferRow
    @Environment(\.appModel) private var model
    @Environment(\.windowState) private var ui

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            Field("Name") { Text(row.name).textSelection(.enabled).lineLimit(3) }
            Field("Size") { Text(TransferText.sizeField(row)) }
            Field("Where") {
                let place = model.whereLine(row)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if let place {
                        Image(systemName: place.symbol)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    Text((place?.text ?? Self.abbreviated(model.folder(for: row)))
                         + (row.placement?.connected == false ? " (not connected)" : ""))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Button { ui.reveal(row, model) } label: {
                        Image(systemName: "magnifyingglass.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .help("Show in Finder")
                    .accessibilityLabel("Show in Finder")
                }
            }
            Field("Info Hash") {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(row.id)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    CopyButton(label: "Copy info hash") { ui.copy([row.id]) }
                }
            }
            Field("Magnet Link") {
                Button("Copy") { ui.copy([MainWindowState.magnet(row)]) }
                    .controlSize(.small)
                    .accessibilityLabel("Copy magnet link")
            }
            if let added = row.addedAt {
                Field("Added") { Text(added, format: .dateTime) }
            }
            if let completed = row.completedAt {
                Field("Completed") { Text(completed, format: .dateTime) }
            }
            if let error = row.error {
                Field("Error") { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }
        }
        .task(id: row.placement?.requestedDir) {
            if let dir = row.placement?.requestedDir { await model.inspect(URL(fileURLWithPath: dir, isDirectory: true)) }
        }
    }

    static func abbreviated(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        let path = url.path(percentEncoded: false)
        return path.hasPrefix(home) ? "~/" + path.dropFirst(home.count) : path
    }
}

private struct ActivityFields: View {
    let row: TransferRow

    private var downloading: Bool { [.downloading, .queued, .paused, .failed, .unknown].contains(row.state) }

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            Field("State") { Text(row.state.title) }
            Field("Progress") {
                HStack(spacing: 8) {
                    Text("\(row.progress)%")
                    ProgressBar(fraction: row.barFraction, fill: row.barColor, height: 8)
                }
            }
            Field("Downloaded") { Text(TransferText.downloadedAmount(row)) }
            if downloading {
                Field("Download Speed") { Text(Format.rate(row.downSpeed)) }
            }
            Field("Peers") { Text(String(row.peers)) }
            if downloading {
                Field("Time Remaining") { Text(row.eta.map { Format.eta($0) } ?? "Unknown") }
            }
            Field("Uploaded") { Text("\(Format.bytes(row.uploaded)) this session") }
            Field("Upload Speed") { Text(Format.rate(row.upSpeed)) }
        }
    }
}

/// Several transfers: only what adds up.
private struct SummaryFields: View {
    let rows: [TransferRow]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            Field("Size") { Text(Format.bytes(rows.totalSize)) }
            Field("Download Speed") { Text(Format.rate(TransferList.totals(rows, uploadRate: 0).download)) }
            Field("Upload Speed") { Text(Format.rate(rows.reduce(0) { $0 + $1.upSpeed })) }
            Field("Uploaded") { Text("\(Format.bytes(rows.reduce(0) { $0 + $1.uploaded })) this session") }
        }
    }
}

private struct CopyButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: "doc.on.doc") }
            .buttonStyle(.borderless)
            .help(label)
            .accessibilityLabel(label)
    }
}

private extension [TransferRow] {
    var totalSize: Int64 { reduce(0) { $0 + Swift.max($1.totalBytes ?? 0, 0) } }
}

extension TransferState {
    var title: String {
        switch self {
        case .downloading: "Downloading"
        case .queued: "Waiting to download"
        case .paused: "Paused"
        case .failed: "Error"
        case .seeding: "Sharing"
        case .finished: "Finished, not sharing"
        case .missing: "Files not found"
        case .unknown: "Working"
        }
    }
}

private struct MusicGeneralFields: View {
    let row: TransferRow
    let music: MusicRowMeta
    @Environment(\.appModel) private var model
    @Environment(\.windowState) private var ui

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            Field("Title") { Text(row.name).textSelection(.enabled).lineLimit(3) }
            Field("Artist") { Text(music.artist).textSelection(.enabled).lineLimit(2) }
            if let album = music.album {
                Field("Album") { Text(album).textSelection(.enabled).lineLimit(2) }
            }
            if let trackNumber = music.trackNumber {
                Field("Track") { Text(String(trackNumber)) }
            }
            if let year = music.year {
                Field("Year") { Text(String(year)) }
            }
            Field("Format") { Text(music.format.title) }
            if let bytes = row.totalBytes, bytes > 0 {
                Field("Size") { Text(Format.bytes(bytes)) }
            }
            Field("Where") {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(GeneralFields.abbreviated(model.folder(for: row)))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Button { ui.reveal(row, model) } label: {
                        Image(systemName: "magnifyingglass.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .help("Show in Finder")
                    .accessibilityLabel("Show in Finder")
                }
            }
            if let ytURL = music.youtubeURL {
                Field("Match") {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(music.youtubeTitle ?? ytURL)
                            .lineLimit(2)
                            .truncationMode(.tail)
                            .textSelection(.enabled)
                        CopyButton(label: "Copy YouTube URL") { ui.copy([ytURL]) }
                    }
                }
            }
            if let added = row.addedAt {
                Field("Added") { Text(added, format: .dateTime) }
            }
            if let completed = row.completedAt {
                Field("Completed") { Text(completed, format: .dateTime) }
            }
            if let error = row.error {
                Field("Status") {
                    Text(error)
                        .foregroundStyle(.red)
                        .lineLimit(6)
                        .textSelection(.enabled)
                }
            }
        }
    }
}

private struct MusicActivityFields: View {
    let row: TransferRow
    let music: MusicRowMeta

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            Field("State") { Text(TransferText.statusLine(row)) }
            Field("Progress") {
                HStack(spacing: 8) {
                    Text("\(row.progress)%")
                    ProgressBar(fraction: row.barFraction, fill: row.barColor, height: 8)
                }
            }
            Field("Format") { Text(music.format.title) }
        }
    }
}

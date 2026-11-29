import SwiftUI
import TorlinkKit

struct DownloadsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.downloads.isEmpty {
                ContentUnavailableView {
                    Label("Nothing downloading", systemImage: "arrow.down.circle")
                } description: {
                    Text("Find something in Search and choose Download, or paste a magnet link.")
                }
            } else {
                List {
                    ForEach(model.downloads) { row in
                        DownloadRowView(row: row)
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: false))
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if model.showRecoveredBanner { RecoveredBanner() }
        }
        .navigationTitle("Downloads")
    }
}

private struct RecoveredBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "arrow.uturn.backward.circle").foregroundStyle(.orange)
            Text("Torlink didn't shut down cleanly last time, so every download is paused. Resume the ones you want.")
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Dismiss") { model.showRecoveredBanner = false }
                .buttonStyle(.link)
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.orange.opacity(0.10))
        .overlay(alignment: .bottom) { Divider() }
    }
}

struct DownloadRowView: View {
    @Environment(AppModel.self) private var model
    let row: DownloadRow
    @State private var confirmDelete = false

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 7) {
                Text(row.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(row.name)
                ProgressBar(fraction: row.fraction, fill: barColor)
                Text(row.detail)
                    .font(.callout)
                    .foregroundStyle(row.status == .failed ? Color.red : Color.secondary)
                    .monospacedDigit()
                    .lineLimit(2)
            }
            primaryButton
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
        .padding(.vertical, 8)
        .contextMenu { rowMenu }
        .confirmationDialog("Delete \u{201C}\(row.name)\u{201D} and its files?", isPresented: $confirmDelete) {
            Button("Remove and Delete Files", role: .destructive) { model.deleteFiles(row.id) }
        } message: {
            Text("The partly downloaded files are deleted from disk. This can't be undone.")
        }
    }

    private var barColor: Color {
        switch row.status {
        case .failed: .red
        case .paused, .queued: .secondary
        default: .torlink
        }
    }

    @ViewBuilder private var primaryButton: some View {
        switch row.status {
        case .failed:
            Button("Retry") { model.retry(row) }
                .disabled(row.magnet == nil)
        case .paused:
            Button { model.resume(row.id) } label: {
                Label("Resume", systemImage: "play.fill").labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help("Resume")
        default:
            Button { model.pause(row.id) } label: {
                Label("Pause", systemImage: "pause.fill").labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help("Pause")
        }
    }

    @ViewBuilder private var rowMenu: some View {
        Button("Remove") { model.remove(row.id) }
        Button("Remove and Delete Files…", role: .destructive) { confirmDelete = true }
    }
}

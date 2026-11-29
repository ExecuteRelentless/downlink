import SwiftUI
import TorlinkKit

struct DownloadsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// With Reduce Motion a finished row leaves at once instead of lingering on its checkmark.
    private var rows: [DownloadRow] {
        reduceMotion ? model.downloads.filter { $0.status != .completed } : model.downloads
    }

    var body: some View {
        Group {
            if rows.isEmpty {
                ContentUnavailableView {
                    Label("Nothing downloading", systemImage: "arrow.down.circle")
                } description: {
                    Text("Find something in Search and choose Download, or paste a magnet link.")
                }
            } else {
                List {
                    ForEach(rows) { row in
                        DownloadRowView(row: row)
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: false))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: rows.map(\.id))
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
            ZStack {
                if row.status == .completed {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color.torlink)
                        .transition(.opacity)
                        .accessibilityLabel("Finished")
                } else {
                    primaryButton.transition(.opacity)
                }
            }
            .frame(minWidth: 28)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25).delay(0.35), value: row.status)
            Menu {
                rowMenu
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More actions for \(row.name)")
            .disabled(row.status == .completed)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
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

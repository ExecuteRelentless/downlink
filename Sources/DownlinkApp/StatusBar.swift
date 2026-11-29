import SwiftUI
import DownlinkKit

/// The bottom strip: quick settings, whether anything uploads, the IP note, the count and
/// the two global rates.
struct StatusBar: View {
    /// Rows the filter bar and field let through.
    let shown: Int
    @Environment(\.appModel) private var model
    @Environment(\.openSettings) private var openSettings
    @State private var showSharing = false
    @State private var showPrivacy = false

    var body: some View {
        HStack(spacing: 10) {
            quickSettings
            sharing
            privacy
            Spacer(minLength: 8)
            Text(countText)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            RateField(symbol: "arrow.down", rate: model.totals.download, label: "Download speed")
            RateField(symbol: "arrow.up", rate: model.totals.upload, label: "Upload speed")
        }
        .font(.system(size: 11))
        .monospacedDigit()
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var countText: String {
        if model.enginePhase == .starting { return "Starting the download engine…" }
        let total = model.transfers.count
        let noun = total == 1 ? "transfer" : "transfers"
        return shown == total ? "\(total) \(noun)" : "\(shown) of \(total) \(noun)"
    }

    private var quickSettings: some View {
        Menu {
            Toggle("Keep Sharing After Downloads Finish", isOn: Binding(
                get: { model.settings.keepSharing },
                set: { model.setKeepSharing($0) }))
            Button("Stop All Sharing") { model.stopAllSharing() }
                .disabled(model.sharingCount == 0)
            Menu("Pause Downloads on Drive") {
                ForEach(model.activeDrives, id: \.self) { drive in
                    Button(drive.name) { model.pauseDownloads(on: drive) }
                }
            }
            .disabled(model.activeDrives.isEmpty)
            Divider()
            Button("Show Downloads Folder") { NSWorkspace.shared.open(model.downloadDir) }
            Button("Settings…") { openSettings() }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Quick settings")
        .accessibilityLabel("Quick settings")
    }

    @ViewBuilder private var sharing: some View {
        if model.sharingCount > 0 {
            Button { showSharing.toggle() } label: {
                Label("Sharing \(model.sharingCount)", systemImage: "arrow.up.circle.fill")
                    .foregroundStyle(Color(nsColor: .systemGreen))
            }
            .buttonStyle(.borderless)
            .help("Sharing \(itemCount) with other people")
            .popover(isPresented: $showSharing, arrowEdge: .top) {
                HStack(spacing: 12) {
                    Text(sharingSummary).monospacedDigit()
                    Button("Stop All") {
                        model.stopAllSharing()
                        showSharing = false
                    }
                }
                .font(.callout)
                .padding(12)
            }
        } else {
            Label("Not sharing", systemImage: "arrow.up.circle")
                .foregroundStyle(.secondary)
        }
    }

    private var itemCount: String { model.sharingCount == 1 ? "1 item" : "\(model.sharingCount) items" }

    private var sharingSummary: String {
        "Sharing \(itemCount) · \(Format.rate(model.uploadRate))"
    }

    private var privacy: some View {
        Button { showPrivacy.toggle() } label: {
            Image(systemName: "exclamationmark.shield")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help("About your IP address")
        .accessibilityLabel("About your IP address")
        .popover(isPresented: $showPrivacy, arrowEdge: .top) { PrivacyNote().padding(14) }
    }
}

/// The two sentences about exposure, shared by the status bar popover.
struct PrivacyNote: View {
    static let exposure = "People you download from can see your IP address."

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(Self.exposure).fontWeight(.medium)
            Text("A VPN hides it. torlink can bind to a VPN interface from the terminal (`torlnk --interface`); this app doesn't set that up.")
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .frame(width: 280, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct RateField: View {
    let symbol: String
    let rate: Double
    let label: String

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).foregroundStyle(.secondary)
            Text(Format.rate(rate))
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(width: 64)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(Format.rate(rate))
    }
}

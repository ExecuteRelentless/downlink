import SwiftUI
import TorlinkKit

/// Always visible: whether anything is uploading right now, and what that exposes.
struct FooterBar: View {
    @Environment(AppModel.self) private var model
    @State private var showPrivacy = false

    var body: some View {
        HStack(spacing: 10) {
            if model.sharingCount > 0 {
                Image(systemName: "arrow.up.circle.fill")
                    .foregroundStyle(Color.torlink)
                    .accessibilityHidden(true)
                Text(sharingText).monospacedDigit()
                Button("Stop All") { model.stopAllSharing() }
                    .controlSize(.small)
            } else {
                Image(systemName: "arrow.up.circle")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("Not sharing").foregroundStyle(.secondary)
            }
            Spacer(minLength: 16)
            Text("People you download from can see your IP address.")
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Button {
                showPrivacy.toggle()
            } label: {
                Image(systemName: "info.circle")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("About your IP address")
            .popover(isPresented: $showPrivacy, arrowEdge: .top) {
                Text("A VPN hides it. torlink can bind to a VPN interface from the terminal (`torlnk --interface`); this app doesn't set that up.")
                    .frame(width: 280, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(14)
            }
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var sharingText: String {
        let items = model.sharingCount == 1 ? "1 item" : "\(model.sharingCount) items"
        let rate = Format.speed(model.uploadRate)
        return rate.isEmpty ? "Sharing \(items)" : "Sharing \(items) · \(rate)"
    }
}

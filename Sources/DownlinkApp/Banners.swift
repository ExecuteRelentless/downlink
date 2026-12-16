import SwiftUI
import DownlinkKit

/// The strips between the filter bar and the list.
struct Banners: View {
    @Environment(\.appModel) private var model

    var body: some View {
        if let notice = model.fallbackNotice {
            FallbackBanner(notice: notice) { model.fallbackNotice = nil }
        }
        if let ytNotice = model.music.ytDlpFallbackNotice {
            FallbackBanner(notice: ytNotice) { model.music.dismissYtDlpFallbackNotice() }
        }
        if model.showRecoveredBanner { RecoveredBanner() }
        ForEach(Array(model.disconnectedDrives.enumerated()), id: \.offset) { _, drive in
            DriveAwayBanner(name: drive.name, paused: drive.paused)
        }
        if let version = model.untestedTorlnk {
            Text("Untested torlink version \(version.description): newer than this app was built for. It still runs; report anything odd.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .padding(.horizontal, 12)
                .background(.yellow.opacity(0.12))
                .overlay(alignment: .bottom) { Divider() }
        }
    }
}

private struct RecoveredBanner: View {
    @Environment(\.appModel) private var model

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "arrow.uturn.backward.circle").foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text("Downlink didn't shut down cleanly last time, so every download is paused. Resume the ones you want.")
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Dismiss") { model.showRecoveredBanner = false }
                .buttonStyle(.link)
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.orange.opacity(0.10))
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// An updated torlink failed to start and the app went back to an older one.
private struct FallbackBanner: View {
    let notice: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "arrow.uturn.backward.circle").foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(notice + " It won't be offered again.")
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Dismiss", action: onDismiss)
                .buttonStyle(.link)
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.orange.opacity(0.10))
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// One per drive that went away with downloads on it; gone when it comes back.
private struct DriveAwayBanner: View {
    let name: String
    let paused: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "externaldrive.badge.xmark").foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("\(DestinationText.quoted(name)) isn't connected. \(paused == 1 ? "1 download is" : "\(paused) downloads are") paused and will carry on when it's back.")
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.background.secondary)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
    }
}

/// The result of the last action, when it needs saying ("Already in your list").
struct NoticeBar: View {
    @Environment(\.appModel) private var model

    var body: some View {
        if let notice = model.notice {
            HStack(spacing: 8) {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(notice).lineLimit(2)
                Spacer()
                Button("OK") { model.notice = nil }.buttonStyle(.link)
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
            .task(id: notice) {
                try? await Task.sleep(for: .seconds(5))
                if model.notice == notice { model.notice = nil }
            }
        }
    }
}

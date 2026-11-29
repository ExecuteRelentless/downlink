import SwiftUI
import DownlinkKit

/// A quiet toolbar offer when npm has a newer torlink. New search sources arrive this way.
/// The app installs it beside its built-in engine, checks it, and only then switches.
struct UpdateButton: View {
    @Environment(\.appModel) private var model
    let version: SemVer
    @State private var open = false

    private var current: SemVer? {
        if case .ready(let tools) = model.toolPhase { tools.torlnkVersion } else { nil }
    }

    var body: some View {
        Button {
            open.toggle()
        } label: {
            Label("torlink \(version.description) is available", systemImage: "arrow.down.app")
                .labelStyle(.titleAndIcon)
        }
        .help("A newer torlink is available")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                Text("torlink \(version.description) is available").font(.headline)
                phase
            }
            .font(.callout)
            .frame(width: 340, alignment: .leading)
            .padding(16)
        }
    }

    @ViewBuilder private var phase: some View {
        switch model.updatePhase {
        case .idle:
            Text("Updates bring new and fixed search sources. Downlink checks the new version before it switches, and keeps the one it has if anything goes wrong. Downloads pick up where they were.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if EngineResolver.isUntested(version) {
                Label("A new major version: this copy of Downlink hasn't been tried with it.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Not Now") { open = false }
                Button("Update") { Task { await model.runUpdate() } }
                    .keyboardShortcut(.defaultAction)
            }
        case .running:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Downloading and checking torlink \(version.description)…").foregroundStyle(.secondary)
            }
            Text("This can take a minute. You can keep using Downlink.")
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { model.cancelUpdate() }
                    .keyboardShortcut(.cancelAction)
            }
        case .failed(let tail):
            Text("The update didn't finish, so nothing changed.")
                .fixedSize(horizontal: false, vertical: true)
            Details(text: tail)
            HStack {
                Spacer()
                Button("Not Now") { open = false }
                Button("Try Again") { Task { await model.runUpdate() } }
                    .keyboardShortcut(.defaultAction)
            }
        case .rejected(let reason):
            Text("torlink \(version.description) didn't pass its check on this Mac, so Downlink keeps \(current.map { "torlink \($0.description)" } ?? "the version it has"). It won't be offered again.")
                .fixedSize(horizontal: false, vertical: true)
            Details(text: reason)
            HStack {
                Spacer()
                Button("OK") {
                    open = false
                    model.dismissUpdate()
                }
                .keyboardShortcut(.defaultAction)
            }
        case .needsNewerApp:
            Text("torlink \(version.description) needs a newer version of Downlink. Download the newest Downlink to get it.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Not Now") {
                    open = false
                    model.dismissUpdate()
                }
                Link("Get the Newest Downlink", destination: AppInfo.releasesURL)
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}

/// npm's or the self-test's own words, folded away until asked for.
private struct Details: View {
    let text: String
    @State private var shown = false

    var body: some View {
        if !text.isEmpty {
            DisclosureGroup("Details", isExpanded: $shown) {
                ScrollView {
                    Text(text)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(height: 110)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }
}

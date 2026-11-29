import SwiftUI
import TorlinkKit

/// A quiet toolbar offer when npm has a newer torlink. New search sources arrive this way.
struct UpdateButton: View {
    @Environment(\.appModel) private var model
    let version: SemVer
    @State private var open = false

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
                Text("Updates bring new and fixed search sources. Torlink restarts its engine afterwards; downloads pick up where they were.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                switch model.updatePhase {
                case .idle:
                    Button("Update") { Task { await model.runUpdate() } }
                        .keyboardShortcut(.defaultAction)
                case .running:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Updating torlink…").foregroundStyle(.secondary)
                    }
                case .failed(let tail):
                    Text("The update didn't finish.").foregroundStyle(.red)
                    ScrollView {
                        Text(tail).font(.caption.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 110)
                    Button("Try Again") { Task { await model.runUpdate() } }
                case .rejected(let reason):
                    Text("torlink \(version.description) didn't pass its check (\(reason)), so Torlink keeps the version it has.")
                        .fixedSize(horizontal: false, vertical: true)
                    Button("OK") { model.dismissUpdate() }
                case .needsNewerApp:
                    Text("torlink \(version.description) needs a newer Torlink.")
                        .fixedSize(horizontal: false, vertical: true)
                    Link("Download the newest Torlink", destination: AppInfo.releasesURL)
                }
            }
            .font(.callout)
            .frame(width: 340, alignment: .leading)
            .padding(16)
        }
    }
}

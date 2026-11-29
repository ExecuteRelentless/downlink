import SwiftUI
import TorlinkKit

/// A quiet toolbar offer when npm has a newer torlink. New search sources arrive this way.
struct UpdateButton: View {
    @Environment(AppModel.self) private var model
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
                case .manual(let command):
                    Text("torlink is installed in a folder that needs an administrator to change. Run this in Terminal, then reopen Torlink:")
                        .fixedSize(horizontal: false, vertical: true)
                    CopyableCommand(command: command)
                case .managedByNix:
                    Text("torlink was installed with Nix. Update it the way you installed it, then reopen Torlink.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.callout)
            .frame(width: 340, alignment: .leading)
            .padding(16)
        }
    }
}

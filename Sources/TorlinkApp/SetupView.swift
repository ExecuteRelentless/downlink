import AppKit
import SwiftUI
import TorlinkKit

/// No engine in the app can run: the copy is incomplete, so the fix is a fresh download.
struct SetupView: View {
    @Environment(\.appModel) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(systemName: "shippingbox")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text("\(AppInfo.name) is missing part of itself").font(.title2.weight(.semibold))
                Text("Its download engine is damaged or missing. Download \(AppInfo.name) again and replace this copy. Your downloads and settings are kept.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Link("Download \(AppInfo.name)", destination: AppInfo.releasesURL)
                    .buttonStyle(.borderedProminent)
                Button("Check Again") { Task { await model.locateTools() } }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: 460, alignment: .leading)
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct CopyableCommand: View {
    let command: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 10) {
            Text(command)
                .font(.body.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            } label: {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .labelStyle(.iconOnly)
                    .frame(width: 16)
            }
            .buttonStyle(.borderless)
            .help("Copy to clipboard")
            .accessibilityLabel(copied ? "Copied" : "Copy \(command)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.separator) }
    }
}

struct EngineFailedView: View {
    @Environment(\.appModel) private var model
    let message: String
    let stderrTail: String
    @State private var showDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(message).font(.title3.weight(.semibold))
                Text("Your downloads are safe and pick up where they left off once it runs again.")
                    .foregroundStyle(.secondary)
            }
            if !stderrTail.isEmpty {
                DisclosureGroup("Details", isExpanded: $showDetails) {
                    ScrollView {
                        Text(stderrTail)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .frame(height: 160)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
                }
            }
            Button("Restart") { Task { await model.restartEngine() } }
                .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: 520, alignment: .leading)
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

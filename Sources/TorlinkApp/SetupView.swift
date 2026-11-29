import AppKit
import SwiftUI
import TorlinkKit

/// One calm screen per missing or outdated tool.
struct SetupView: View {
    @Environment(AppModel.self) private var model
    let status: ToolStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.title2.weight(.semibold))
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(commands, id: \.self) { CopyableCommand(command: $0) }
            }
            if let link {
                Link(link.title, destination: link.url).font(.callout)
            }
            HStack(spacing: 10) {
                Button("Check Again") { Task { await model.locateTools() } }
                    .keyboardShortcut(.defaultAction)
                Button("Locate Manually…", action: locate)
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: 460, alignment: .leading)
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var symbol: String {
        switch status {
        case .nodeMissing, .torlnkMissing: "shippingbox"
        default: "arrow.up.circle"
        }
    }

    private var title: String {
        switch status {
        case .nodeMissing: "Torlink needs Node.js"
        case .nodeTooOld(let found): "Node.js \(found) is too old"
        case .torlnkMissing: "Install torlink"
        case .torlnkTooOld(let found): "torlink \(found) needs an update"
        case .ready: ""
        }
    }

    private var detail: String {
        switch status {
        case .nodeMissing:
            "Torlink is a window over the torlink command-line tool, which runs on Node.js. Install Node with Homebrew, or download it from nodejs.org, then install torlink."
        case .nodeTooOld:
            "torlink needs Node.js 22 or later. Update Node, then check again."
        case .torlnkMissing:
            "Torlink is a window over the torlink command-line tool. Install it once in Terminal, then check again."
        case .torlnkTooOld:
            "This app was built against torlink \(ToolLocator.minimumTorlnk) or later. Update it in Terminal, then check again."
        case .ready: ""
        }
    }

    private var commands: [String] {
        let install = "npm install -g torlnk --ignore-scripts"
        switch status {
        case .nodeMissing: return ["brew install node", install]
        case .nodeTooOld: return ["brew upgrade node"]
        case .torlnkMissing: return [install]
        case .torlnkTooOld: return ["npm install -g torlnk@latest --ignore-scripts"]
        case .ready: return []
        }
    }

    private var link: (title: String, url: URL)? {
        switch status {
        case .nodeMissing, .nodeTooOld: ("Download Node.js from nodejs.org", URL(string: "https://nodejs.org")!)
        default: nil
        }
    }

    private func locate() {
        let panel = NSOpenPanel()
        panel.title = "Locate torlnk"
        panel.message = "Choose the torlnk program, for example in /opt/homebrew/bin."
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.useTorlnk(at: url) }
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
    @Environment(AppModel.self) private var model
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

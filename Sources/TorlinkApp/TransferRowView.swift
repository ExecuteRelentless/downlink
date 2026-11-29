import AppKit
import SwiftUI
import TorlinkKit
import UniformTypeIdentifiers

/// One transfer. Normal rows are 62 pt with four lines; compact rows are 22 pt.
struct TransferRowView: View {
    let row: TransferRow
    let compact: Bool
    @Environment(\.backgroundProminence) private var prominence
    /// The label of the row button under the pointer, shown in place of the status line.
    @State private var hint: String?
    @State private var hovering = false

    private var selected: Bool { prominence == .increased }

    var body: some View {
        Group {
            if compact { compactBody } else { normalBody }
        }
        .monospacedDigit()
        .help(row.name)
        .accessibilityElement(children: .contain)
    }

    private var normalBody: some View {
        HStack(alignment: .center, spacing: 10) {
            FileIcon(name: row.name, size: 36, caution: row.state.hasCaution)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(TransferText.progressLine(row))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    ProgressBar(fraction: row.barFraction, fill: row.state.barColor, onSelection: selected)
                    RowButtons(row: row, size: 16, selected: selected, hint: $hint)
                }
                Text(hint ?? TransferText.statusLine(row))
                    .font(.system(size: 11))
                    .foregroundStyle(hint == nil ? statusStyle : AnyShapeStyle(.secondary))
                    .lineLimit(1)
            }
        }
        .frame(height: 62)
    }

    /// The bar runs behind the name and status, the state colour at 30%.
    private var compactBody: some View {
        HStack(spacing: 6) {
            FileIcon(name: row.name, size: 16, caution: row.state.hasCaution)
            HStack(spacing: 8) {
                Text(row.name)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if hovering {
                    RowButtons(row: row, size: 14, selected: selected, hint: $hint)
                } else {
                    Text(TransferText.compactStatus(row))
                        .font(.system(size: 11))
                        .foregroundStyle(statusStyle)
                        .lineLimit(1)
                        .layoutPriority(1)
                }
            }
            .padding(.horizontal, 6)
            .frame(height: 18)
            .background(alignment: .leading) {
                GeometryReader { geo in
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(selected ? Color.white.opacity(0.25) : row.state.barColor.opacity(0.3))
                        .frame(width: geo.size.width * min(max(row.barFraction, 0), 1))
                }
                .accessibilityHidden(true)
            }
        }
        .frame(height: 22)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private var statusStyle: AnyShapeStyle {
        guard row.state == .failed else { return AnyShapeStyle(.secondary) }
        return selected ? AnyShapeStyle(Color.white) : AnyShapeStyle(Color.red)
    }
}

/// The state's one action (pause, resume, retry, share or stop sharing) and Show in Finder.
private struct RowButtons: View {
    let row: TransferRow
    let size: CGFloat
    let selected: Bool
    @Binding var hint: String?
    @Environment(\.appModel) private var model
    @Environment(\.windowState) private var ui

    private var control: (symbol: String, label: String, action: TransferAction)? {
        switch row.state {
        case .downloading, .queued: ("pause.circle.fill", "Pause", .pause)
        case .paused: ("play.circle.fill", "Resume", .resume)
        case .failed: ("arrow.clockwise.circle.fill", "Retry", .retry)
        case .seeding: ("pause.circle.fill", "Stop Sharing", .stopSharing)
        case .finished: ("arrow.up.circle", "Share", .share)
        case .missing, .unknown: nil
        }
    }

    var body: some View {
        HStack(spacing: 2) {
            if let control {
                button(control.symbol, control.label) { model.apply(control.action, to: [row.id]) }
                    .disabled(!model.can(control.action, [row.id]))
            }
            button("magnifyingglass.circle.fill", "Show in Finder") { ui.reveal(row, model) }
        }
        .onDisappear { hint = nil }
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size))
                .frame(width: size + 2, height: size + 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(selected ? AnyShapeStyle(Color.white) : AnyShapeStyle(.secondary))
        .help(label)
        .accessibilityLabel("\(label) \(row.name)")
        .onHover { hint = $0 ? label : (hint == label ? nil : hint) }
    }
}

/// The Finder icon for the item's type, or a folder when the name has no known extension.
struct FileIcon: View {
    let name: String
    let size: CGFloat
    var caution = false

    var body: some View {
        Image(nsImage: FileIcons.icon(for: name))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .overlay(alignment: .bottomLeading) {
                if caution {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.black, .yellow)
                        .font(.system(size: size >= 32 ? 16 : 9))
                        .offset(x: -1, y: 1)
                }
            }
            .accessibilityHidden(true)
    }
}

@MainActor
enum FileIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(for name: String) -> NSImage {
        let ext = (name as NSString).pathExtension.lowercased()
        if let hit = cache[ext] { return hit }
        let type = ext.isEmpty ? nil : UTType(filenameExtension: ext)
        let image = type.flatMap { $0.isDynamic ? nil : NSWorkspace.shared.icon(for: $0) }
            ?? NSWorkspace.shared.icon(for: .folder)
        cache[ext] = image
        return image
    }
}

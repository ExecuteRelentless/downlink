import AppKit
import SwiftUI
import DownlinkKit
import UniformTypeIdentifiers

/// One transfer. Normal rows are 62 pt with four lines; compact rows are 22 pt.
struct TransferRowView: View {
    let row: TransferRow
    let compact: Bool
    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appModel) private var model
    @Environment(\.windowState) private var ui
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
        // One VoiceOver element per row, with the row buttons as actions: compact rows only
        // show their buttons on hover, so they would otherwise have none.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.name)
        .accessibilityValue(TransferText.spokenStatus(row))
        .accessibilityActions {
            if let control = row.control, row.allows(control.action) {
                Button(control.label) { model.apply(control.action, to: [row.id]) }
            }
            Button("Show in Finder") { ui.reveal(row, model) }
        }
    }

    /// The full error, which the one-line status may cut off.
    private var errorHelp: String {
        if let music = row.music, music.stage == .noMatch { return "No matching YouTube audio found within duration range" }
        return row.state == .failed ? (row.error ?? "Download failed") : row.name
    }

    private var normalBody: some View {
        HStack(alignment: .center, spacing: 10) {
            rowIcon(size: 36)
            // 16 + 13 + 16 + 13 pt of lines: the four have to fit 62 pt with no spacing.
            VStack(alignment: .leading, spacing: 0) {
                Text(row.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(TransferText.progressLine(row))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    ProgressBar(fraction: row.barFraction, fill: row.barColor, onSelection: selected)
                    RowButtons(row: row, size: 16, selected: selected, hint: $hint)
                }
                .frame(height: 16)
                Text(hint ?? TransferText.statusLine(row))
                    .font(.system(size: 11))
                    .foregroundStyle(hint == nil ? statusStyle : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .help(errorHelp)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 62)
    }

    /// The bar runs behind the name and status, the state colour at 30%.
    private var compactBody: some View {
        HStack(spacing: 6) {
            rowIcon(size: 16)
            HStack(spacing: 8) {
                Text(row.name)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                if hovering {
                    RowButtons(row: row, size: 14, selected: selected, hint: $hint)
                } else {
                    Text(TransferText.compactStatus(row))
                        .font(.system(size: 11))
                        // On the selection the fill sits under the text, so it goes full white.
                        .foregroundStyle(selected ? AnyShapeStyle(Color.white) : statusStyle)
                        .lineLimit(1)
                        .layoutPriority(1)
                        .help(errorHelp)
                }
            }
            .padding(.horizontal, 6)
            .frame(height: 18)
            .background(alignment: .leading) {
                GeometryReader { geo in
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(selected ? Color.white.opacity(0.18) : row.barColor.opacity(0.3))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.35)) {
                            $0.frame(width: geo.size.width * min(max(row.barFraction, 0), 1))
                        }
                }
                .accessibilityHidden(true)
            }
        }
        .frame(height: 22)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private var statusStyle: AnyShapeStyle {
        if selected, row.needsAttention { return AnyShapeStyle(Color.white) }
        if row.state == .failed { return AnyShapeStyle(Color.red) }
        return row.needsAttention ? AnyShapeStyle(Color(nsColor: .systemOrange)) : AnyShapeStyle(.secondary)
    }

    @ViewBuilder private func rowIcon(size: CGFloat) -> some View {
        if let music = row.music {
            CoverArtView(url: music.coverArtURL, size: size)
                .overlay(alignment: .bottomLeading) {
                    if row.needsAttention {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.black, .yellow)
                            .font(.system(size: size >= 32 ? 16 : 9))
                            .offset(x: -1, y: 1)
                    }
                }
        } else {
            FileIcon(name: row.name, size: size, caution: row.needsAttention)
        }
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

    var body: some View {
        HStack(spacing: 2) {
            if let control = row.control {
                button(control.symbol, control.label) { model.apply(control.action, to: [row.id]) }
                    .disabled(!row.allows(control.action))
            } else {
                // Keeps every bar the same length when a state has no action.
                Color.clear.frame(width: size, height: size)
            }
            button("magnifyingglass.circle.fill", "Show in Finder") { ui.reveal(row, model) }
        }
        .onDisappear { hint = nil }
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            RowButtonIcon(symbol: symbol, size: size)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(selected ? AnyShapeStyle(Color.white) : AnyShapeStyle(.secondary))
        .help(label)
        .accessibilityLabel("\(label) \(row.name)")
        .onHover { hint = $0 ? label : (hint == label ? nil : hint) }
    }
}

/// An explicit foreground style skips the automatic disabled dimming, so it is done here.
private struct RowButtonIcon: View {
    let symbol: String
    let size: CGFloat
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size))
            .frame(width: size, height: size)
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.35)
    }
}

extension TransferRow {
    /// Checks this row alone, so a list of rows doesn't search the whole list once per row.
    func allows(_ action: TransferAction) -> Bool {
        TransferActions.canApply(action, to: self)
    }

    /// The one action a row's control button offers in this state. An online-drive item is
    /// never shared; a failed move offers Try Again.
    var control: (symbol: String, label: String, action: TransferAction)? {
        if let music {
            return switch music.stage {
            case .queued, .searching, .downloading, .tagging:
                ("xmark.circle.fill", "Cancel", .pause)
            case .failed, .noMatch, .cancelled:
                ("arrow.clockwise.circle.fill", "Retry", .retry)
            case .finished, .missing:
                nil
            }
        }
        if isStagedAndDone { return moveFailed ? ("arrow.clockwise.circle.fill", "Try Again", .retry) : nil }
        return switch state {
        case .downloading, .queued: ("pause.circle.fill", "Pause", .pause)
        case .paused: ("play.circle.fill", "Resume", .resume)
        case .failed: ("arrow.clockwise.circle.fill", "Retry", .retry)
        case .seeding: ("pause.circle.fill", "Stop Sharing", .stopSharing)
        case .finished: ("arrow.up.circle", "Share", .share)
        case .missing, .unknown: nil
        }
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

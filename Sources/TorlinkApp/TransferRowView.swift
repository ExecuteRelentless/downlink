import AppKit
import SwiftUI
import TorlinkKit
import UniformTypeIdentifiers

/// One transfer. Normal rows are 62 pt with four lines; compact rows are 22 pt.
struct TransferRowView: View {
    let row: TransferRow
    let compact: Bool
    @Environment(\.backgroundProminence) private var prominence

    private var selected: Bool { prominence == .increased }

    var body: some View {
        Group {
            if compact { compactBody } else { normalBody }
        }
        .monospacedDigit()
        .help(row.name)
        .accessibilityElement(children: .combine)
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
                ProgressBar(fraction: row.barFraction, fill: row.state.barColor, onSelection: selected)
                    .padding(.vertical, 2)
                Text(TransferText.statusLine(row))
                    .font(.system(size: 11))
                    .foregroundStyle(statusStyle)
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
                Text(TransferText.compactStatus(row))
                    .font(.system(size: 11))
                    .foregroundStyle(statusStyle)
                    .lineLimit(1)
                    .layoutPriority(1)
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
    }

    private var statusStyle: AnyShapeStyle {
        guard row.state == .failed else { return AnyShapeStyle(.secondary) }
        return selected ? AnyShapeStyle(Color.white) : AnyShapeStyle(Color.red)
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

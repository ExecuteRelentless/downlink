import AppKit
import SwiftUI
import TorlinkKit
import UniformTypeIdentifiers

/// One transfer. Normal rows are 62 pt with four lines; compact rows are 22 pt.
struct TransferRowView: View {
    let row: TransferRow
    @Environment(\.backgroundProminence) private var prominence

    private var selected: Bool { prominence == .increased }

    var body: some View {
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
            .monospacedDigit()
        }
        .frame(height: 62)
        .help(row.name)
        .accessibilityElement(children: .combine)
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

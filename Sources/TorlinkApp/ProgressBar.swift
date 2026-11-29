import SwiftUI
import TorlinkKit

/// A flat determinate bar. The fill eases between torlink's whole-percent steps so a large
/// file doesn't look frozen between them; with Reduce Motion it jumps.
struct ProgressBar: View {
    var fraction: Double
    var fill: Color
    var height: CGFloat = 12
    /// On a selected row the bar sits on the accent colour, so it turns white.
    var onSelection = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 3, style: .continuous)
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                shape.fill(onSelection ? AnyShapeStyle(Color.white.opacity(0.25)) : AnyShapeStyle(.quaternary))
                // Only the width eases; a colour change (finishing, pausing) is instant.
                shape
                    .fill(onSelection ? Color.white : fill)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.35)) {
                        $0.frame(width: geo.size.width * min(max(fraction, 0), 1))
                    }
            }
        }
        .frame(height: height)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5) }
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
    }
}

extension TransferState {
    /// System colours, so light and dark are native.
    var barColor: Color {
        switch self {
        case .downloading: Color(nsColor: .systemBlue)
        case .queued: Color(nsColor: .systemBlue).opacity(0.45)
        case .seeding: Color(nsColor: .systemGreen)
        case .paused, .finished, .failed, .missing: Color(nsColor: .systemGray)
        case .unknown: Color(nsColor: .systemYellow)
        }
    }

    var hasCaution: Bool { self == .failed || self == .missing }
}

extension TransferRow {
    /// Failed, missing, or held for something only the user can fix (space, file size, a
    /// failed move): the row gets the caution badge and a coloured status.
    var needsAttention: Bool {
        if state.hasCaution { return true }
        switch placement?.hold {
        case .noSpace?, .fileTooLarge?: if state == .paused { return true }
        default: break
        }
        if case .failed? = placement?.relocation, state == .finished { return true }
        return false
    }

    /// Seeding, finished and missing items fill the bar.
    var barFraction: Double { [.seeding, .finished, .missing].contains(state) ? 1 : fraction }
}

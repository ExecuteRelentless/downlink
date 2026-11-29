import AppKit
import SwiftUI

extension Color {
    /// Downlink's one accent: a deep sea teal, lifted for dark mode. Used for the primary
    /// action, selection, progress and "sharing", nothing decorative.
    static let downlink = Color(nsColor: NSColor(name: "downlink") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.27, green: 0.78, blue: 0.72, alpha: 1)
            : NSColor(srgbRed: 0.05, green: 0.50, blue: 0.47, alpha: 1)
    })
}

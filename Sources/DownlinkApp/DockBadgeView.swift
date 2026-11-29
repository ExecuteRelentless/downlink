import AppKit

/// The Dock tile while something moves: the app icon with a blue download pill and a green
/// upload pill. It only redraws when one of the two strings changes.
final class DockBadgeView: NSView {
    private var down = ""
    private var up = ""

    /// Returns true when the text changed and the tile needs `display()`.
    func set(down: String, up: String) -> Bool {
        guard down != self.down || up != self.up else { return false }
        (self.down, self.up) = (down, up)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSApp.applicationIconImage?.draw(in: bounds)
        let height = (bounds.height * 0.21).rounded()
        var y = bounds.minY + bounds.height * 0.04
        for (text, color) in [(down, NSColor.systemBlue), (up, NSColor.systemGreen)] where !text.isEmpty {
            drawPill(text, color: color, height: height, y: y)
            y += height + bounds.height * 0.03
        }
    }

    private func drawPill(_ text: String, color: NSColor, height: CGFloat, y: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: height * 0.68, weight: .bold),
            .foregroundColor: NSColor.white,
        ]
        let label = NSAttributedString(string: text, attributes: attributes)
        let size = label.size()
        let width = min(bounds.width, size.width + height * 0.9)
        let rect = NSRect(x: bounds.midX - width / 2, y: y, width: width, height: height)
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: height / 2, yRadius: height / 2).fill()
        label.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
    }
}

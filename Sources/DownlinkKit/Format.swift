import Foundation

/// Mirrors torlink's src/util/format.ts so numbers read the same as in the terminal.
public enum Format {
    public static func bytes(_ value: Int64?) -> String {
        guard let value, value > 0 else { return "0 B" }
        let (n, i) = scaled(value)
        return String(format: i == 0 ? "%.0f %@" : "%.2f %@", n, ["B", "KB", "MB", "GB", "TB"][i])
    }

    /// "412 GB", "12.4 GB", "800 MB": one decimal under 100, for space and size sentences.
    public static func size(_ value: Int64) -> String {
        guard value > 0 else { return "0 bytes" }
        let (n, i) = scaled(value)
        if i == 0 { return "\(value) bytes" }
        let text = n < 100 ? String(format: "%.1f", n) : String(format: "%.0f", n)
        return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + " " + ["", "KB", "MB", "GB", "TB"][i]
    }

    /// The value in 1024s and the unit index (0 bytes, 1 KB ... 4 TB).
    private static func scaled(_ value: Int64) -> (Double, Int) {
        var n = Double(value), i = 0
        while n >= 1024 && i < 4 { n /= 1024; i += 1 }
        return (n, i)
    }

    public static func speed(_ bytesPerSecond: Double?) -> String {
        guard let bytesPerSecond, bytesPerSecond.isFinite, bytesPerSecond > 0 else { return "" }
        let units = ["B/s", "KB/s", "MB/s", "GB/s"]
        var n = bytesPerSecond, i = 0
        while n >= 1024 && i < units.count - 1 { n /= 1024; i += 1 }
        return String(format: n < 10 && i > 0 ? "%.1f %@" : "%.0f %@", n, units[i])
    }

    /// `speed`, except that nothing moving reads "0 KB/s" so a rate field never blanks.
    public static func rate(_ bytesPerSecond: Double?) -> String {
        let text = speed(bytesPerSecond)
        return text.isEmpty ? "0 KB/s" : text
    }

    /// "3.1 M", "140 K": `speed` without "/s" and with one-letter units, for the Dock badge; "" at zero.
    public static func rateCompact(_ bytesPerSecond: Double) -> String {
        let text = speed(bytesPerSecond)
        guard let space = text.firstIndex(of: " ") else { return "" }
        let unit = text[text.index(after: space)...].dropLast(2)
        return text[..<space] + " " + (unit == "B" ? "B" : String(unit.prefix(1)))
    }

    public static func peers(_ n: Int) -> String { n == 1 ? "1 peer" : "\(n) peers" }

    public static func count(_ n: Int) -> String {
        guard n > 0 else { return "0" }
        if n < 10_000 { return String(n) }
        let k = Int((Double(n) / 1_000).rounded())
        if k < 1_000 { return "\(k)k" }
        let m = Double(n) / 1_000_000
        if m < 10 {
            let text = String(format: "%.1f", m)
            return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + "m"
        }
        return "\(Int(m.rounded()))m"
    }

    /// "now", "2m ago", "3hr 5m ago", "4d 2hr ago", "5mo ago", "1y ago"; "" when unknown.
    public static func relative(_ unixSeconds: Double?, now: Double = Date().timeIntervalSince1970) -> String {
        guard let unixSeconds, unixSeconds.isFinite, unixSeconds > 0 else { return "" }
        let diff = now - unixSeconds
        if diff < 60 { return "now" }
        let m = Int(diff / 60)
        if m < 60 { return "\(m)m ago" }
        let h = m / 60
        if h < 24 { return m % 60 > 0 ? "\(h)hr \(m % 60)m ago" : "\(h)hr ago" }
        let d = h / 24
        if d < 30 { return h % 24 > 0 ? "\(d)d \(h % 24)hr ago" : "\(d)d ago" }
        let mo = d / 30
        if mo < 12 { return "\(mo)mo ago" }
        return "\(mo / 12)y ago"
    }

    public static func eta(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "" }
        let total = Int(seconds.rounded())
        let d = total / 86400, h = (total % 86400) / 3600, m = (total % 3600) / 60, s = total % 60
        if d > 0 { return ["\(d)d", h > 0 ? "\(h)hr" : "", m > 0 ? "\(m)m" : ""].filter { !$0.isEmpty }.joined(separator: " ") }
        if h > 0 { return m > 0 ? "\(h)hr \(m)m" : "\(h)hr" }
        if m > 0 { return s > 0 ? "\(m)m \(s)s" : "\(m)m" }
        return "\(s)s"
    }
}

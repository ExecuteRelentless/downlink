import Foundation

/// Magnet links and bare info hashes typed or pasted where a search would go.
/// Same patterns as torlink's src/sources/magnet.ts.
public enum MagnetInput {
    public static func isMagnetOrHash(_ text: String) -> Bool { infoHash(from: text) != nil }

    /// The lowercase hex info hash, or nil when `text` is neither a magnet nor a 40-hex hash.
    public static func infoHash(from text: String) -> String? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.wholeMatch(of: /(?i)[0-9a-f]{40}/) != nil { return s.lowercased() }
        guard s.lowercased().hasPrefix("magnet:?"),
              let match = s.firstMatch(of: /(?i)xt=urn:btih:([0-9a-f]{40}|[a-z2-7]{32})/) else { return nil }
        let hash = String(match.1)
        return hash.count == 40 ? hash.lowercased() : base32ToHex(hash)
    }

    static func base32ToHex(_ text: String) -> String? {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var bits = 0, value = 0
        var out = ""
        for char in text.uppercased() {
            guard let index = alphabet.firstIndex(of: char) else { return nil }
            value = ((value << 5) | index) & 0xffff
            bits += 5
            if bits >= 8 {
                bits -= 8
                out += String(format: "%02x", (value >> bits) & 0xff)
            }
        }
        return out.count == 40 ? out : nil
    }
}

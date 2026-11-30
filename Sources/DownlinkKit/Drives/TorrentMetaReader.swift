import Foundation

public struct TorrentFile: Equatable, Sendable {
    /// Under the torrent's name for a multi-file torrent ("Show/S1/e1.mkv").
    public var path: String
    public var length: Int64

    public init(path: String, length: Int64) {
        (self.path, self.length) = (path, length)
    }

    /// A torrent path's parts inside the item: "Show/S1/e1.mkv" is ["S1", "e1.mkv"].
    public static func inside(_ path: String) -> [String] {
        path.split(separator: "/").dropFirst().map(String.init)
    }
}

extension [TorrentFile] {
    public var totalLength: Int64 { reduce(0) { $0 + $1.length } }
}

/// What the checks know about a torrent: from the .torrent when there is one, otherwise
/// the search result's name and size with no file list.
public struct TorrentFacts: Equatable, Sendable {
    public var name: String?
    public var files: [TorrentFile]
    public var totalBytes: Int64?

    public init(name: String?, files: [TorrentFile] = [], totalBytes: Int64?) {
        (self.name, self.files, self.totalBytes) = (name, files, totalBytes)
    }
}

/// Just enough bencode to read a v1 .torrent's name and file sizes. Read-only, no hashing,
/// and nothing in it is trusted: bad lengths or structure give nil.
public enum TorrentMetaReader {
    public static func read(_ data: Data) -> TorrentFacts? {
        var parser = Parser(bytes: [UInt8](data))
        guard case .dict(let root)? = parser.value(depth: 0), case .dict(let info)? = root["info"],
              case .bytes(let nameBytes)? = info["name"], let name = String(bytes: nameBytes, encoding: .utf8) else { return nil }
        if case .int(let length)? = info["length"] {
            guard length >= 0 else { return nil }
            return TorrentFacts(name: name, files: [TorrentFile(path: name, length: length)], totalBytes: length)
        }
        guard case .list(let entries)? = info["files"] else { return nil }
        var files: [TorrentFile] = []
        var total: Int64 = 0
        for entry in entries {
            guard case .dict(let file) = entry, case .int(let length)? = file["length"], length >= 0,
                  case .list(let parts)? = file["path"] else { return nil }
            let components = parts.compactMap { part -> String? in
                if case .bytes(let b) = part { String(bytes: b, encoding: .utf8) } else { nil }
            }
            guard components.count == parts.count, !components.isEmpty else { return nil }
            let (sum, overflow) = total.addingReportingOverflow(length)
            guard !overflow else { return nil }
            total = sum
            files.append(TorrentFile(path: ([name] + components).joined(separator: "/"), length: length))
        }
        return TorrentFacts(name: name, files: files, totalBytes: total)
    }

    enum Value {
        case int(Int64), bytes([UInt8]), list([Value]), dict([String: Value])
    }

    struct Parser {
        let bytes: [UInt8]
        var at = 0

        mutating func value(depth: Int) -> Value? {
            guard depth < 64, at < bytes.count else { return nil }
            switch bytes[at] {
            case UInt8(ascii: "i"):
                at += 1
                guard let n = integer(until: UInt8(ascii: "e")) else { return nil }
                return .int(n)
            case UInt8(ascii: "l"):
                at += 1
                var items: [Value] = []
                while at < bytes.count, bytes[at] != UInt8(ascii: "e") {
                    guard let item = value(depth: depth + 1) else { return nil }
                    items.append(item)
                }
                guard at < bytes.count else { return nil }
                at += 1
                return .list(items)
            case UInt8(ascii: "d"):
                at += 1
                var items: [String: Value] = [:]
                while at < bytes.count, bytes[at] != UInt8(ascii: "e") {
                    guard let key = string(), let item = value(depth: depth + 1) else { return nil }
                    items[String(decoding: key, as: UTF8.self)] = item
                }
                guard at < bytes.count else { return nil }
                at += 1
                return .dict(items)
            default:
                return string().map(Value.bytes)
            }
        }

        mutating func string() -> [UInt8]? {
            guard let length = integer(until: UInt8(ascii: ":")), length >= 0, length <= bytes.count - at else { return nil }
            defer { at += Int(length) }
            return Array(bytes[at..<at + Int(length)])
        }

        /// Digits (with an optional minus) up to `end`, which is consumed. Overflow is nil.
        mutating func integer(until end: UInt8) -> Int64? {
            var negative = false
            if at < bytes.count, bytes[at] == UInt8(ascii: "-") { negative = true; at += 1 }
            var n: Int64 = 0
            var digits = 0
            while at < bytes.count, bytes[at] != end {
                let byte = bytes[at]
                guard byte >= 0x30, byte <= 0x39 else { return nil }
                let (times, o1) = n.multipliedReportingOverflow(by: 10)
                let (plus, o2) = times.addingReportingOverflow(Int64(byte - 0x30))
                guard !o1, !o2 else { return nil }
                n = plus
                digits += 1
                at += 1
            }
            guard digits > 0, at < bytes.count else { return nil }
            at += 1
            return negative ? -n : n
        }
    }
}

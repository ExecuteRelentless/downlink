import Foundation

/// Which files of a multi-file torrent to download, by index in the torrent's own order (the
/// order webtorrent and `TorrentMetaReader` both use). Pure.
public struct FileSelection: Equatable, Sendable {
    public let lengths: [Int64]
    public private(set) var chosen: Set<Int>

    /// `selected` nil means every file and an empty list means none yet. Indices past the end
    /// are dropped, and a list naming no real file means every file, as the engine does.
    public init(lengths: [Int64], selected: [Int]?) {
        self.lengths = lengths
        let all = Set(lengths.indices)
        guard let selected else { chosen = all; return }
        let valid = Set(selected).intersection(all)
        chosen = !selected.isEmpty && valid.isEmpty ? all : valid
    }

    public var count: Int { lengths.count }
    public var chosenCount: Int { chosen.count }
    public var allChosen: Bool { chosen.count == lengths.count }

    public func isChosen(_ index: Int) -> Bool { chosen.contains(index) }

    /// What `/add` and `select-files` take: nil when every file is chosen.
    public var payload: [Int]? { allChosen ? nil : chosen.sorted() }

    public var totalBytes: Int64 { lengths.reduce(0, +) }
    public var chosenBytes: Int64 { chosen.reduce(0) { $0 + lengths[$1] } }
    /// The biggest chosen file, for the per-file size limit of FAT drives.
    public var largestChosen: Int64? { chosen.map { lengths[$0] }.max() }

    /// Flips one file. Refused (false) for an index past the end, and for the last chosen file:
    /// a download always keeps at least one.
    @discardableResult
    public mutating func toggle(_ index: Int) -> Bool {
        guard lengths.indices.contains(index) else { return false }
        if chosen.contains(index) {
            guard chosen.count > 1 else { return false }
            chosen.remove(index)
        } else {
            chosen.insert(index)
        }
        return true
    }

    public mutating func selectAll() { chosen = Set(lengths.indices) }

    /// Leaves nothing chosen, for the add sheet's Select None; something has to be checked again
    /// before it can be sent.
    public mutating func selectNone() { chosen = [] }
}

extension TorrentFacts {
    /// Only the chosen files, so the space and file-size checks see what will really be
    /// written. Unchanged without a choice, without a file list, or for a choice naming no
    /// real file (which downloads everything).
    public func choosing(_ selected: [Int]?) -> TorrentFacts {
        guard let selected, !files.isEmpty else { return self }
        let selection = FileSelection(lengths: files.map(\.length), selected: selected)
        guard !selection.allChosen else { return self }
        let kept = files.indices.filter(selection.isChosen).map { files[$0] }
        return TorrentFacts(name: name, files: kept, totalBytes: selection.chosenBytes)
    }
}

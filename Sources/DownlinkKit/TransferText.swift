import Foundation

/// Every line a transfer row (and the inspector) prints about a transfer.
public enum TransferText {
    /// The second line: how much is here, and how long the rest takes.
    public static func progressLine(_ row: TransferRow) -> String {
        if let music = row.music { return musicProgressLine(row, music) }
        if row.awaitingChoice { return row.fileCount.map { "\($0) files" } ?? "Getting the file list…" }
        return base(row) + (filesSuffix(row).map { " · \($0)" } ?? "")
    }

    private static func musicProgressLine(_ row: TransferRow, _ music: MusicRowMeta) -> String {
        var parts = [music.artist]
        if let album = music.album, !album.isEmpty { parts.append(album) }
        switch music.stage {
        case .finished, .missing:
            if let total = row.totalBytes, total > 0 { parts.append(Format.bytes(total)) }
        case .searching, .downloading, .tagging:
            if row.progress > 0 { parts.append("\(row.progress)%") }
        case .queued, .noMatch, .cancelled, .failed:
            parts.append(music.format.title)
        }
        return parts.joined(separator: " · ")
    }

    /// "8 of 12 files" for an item downloading only some of its files.
    public static func filesSuffix(_ row: TransferRow) -> String? {
        guard let chosen = row.selectedFiles, let count = row.fileCount, chosen.count < count else { return nil }
        return "\(chosen.count) of \(count) files"
    }

    /// The inspector's Size: "4.20 GB chosen of 31.5 GB" when only some files download.
    public static func sizeField(_ row: TransferRow) -> String {
        guard let total = row.totalBytes, total > 0 else { return "Unknown" }
        guard filesSuffix(row) != nil, let all = row.allBytes, all > total else { return Format.bytes(total) }
        return "\(Format.bytes(total)) chosen of \(Format.bytes(all))"
    }

    private static func base(_ row: TransferRow) -> String {
        switch row.state {
        case .downloading: amount(row, eta: true)
        case .queued, .paused, .failed: amount(row, eta: false)
        case .unknown: "\(row.progress)%"
        case .seeding:
            size(row).map { "\($0), uploaded \(Format.bytes(row.uploaded)) this session" }
                ?? "Uploaded \(Format.bytes(row.uploaded)) this session"
        case .finished, .missing: size(row) ?? "Size unknown"
        }
    }

    /// The last line: the state, with peers and speed while something moves. What the app
    /// knows about the drive comes first.
    public static func statusLine(_ row: TransferRow) -> String {
        if let music = row.music { return musicStatusLine(row, music) }
        if let text = placementStatus(row)?.full { return text }
        if row.awaitingChoice { return "Choose files to start" }
        return switch row.state {
        case .downloading where row.peers == 0 && row.verifying && row.progress > 0: "Checking downloaded data…"
        case .downloading where row.peers == 0:
            row.progress == 0 ? "Finding peers…" : "Stalled – no peers connected"
        case .downloading: "Downloading from \(Format.peers(row.peers)) – ↓ \(Format.rate(row.downSpeed))"
        case .queued: "Waiting to download…"
        case .paused where row.hasAllBytes: "Paused before its final check – Resume to finish"
        case .paused: "Paused"
        case .failed: "Error: \(row.error ?? "download failed")"
        case .seeding: "Sharing with \(Format.peers(row.peers)) – ↑ \(Format.rate(row.upSpeed))"
        case .finished: "Finished – not sharing"
        case .missing: "Files not found"
        case .unknown: "Working…"
        }
    }

    /// The right-hand text of a compact row.
    public static func compactStatus(_ row: TransferRow) -> String {
        if let music = row.music { return musicCompactStatus(row, music) }
        if let text = placementStatus(row)?.compact { return text }
        if row.awaitingChoice { return "Choose files" }
        return switch row.state {
        case .downloading where row.peers == 0 && row.verifying && row.progress > 0: "Checking…"
        case .downloading:
            if let eta = row.eta { "\(Format.eta(eta)) remaining" }
            else if row.downSpeed > 0 { "↓ \(Format.rate(row.downSpeed))" }
            else { "Finding peers…" }
        case .queued: "Waiting…"
        case .paused where row.hasAllBytes: "Resume to finish"
        case .paused: "Paused"
        case .failed: "Error"
        case .seeding: "↑ \(Format.rate(row.upSpeed))"
        case .finished: "Finished"
        case .missing: "Files not found"
        case .unknown: "Working…"
        }
    }

    private static func musicStatusLine(_ row: TransferRow, _ music: MusicRowMeta) -> String {
        switch music.stage {
        case .queued: "Waiting to download…"
        case .searching: "Searching YouTube…"
        case .downloading: row.progress > 0 ? "Downloading audio… \(row.progress)%" : "Downloading audio…"
        case .tagging: "Writing tags & cover art…"
        case .finished: "Finished · \(music.format.title)"
        case .noMatch: "No match found"
        case .cancelled: "Cancelled"
        case .failed: "Error: \(row.error ?? "download failed")"
        case .missing: "File not found"
        }
    }

    private static func musicCompactStatus(_ row: TransferRow, _ music: MusicRowMeta) -> String {
        switch music.stage {
        case .queued: "Waiting…"
        case .searching: "Searching…"
        case .downloading: "\(row.progress)%"
        case .tagging: "Tagging…"
        case .finished: music.format.title
        case .noMatch: "No match"
        case .cancelled: "Cancelled"
        case .failed: "Error"
        case .missing: "Not found"
        }
    }

    /// The inspector's Downloaded field: "about 503.90 MB of 1.20 GB" while in progress
    /// (have is derived from whole percent), the size once whole, or the percent alone.
    public static func downloadedAmount(_ row: TransferRow) -> String {
        guard let total = size(row) else { return "\(row.progress)%" }
        guard row.progress < 100 else { return total }
        return "about \(Format.bytes(have(row))) of \(total)"
    }

    /// The status line for VoiceOver: percent first, words for the rate arrows.
    public static func spokenStatus(_ row: TransferRow) -> String {
        let status = statusLine(row)
            .replacingOccurrences(of: " – ↓", with: ", download speed")
            .replacingOccurrences(of: " – ↑", with: ", upload speed")
            .replacingOccurrences(of: " – ", with: ", ")
        return "\(row.progress) percent, \(status)"
    }

    /// The drive's say over the status: holds, moves into an online drive.
    private static func placementStatus(_ row: TransferRow) -> (full: String, compact: String)? {
        guard let p = row.placement else { return nil }
        let drive = DestinationText.quoted(p.driveName)
        if row.state == .paused, let hold = p.hold {
            switch hold {
            case .noSpace(let need, let free):
                return ("Paused – not enough space on \(drive) (needs \(Format.size(need)), \(Format.size(free)) free)", "Not enough space")
            case .fileTooLarge(_, _, let limit):
                return ("Paused – \(drive) can't hold files over \(Format.size(limit + 1))", "File too large")
            case .disconnected:
                return ("Paused – \(drive) isn't connected", "Drive not connected")
            case .ejecting:
                return ("Paused – safe to eject \(drive)", "Paused")
            }
        }
        if row.state == .failed, p.hold == .disconnected { return ("\(drive) isn't connected", "Drive not connected") }
        if row.state == .finished, !p.connected { return ("On \(drive) – not connected", "Not connected") }
        guard p.staged, [.finished, .seeding].contains(row.state) else { return nil }
        switch p.relocation {
        case .moved?: return ("In \(p.driveName)", "In \(p.driveName)")
        case .failed(let message)?: return ("Couldn't move to \(p.driveName) – \(message)", "Move failed")
        default:
            let pct = row.moveFraction.map { " \(Int(($0 * 100).rounded()))%" } ?? ""
            return ("Moving to \(p.driveName)…\(pct)", "Moving…\(pct)")
        }
    }

    /// "503.90 MB of 1.20 GB (42%) – 4m 12s remaining", or "42%" with no known size.
    /// "Have" is derived from whole-percent progress, so it steps coarsely.
    private static func amount(_ row: TransferRow, eta: Bool) -> String {
        guard let total = size(row) else { return "\(row.progress)%" }
        let text = "\(Format.bytes(have(row))) of \(total) (\(row.progress)%)"
        guard eta, let seconds = row.eta else { return text }
        return "\(text) – \(Format.eta(seconds)) remaining"
    }

    private static func have(_ row: TransferRow) -> Int64 {
        Int64(Double(row.totalBytes ?? 0) * Double(row.progress) / 100)
    }

    private static func size(_ row: TransferRow) -> String? {
        guard let total = row.totalBytes, total > 0 else { return nil }
        return Format.bytes(total)
    }
}

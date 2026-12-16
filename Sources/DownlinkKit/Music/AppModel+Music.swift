import Foundation

extension AppModel {
    /// Default root for Music downloads (`~/Downloads/Downlink/Music`).
    public var defaultMusicDir: URL {
        downloadDir.appendingPathComponent("Music", isDirectory: true)
    }

    /// Validates destination drive reachability, permissions, and free space, then queues Music tracks.
    public func downloadMusic(_ tracks: [SpotifyTrack], collection: SpotifyCollection? = nil, to destination: URL? = nil) async -> Bool {
        guard !tracks.isEmpty else { return false }
        let explicit = destination != nil
        var target = (destination ?? defaultMusicDir).standardizedFileURL
        let mounted = await scanVolumes().map(\.mountPath)

        if explicit, !EngineDirResolver.isReachable(target.path, mounted: mounted) {
            let drive = DestinationText.driveName(ofPath: target.path) ?? target.lastPathComponent
            _ = await ask(DriveAlert(
                title: "\(DestinationText.quoted(drive)) isn't connected.",
                message: "Connect it, or choose another place.",
                buttons: [.ok]
            ))
            return false
        }
        var fallbackNotice: String?
        if !explicit, !EngineDirResolver.isReachable(target.path, mounted: mounted) {
            target = environment.defaultDownloadDir.appendingPathComponent("Music", isDirectory: true)
            if let drive = DestinationText.driveName(ofPath: defaultMusicDir.path) {
                fallbackNotice = "\(DestinationText.quoted(drive)) isn't connected, so this download went to \(DestinationText.homeRelative(target.path, home: environment.home))."
            }
        }

        let info = await inspect(target)
        if info.isOnlineRoot {
            _ = await ask(DriveAlert(
                title: "Choose a folder inside one of your online drives.",
                message: "\(AppInfo.name) can't download into CloudStorage itself.",
                buttons: [.ok]
            ))
            return false
        }

        // Rough size estimate (~6 MB per track) for pre-flight space check.
        let estimatedBytes = Int64(tracks.count) * 6_000_000
        let facts = TorrentFacts(name: "Music", totalBytes: estimatedBytes)
        let staging = info.isStaged ? await inspect(environment.musicStagingDir) : nil
        let findings = DestinationChecks.preAdd(info, facts: facts, staging: staging)
        if let refusal = findings.first(where: \.isRefusal) {
            _ = await ask(refusal.alert)
            return false
        }
        for warning in findings where await ask(warning.alert).0 != .downloadAnyway {
            return false
        }

        switch await Task.detached(operation: { [target, isOnline = info.kind.isOnline] in
            WriteProbe.check(target, cloud: isOnline)
        }).value {
        case .ok: break
        case .blocked:
            _ = await ask(DrivePrompts.blockedAlert(appName: AppInfo.name))
            return false
        case .failed(let message):
            _ = await ask(DriveAlert(title: "Couldn't use this folder.", message: message, buttons: [.ok]))
            return false
        }

        if let fallbackNotice { notice = fallbackNotice }
        if explicit { noteRecent(target) }
        music.enqueueTracks(tracks, to: target, collection: collection)
        return true
    }

    func rebuildTransfers() {
        let rows = torrentRows + music.transferRows()
        if transfers != rows {
            let previous = transfers
            let newlyDone = Completion.newlyFinished(previous: previous, current: rows)
            transfers = rows
            if !newlyDone.isEmpty, completionSound { onFinished?(newlyDone) }
        }
    }
}

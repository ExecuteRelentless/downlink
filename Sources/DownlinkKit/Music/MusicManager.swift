import Foundation
import Observation

public enum MusicFetchPhase: Equatable, Sendable {
    case idle
    case loading
    case loaded(SpotifyCollection)
    case failed(String)
}

public enum YtDlpUpdatePhase: Equatable, Sendable {
    case idle
    case running
    case failed(String)
    case rejected(String)
}

/// Injectable side-effect closures for `MusicManager` so unit tests run offline with fakes.
public struct MusicPipeline: Sendable {
    public var fetchCollection: @Sendable (SpotifyLink) async throws -> SpotifyCollection
    public var enrichTrackArtwork: @Sendable ([SpotifyTrack], Duration, @Sendable @escaping ([Int: URL]) async -> Void) async throws -> [Int: URL]
    public var fetchTrackCoverArtURL: @Sendable (String) async -> URL?
    public var searchYouTube: @Sendable (SpotifyTrack, MusicTools) async throws -> [YouTubeCandidate]
    public var downloadAudio: @Sendable (URL, URL, MusicTools, @Sendable @escaping (Double) -> Void) async throws -> URL
    public var downloadCoverArt: @Sendable (URL, URL) async -> URL?
    public var tagAndWrite: @Sendable (URL, URL?, URL, SpotifyTrack, MusicFormat, MusicTools) async throws -> Void
    public var ytDlpLatestFetch: @Sendable () async throws -> Data
    public var ytDlpDownload: @Sendable (URL) async throws -> Data
    public var ytDlpSelfTest: @Sendable (URL, YtDlpVersion) async -> String?
    public var isDestinationReachable: @Sendable (String) async -> Bool

    public init(
        fetchCollection: @escaping @Sendable (SpotifyLink) async throws -> SpotifyCollection = {
            try await SpotifyClient().fetchCollection(for: $0)
        },
        enrichTrackArtwork: @escaping @Sendable ([SpotifyTrack], Duration, @Sendable @escaping ([Int: URL]) async -> Void) async throws -> [Int: URL] = { tracks, budget, onBatch in
            try await SpotifyClient().enrichMissingTrackArtworkMap(in: tracks, timeBudget: budget, onBatch: onBatch)
        },
        fetchTrackCoverArtURL: @escaping @Sendable (String) async -> URL? = { trackID in
            try? await SpotifyClient().fetchTrackCoverArtURL(forTrackID: trackID)
        },
        searchYouTube: @escaping @Sendable (SpotifyTrack, MusicTools) async throws -> [YouTubeCandidate] = {
            try await MusicRunner.searchYouTube(track: $0, tools: $1)
        },
        downloadAudio: @escaping @Sendable (URL, URL, MusicTools, @Sendable @escaping (Double) -> Void) async throws -> URL = {
            try await MusicRunner.downloadAudio(url: $0, stagingDir: $1, tools: $2, onProgress: $3)
        },
        downloadCoverArt: @escaping @Sendable (URL, URL) async -> URL? = {
            await MusicRunner.downloadCoverArt(url: $0, stagingDir: $1)
        },
        tagAndWrite: @escaping @Sendable (URL, URL?, URL, SpotifyTrack, MusicFormat, MusicTools) async throws -> Void = {
            try await MusicRunner.tagAndWrite(inputAudio: $0, coverArt: $1, output: $2, track: $3, format: $4, tools: $5)
        },
        ytDlpLatestFetch: @escaping @Sendable () async throws -> Data = YtDlpUpdateCheck.fetchRelease,
        ytDlpDownload: @escaping @Sendable (URL) async throws -> Data = YtDlpUpdateInstaller.defaultDownload,
        ytDlpSelfTest: @escaping @Sendable (URL, YtDlpVersion) async -> String? = YtDlpUpdateInstaller.defaultSelfTest,
        isDestinationReachable: @escaping @Sendable (String) async -> Bool = { path in
            await Self.defaultIsDestinationReachable(path)
        }
    ) {
        self.fetchCollection = fetchCollection
        self.enrichTrackArtwork = enrichTrackArtwork
        self.fetchTrackCoverArtURL = fetchTrackCoverArtURL
        self.searchYouTube = searchYouTube
        self.downloadAudio = downloadAudio
        self.downloadCoverArt = downloadCoverArt
        self.tagAndWrite = tagAndWrite
        self.ytDlpLatestFetch = ytDlpLatestFetch
        self.ytDlpDownload = ytDlpDownload
        self.ytDlpSelfTest = ytDlpSelfTest
        self.isDestinationReachable = isDestinationReachable
    }

    public static func defaultIsDestinationReachable(
        _ path: String,
        mountedVolumes: @escaping @Sendable () -> [String] = { Volumes.mounted().map(\.mountPath) }
    ) async -> Bool {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        // Fast-path boot disk paths outside /Volumes so hung network shares never stall downloads.
        guard normalized == "/Volumes" || normalized.hasPrefix("/Volumes/") else {
            return true
        }
        let mounted = await Task.detached { mountedVolumes() }.value
        return EngineDirResolver.isReachable(normalized, mounted: mounted)
    }

    public static let live = MusicPipeline()
}

/// Manages Spotify link resolution, yt-dlp/ffmpeg resolution & updates, and the bounded track download queue.
@MainActor @Observable
public final class MusicManager {
    public static let maxConcurrentDownloads = 3

    public let environment: AppEnvironment
    public let settings: Settings
    @ObservationIgnored private let pipeline: MusicPipeline

    public var linkInput = "" {
        didSet {
            if linkInput != oldValue {
                artworkTask?.cancel()
                artworkTask = nil
            }
        }
    }
    public private(set) var fetchPhase: MusicFetchPhase = .idle
    public var format: MusicFormat {
        didSet { settings.musicFormat = format }
    }
    public var destination: URL? {
        didSet {
            let normalized = destination.map { URL(fileURLWithPath: $0.standardizedFileURL.path, isDirectory: true) }
            if normalized != destination {
                destination = normalized
                return
            }
            settings.musicDestination = normalized
        }
    }

    public private(set) var items: [MusicItem] = []
    public private(set) var tools: MusicTools?
    public private(set) var activeYtDlpOrigin: YtDlpCandidate.Origin = .bundled
    public private(set) var availableYtDlpUpdate: YtDlpLatestRelease?
    public private(set) var ytDlpUpdatePhase: YtDlpUpdatePhase = .idle
    public private(set) var ytDlpFallbackNotice: String?
    public private(set) var activeWorkerCount = 0
    public var hasActiveWorkers: Bool { activeWorkerCount > 0 }

    @ObservationIgnored public var onItemsChanged: (() -> Void)?

    private struct WorkerSlot {
        let token: UUID
        let task: Task<Void, Never>
        var cancelled = false
    }

    @ObservationIgnored private var fetchTask: Task<Void, Never>?
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    @ObservationIgnored private var fetchToken: UUID?
    @ObservationIgnored private var updateTask: Task<Void, Never>?
    @ObservationIgnored private var workers: [String: WorkerSlot] = [:]
    @ObservationIgnored private var sweptStaging = false
    @ObservationIgnored private var missingIDs: Set<String> = []
    @ObservationIgnored private var existenceCheckTask: Task<Void, Never>?

    public init(environment: AppEnvironment, settings: Settings, pipeline: MusicPipeline = .live) {
        self.environment = environment
        self.settings = settings
        self.pipeline = pipeline
        self.format = settings.musicFormat
        self.destination = settings.musicDestination
        self.items = MusicQueueStore.load(from: environment.musicQueueFile)
    }

    // MARK: - Tool Resolution & Updates

    public func resolveTools() async {
        guard let ffmpegURL = environment.ffmpeg,
              FileManager.default.isExecutableFile(atPath: ffmpegURL.path) else {
            tools = nil
            return
        }
        let ffmpegVersion = await MusicToolProbe.ffmpegVersion(ffmpegURL)
        let nodeURL = environment.node.flatMap { FileManager.default.isExecutableFile(atPath: $0.path) ? $0 : nil }

        let store = YtDlpStore(root: environment.ytDlpUpdates)
        if !sweptStaging {
            store.sweepStaging()
            sweptStaging = true
        }

        let candidates: [YtDlpCandidate]
        if environment.ytDlpDeveloperOverride, let override = environment.ytDlp {
            let v = await MusicToolProbe.ytDlpVersion(override) ?? YtDlpVersion(2026, 1, 1)
            candidates = [YtDlpCandidate(version: v, executable: override, origin: .bundled)]
        } else {
            let bundledVersion = environment.bundledMusicDir
                .flatMap { try? MusicToolsManifest.read($0) }
                .flatMap { YtDlpVersion(parsing: $0.ytDlp) }
            var bundledCandidate: YtDlpCandidate?
            if let bundledURL = environment.ytDlp, FileManager.default.isExecutableFile(atPath: bundledURL.path) {
                let resolvedVersion: YtDlpVersion? = if let bundledVersion {
                    bundledVersion
                } else {
                    await MusicToolProbe.ytDlpVersion(bundledURL)
                }
                if let resolvedVersion {
                    bundledCandidate = YtDlpCandidate(version: resolvedVersion, executable: bundledURL, origin: .bundled)
                }
            }
            let resolution = YtDlpResolver.resolve(
                bundled: bundledCandidate,
                updates: store.installed(),
                rejected: Set(store.rejected().keys)
            )
            resolution.delete.forEach { store.remove($0.version) }
            candidates = resolution.order
        }

        var failedUpdates: [YtDlpCandidate] = []
        for candidate in candidates {
            if let probed = await MusicToolProbe.ytDlpVersion(candidate.executable) {
                tools = MusicTools(
                    ytDlp: candidate.executable,
                    ffmpeg: ffmpegURL,
                    node: nodeURL,
                    ytDlpVersion: probed,
                    ffmpegVersion: ffmpegVersion
                )
                activeYtDlpOrigin = candidate.origin
                if !failedUpdates.isEmpty {
                    for bad in failedUpdates where bad.origin == .update {
                        try? store.reject(bad.version, reason: "yt-dlp --version failed at launch")
                        store.remove(bad.version)
                    }
                    ytDlpFallbackNotice = "yt-dlp \(failedUpdates[0].version) didn't start, so Downlink kept \(probed)."
                }
                pumpQueue()
                Task { await checkYtDlpUpdate(force: false) }
                return
            }
            failedUpdates.append(candidate)
        }
        tools = nil
    }

    public func checkYtDlpUpdate(force: Bool) async {
        guard let tools, let current = tools.ytDlpVersion, !environment.ytDlpDeveloperOverride else { return }
        guard force || YtDlpUpdateCheck.isDue(lastCheck: settings.lastYtDlpUpdateCheck) else { return }
        settings.lastYtDlpUpdateCheck = Date()
        let rejected = Set(YtDlpStore(root: environment.ytDlpUpdates).rejected().keys)
        if let latest = await YtDlpUpdateCheck.latest(installed: current, fetch: pipeline.ytDlpLatestFetch),
           !rejected.contains(latest.version) {
            settings.latestKnownYtDlp = latest.version
            availableYtDlpUpdate = latest
        } else if force {
            availableYtDlpUpdate = nil
        }
    }

    public func runYtDlpUpdate() async {
        guard updateTask == nil, ytDlpUpdatePhase != .running, let release = availableYtDlpUpdate else { return }
        ytDlpUpdatePhase = .running
        let installer = YtDlpUpdateInstaller(
            store: YtDlpStore(root: environment.ytDlpUpdates),
            download: pipeline.ytDlpDownload,
            selfTest: pipeline.ytDlpSelfTest
        )
        let task = Task { [weak self] in
            let outcome = await installer.install(release)
            guard let self else { return }
            self.updateTask = nil
            switch outcome {
            case .installed:
                self.ytDlpUpdatePhase = .idle
                self.availableYtDlpUpdate = nil
                await self.resolveTools()
            case .failed(let message):
                self.ytDlpUpdatePhase = .failed(message)
            case .rejected(let reason):
                self.ytDlpUpdatePhase = .rejected(reason)
                self.availableYtDlpUpdate = nil
            }
        }
        updateTask = task
        await task.value
    }

    public func revertYtDlpToBuiltIn() async {
        guard activeYtDlpOrigin == .update, ytDlpUpdatePhase != .running, workers.isEmpty else { return }
        let store = YtDlpStore(root: environment.ytDlpUpdates)
        store.installed().forEach { store.remove($0.version) }
        await resolveTools()
    }

    public func cancelYtDlpUpdate() {
        updateTask?.cancel()
    }

    public func dismissYtDlpFallbackNotice() {
        ytDlpFallbackNotice = nil
    }

    // MARK: - Fetching Spotify Links

    public func submitLink() async {
        let raw = linkInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        guard let link = SpotifyLink.parse(raw) else {
            fetchPhase = .failed("Paste a valid Spotify track, album, playlist, or artist link.")
            return
        }

        fetchTask?.cancel()
        artworkTask?.cancel()
        artworkTask = nil
        fetchPhase = .loading
        let token = UUID()
        fetchToken = token
        let fetchCollection = pipeline.fetchCollection

        let task = Task { [weak self] in
            do {
                let collection = try await fetchCollection(link)
                guard let self, self.fetchToken == token else { return }
                self.fetchPhase = .loaded(collection)
                self.startArtworkEnrichment(for: collection, token: token)
            } catch is CancellationError {
                // Superseded or cancelled by user.
            } catch {
                guard let self, self.fetchToken == token else { return }
                self.fetchPhase = .failed(error.localizedDescription)
            }
        }
        fetchTask = task
        await task.value
    }

    private func startArtworkEnrichment(for collection: SpotifyCollection, token: UUID) {
        guard collection.tracks.contains(where: { $0.coverArtURL == nil && !$0.id.contains("-") }) else { return }
        let enrich = pipeline.enrichTrackArtwork
        artworkTask = Task { [weak self] in
            do {
                let finalMap = try await enrich(collection.tracks, .seconds(12)) { [weak self] batch in
                    await MainActor.run {
                        self?.applyArtworkBatch(batch, token: token)
                    }
                }
                guard let self else { return }
                self.applyArtworkBatch(finalMap, token: token)
            } catch is CancellationError {
                // Cancelled when a new link was pasted or fetch cancelled.
            } catch {
                // Best-effort UI preview enrichment; download time resolves any remaining nil art.
            }
        }
    }

    private func applyArtworkBatch(_ batch: [Int: URL], token: UUID) {
        guard !batch.isEmpty,
              fetchToken == token,
              case .loaded(var current) = fetchPhase else { return }
        var changed = false
        for (idx, url) in batch where current.tracks.indices.contains(idx) && current.tracks[idx].coverArtURL == nil {
            current.tracks[idx].coverArtURL = url
            changed = true
        }
        if changed {
            fetchPhase = .loaded(current)
        }
    }

    public func cancelFetch() {
        fetchTask?.cancel()
        artworkTask?.cancel()
        fetchTask = nil
        artworkTask = nil
        fetchToken = nil
        if case .loading = fetchPhase {
            fetchPhase = .idle
        }
    }

    // MARK: - Queue & Workers

    public var activeCount: Int {
        items.filter { $0.stage.isActive }.count
    }

    public func transferRows() -> [TransferRow] {
        items.map { $0.transferRow(missing: missingIDs.contains($0.id)) }
    }

    public func enqueueTracks(_ tracks: [SpotifyTrack], to destinationRoot: URL, collection: SpotifyCollection? = nil) {
        guard !tracks.isEmpty else { return }
        let rootPath = destinationRoot.standardizedFileURL.path
        let chosenFormat = format
        let placement = MusicPlacement.from(collection: collection)
        var changed = false

        for track in tracks {
            let id = MusicItem.makeID(trackID: track.id, format: chosenFormat)
            if let existingIndex = items.firstIndex(where: { $0.id == id }) {
                let existing = items[existingIndex]
                if existing.stage.isActive || existing.stage == .finished {
                    continue
                }
                items[existingIndex].track = track
                items[existingIndex].destinationRoot = rootPath
                items[existingIndex].placement = placement
                items[existingIndex].stage = .queued
                items[existingIndex].progress = 0
                items[existingIndex].error = nil
                changed = true
            } else {
                items.append(MusicItem(
                    id: id,
                    track: track,
                    format: chosenFormat,
                    destinationRoot: rootPath,
                    placement: placement
                ))
                changed = true
            }
        }

        if changed {
            saveAndNotify()
            pumpQueue()
        }
    }

    public func apply(_ action: TransferAction, to ids: Set<String>) {
        switch action {
        case .pause:
            cancel(ids: ids)
        case .resume, .retry:
            retry(ids: ids)
        case .remove:
            remove(ids: ids, trashFiles: false)
        case .delete:
            remove(ids: ids, trashFiles: true)
        case .share, .stopSharing:
            break
        }
    }

    public func cancel(ids: Set<String>) {
        var changed = false
        for i in items.indices where ids.contains(items[i].id) && items[i].stage.isActive {
            // Keep the slot in `workers` until the exiting process runs its defer cleanup,
            // preventing an immediate retry from running a duplicate overlapping worker, while
            // marking it cancelled so stale catch/progress callbacks cannot overwrite a retried state.
            let id = items[i].id
            workers[id]?.cancelled = true
            workers[id]?.task.cancel()
            items[i].stage = .cancelled
            items[i].progress = 0
            changed = true
        }
        if changed {
            saveAndNotify()
            pumpQueue()
        }
    }

    public func retry(ids: Set<String>) {
        var changed = false
        for i in items.indices where ids.contains(items[i].id) && [.failed, .noMatch, .cancelled].contains(items[i].stage) {
            items[i].stage = .queued
            items[i].progress = 0
            items[i].error = nil
            changed = true
        }
        if changed {
            saveAndNotify()
            pumpQueue()
        }
    }

    public func remove(ids: Set<String>, trashFiles: Bool) {
        let targets = items.filter { ids.contains($0.id) }
        guard !targets.isEmpty else { return }
        for item in targets {
            if workers[item.id] != nil {
                workers[item.id]?.cancelled = true
                workers[item.id]?.task.cancel()
            } else {
                cleanupStaging(for: item.id)
            }
            if trashFiles, let path = item.outputPath {
                let url = URL(fileURLWithPath: path)
                Task.detached { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
            }
        }
        items.removeAll { ids.contains($0.id) }
        missingIDs.subtract(ids)
        saveAndNotify()
        pumpQueue()
    }

    public func refreshMissing() {
        guard existenceCheckTask == nil else { return }
        let finished = items.compactMap { item -> (String, String)? in
            guard item.stage == .finished, let path = item.outputPath else { return nil }
            return (item.id, path)
        }
        guard !finished.isEmpty else {
            if !missingIDs.isEmpty {
                missingIDs.removeAll()
                onItemsChanged?()
            }
            return
        }
        existenceCheckTask = Task { [weak self] in
            let missing = await Task.detached {
                Set(finished.filter { !FileManager.default.fileExists(atPath: $0.1) }.map(\.0))
            }.value
            guard let self else { return }
            self.existenceCheckTask = nil
            if self.missingIDs != missing {
                self.missingIDs = missing
                self.onItemsChanged?()
            }
        }
    }

    public func shutdown() {
        fetchTask?.cancel()
        artworkTask?.cancel()
        updateTask?.cancel()
        for slot in workers.values { slot.task.cancel() }
        workers.removeAll()
        activeWorkerCount = 0
        try? MusicQueueStore.save(items, to: environment.musicQueueFile)
    }

    private func setWorker(_ id: String, _ slot: WorkerSlot?) {
        workers[id] = slot
        activeWorkerCount = workers.count
    }

    private func isCurrentWorker(_ id: String, token: UUID) -> Bool {
        guard let slot = workers[id] else { return false }
        return slot.token == token && !slot.cancelled
    }

    private func pumpQueue() {
        guard let tools else { return }
        while workers.count < Self.maxConcurrentDownloads,
              let next = items.first(where: { $0.stage == .queued && workers[$0.id] == nil }) {
            let id = next.id
            let item = next
            let token = UUID()
            let task = Task { [weak self] in
                guard let self else { return }
                await self.process(item: item, tools: tools, token: token)
            }
            setWorker(id, WorkerSlot(token: token, task: task))
        }
    }

    private func process(item: MusicItem, tools: MusicTools, token: UUID) async {
        defer {
            if workers[item.id]?.token == token {
                setWorker(item.id, nil)
                cleanupStaging(for: item.id)
            }
            pumpQueue()
        }
        let staging = stagingDir(for: item.id)
        try? FileManager.default.removeItem(at: staging)

        updateWorkerItem(item.id, token: token) {
            if $0.stage.isActive {
                $0.stage = .searching
                $0.progress = 0
                $0.error = nil
            }
        }

        do {
            try await ensureDestinationConnected(item.destinationRoot)
            try Task.checkCancellation()
            let candidates = try await pipeline.searchYouTube(item.track, tools)
            try Task.checkCancellation()

            guard case .matched(let match, _) = YouTubeMatcher.pickBest(for: item.track, from: candidates) else {
                updateWorkerItem(item.id, token: token) {
                    if $0.stage.isActive {
                        $0.stage = .noMatch
                        $0.progress = 0
                        $0.error = "No match found"
                    }
                }
                return
            }

            updateWorkerItem(item.id, token: token) {
                guard $0.stage.isActive else { return }
                $0.stage = .downloading
                $0.progress = 0.05
                $0.youtubeURL = match.url.absoluteString
                $0.youtubeTitle = match.title
            }

            async let coverTask: URL? = {
                var artURL = item.track.coverArtURL
                if artURL == nil {
                    artURL = await pipeline.fetchTrackCoverArtURL(item.track.id)
                    if let resolved = artURL {
                        await MainActor.run { [weak self] in
                            self?.updateWorkerItem(item.id, token: token) {
                                if $0.track.coverArtURL == nil {
                                    $0.track.coverArtURL = resolved
                                }
                            }
                        }
                    }
                }
                guard let artURL else { return nil }
                return await pipeline.downloadCoverArt(artURL, staging)
            }()

            let downloaded = try await pipeline.downloadAudio(match.url, staging, tools) { [weak self] fraction in
                Task { @MainActor [weak self] in
                    self?.updateProgress(item.id, token: token, fraction: 0.05 + fraction * 0.80)
                }
            }
            let coverURL = await coverTask
            try Task.checkCancellation()

            updateWorkerItem(item.id, token: token) {
                guard $0.stage.isActive else { return }
                $0.stage = .tagging
                $0.progress = 0.90
            }

            let stagedOutput = staging.appendingPathComponent("tagged.\(item.format.fileExtension)")
            try await pipeline.tagAndWrite(downloaded, coverURL, stagedOutput, item.track, item.format, tools)
            try Task.checkCancellation()

            let rootURL = URL(fileURLWithPath: item.destinationRoot, isDirectory: true)
            let desired = MusicPath.destination(root: rootURL, track: item.track, format: item.format, placement: item.placement)
            try await ensureDestinationConnected(item.destinationRoot)
            let finalURL = try await Task.detached {
                try MusicPath.moveToUniqueDestination(from: stagedOutput, desired: desired)
            }.value

            let byteSize = (try? finalURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            updateWorkerItem(item.id, token: token) {
                $0.stage = .finished
                $0.progress = 1.0
                $0.outputPath = finalURL.path
                $0.fileSizeBytes = byteSize
                $0.completedAt = Date()
            }
        } catch is CancellationError {
            updateWorkerItem(item.id, token: token) {
                if $0.stage.isActive {
                    $0.stage = .cancelled
                    $0.progress = 0
                }
            }
        } catch {
            updateWorkerItem(item.id, token: token) {
                if $0.stage.isActive {
                    $0.stage = .failed
                    $0.progress = 0
                    $0.error = error.localizedDescription
                }
            }
        }
    }

    private func updateProgress(_ id: String, token: UUID, fraction: Double) {
        guard isCurrentWorker(id, token: token),
              let index = items.firstIndex(where: { $0.id == id }),
              items[index].stage == .downloading else { return }
        let clamped = min(0.89, max(items[index].progress, fraction))
        guard Int((clamped * 100).rounded()) != Int((items[index].progress * 100).rounded()) else { return }
        items[index].progress = clamped
        onItemsChanged?()
    }

    private func updateWorkerItem(_ id: String, token: UUID, mutate: (inout MusicItem) -> Void) {
        guard isCurrentWorker(id, token: token) else { return }
        updateItem(id, mutate: mutate)
    }

    private func updateItem(_ id: String, mutate: (inout MusicItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        mutate(&items[index])
        saveAndNotify()
    }

    private func saveAndNotify() {
        try? MusicQueueStore.save(items, to: environment.musicQueueFile)
        onItemsChanged?()
    }

    private func stagingDir(for id: String) -> URL {
        let safe = id.replacingOccurrences(of: ":", with: "-")
        return environment.musicStagingDir.appendingPathComponent(safe, isDirectory: true)
    }

    private func ensureDestinationConnected(_ path: String) async throws {
        guard await pipeline.isDestinationReachable(path) else {
            let drive = DestinationText.driveName(ofPath: path) ?? URL(fileURLWithPath: path).lastPathComponent
            throw MusicDestinationDisconnectedError(drive: drive)
        }
    }

    private func cleanupStaging(for id: String) {
        try? FileManager.default.removeItem(at: stagingDir(for: id))
    }
}

private struct MusicDestinationDisconnectedError: LocalizedError {
    let drive: String
    var errorDescription: String? {
        "\(DestinationText.quoted(drive)) isn't connected. Connect it and retry."
    }
}

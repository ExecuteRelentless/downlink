import Foundation
import Observation

public enum ToolPhase: Equatable, Sendable {
    case locating
    /// No engine in the bundle (or its update folder) can even print its version.
    case damaged
    case ready(Tools)
}

public enum EnginePhase: Equatable, Sendable {
    case stopped
    case starting
    case running
    case failed(message: String, stderrTail: String)
}

public enum UpdatePhase: Equatable, Sendable {
    case idle
    case running
    /// Nothing changed; Try Again may work.
    case failed(stderrTail: String)
    /// The version failed its self-test and is not offered again.
    case rejected(reason: String)
    /// The release needs a newer Node than this app carries: a newer app is the way.
    case needsNewerApp
}

public enum SearchPhase: Equatable, Sendable {
    case idle
    case searching
    case done(SearchDocument)
    case failed(String)
}

/// Everything the views read and every action they take. Lives in the Kit so it can be
/// exercised without SwiftUI.
@MainActor @Observable
public final class AppModel {
    public let environment: AppEnvironment
    public let settings: Settings
    /// Downlink's own updates; independent of the engine and of torlink's updates.
    public let appUpdater: AppUpdater
    /// Music downloads from Spotify links (yt-dlp + ffmpeg).
    public let music: MusicManager

    public private(set) var toolPhase: ToolPhase = .locating
    /// Where new downloads go (Settings). Observable, unlike `settings`.
    public private(set) var downloadDir: URL
    /// The running engine's `--to`. It stays put until an add needs another folder.
    public private(set) var engineDir: URL
    /// Folders chosen for single downloads, newest first.
    public private(set) var recentDestinations: [URL]
    /// What each known folder is (drive, kind, free space), keyed by path; filled off the
    /// main actor by `inspectPlaces()`.
    public private(set) var places: [String: DestinationInfo] = [:]
    /// Mount paths of the volumes macOS has mounted, refreshed with `places`.
    public private(set) var mountedPaths: [String] = []
    /// A refusal or question about a destination; answer with `answer(_:)`.
    public private(set) var alert: DriveAlert?
    public private(set) var enginePhase: EnginePhase = .stopped
    /// What the running engine's serve API can do beyond the basics (`/health` features),
    /// read once per start. Empty for an engine that advertises none, such as an npm release
    /// run through a developer override.
    public private(set) var engineFeatures: Set<String> = []
    /// Files can be picked only on an engine that says it can.
    public var canPickFiles: Bool { engineFeatures.contains(EngineFeature.fileSelection) }
    /// torlink restored everything paused after a crashed start.
    public var showRecoveredBanner = false

    public var query = ""
    public var category: SearchCategory = .all
    public private(set) var searchPhase: SearchPhase = .idle

    public private(set) var downloads: [DownloadRow] = []
    public private(set) var finished: [FinishedRow] = []
    public private(set) var sharingCount = 0
    /// Bytes per second across every finished item being shared.
    public private(set) var uploadRate = 0.0
    /// The main window's one list: downloads, then finished items, plus Music items.
    public internal(set) var transfers: [TransferRow] = []
    @ObservationIgnored var torrentRows: [TransferRow] = []
    /// Moves in flight: how much has reached the drive, by item id.
    @ObservationIgnored private var moveFractions: [String: Double] = [:]
    @ObservationIgnored private var pendingOpens: [ExternalOpen] = []
    @ObservationIgnored private var torrentCopied: Set<String> = []
    /// Each item's files, read once from the .torrent torlink keeps for it.
    public private(set) var torrentFiles: [String: [TorrentFile]] = [:]
    /// The file sheet: an opened .torrent, or an item added with Choose Files… whose file list
    /// has arrived. Answer with `confirmFilePick` or `cancelFilePick`.
    public var filePick: FilePick?
    /// Items added with Choose Files…, until their file list arrives and the sheet opens.
    @ObservationIgnored private var awaitingPick: Set<String> = []
    @ObservationIgnored private var fileListsLoading: Set<String> = []
    public private(set) var totals = TransferTotals.zero
    /// Settings' "Show transfer speeds on the Dock icon". Observable, unlike `settings`.
    public var dockBadge: Bool {
        didSet { settings.dockBadge = dockBadge }
    }
    public var completionSound: Bool {
        didSet { settings.completionSound = completionSound }
    }
    /// Set by the app: plays the completion sound for downloads that just finished.
    @ObservationIgnored public var onFinished: (([String]) -> Void)?
    /// A short message about the last action ("Already in your list"), cleared by the view.
    public var notice: String?
    /// Ids added this session but not yet in a snapshot, so the Download button flips at once.
    public private(set) var pendingIds: Set<String> = []

    /// A newer torlnk on npm, offered with an Update button (never run automatically).
    public private(set) var availableUpdate: SemVer?
    /// A newer torlink on npm that the patched bundle can't take; it comes with a Downlink update.
    public private(set) var upcomingTorlnk: SemVer?
    public private(set) var updatePhase: UpdatePhase = .idle
    /// The engine folder running now: bundled, or an update.
    public private(set) var activeEngine: EngineCandidate?
    /// Set when an updated engine failed and the app fell back to an older one.
    public var fallbackNotice: String?
    /// Swapped in tests; the real one asks registry.npmjs.org.
    @ObservationIgnored public var registryFetch: @Sendable () async throws -> Data = UpdateCheck.fetchRegistry
    /// Swapped in tests for engines that only pretend.
    @ObservationIgnored public var runner = EngineRunner.live

    /// Set by the window: polling backs off while it is hidden.
    public var windowVisible = true {
        didSet { if windowVisible && !oldValue { refreshSoon() } }
    }

    @ObservationIgnored private var searchRunner: SearchRunner?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var searchToken: UUID?
    /// A category is still searching after the first results came in.
    public private(set) var searchStillRunning = false
    @ObservationIgnored private var engine: (any EngineHandle)?
    /// After a launch: what was still to try, what failed first, and when the engine started,
    /// so an update that exits within 10 s of its first start can still fall back.
    @ObservationIgnored private var launched: (remaining: [EngineCandidate], failed: [LaunchFailure], at: ContinuousClock.Instant)?
    /// Unfinished installs are swept once, at launch: later, one may be an install in flight.
    @ObservationIgnored private var sweptStaging = false
    @ObservationIgnored private var updateTask: Task<Void, Never>?
    @ObservationIgnored private var engineEvents: Task<Void, Never>?
    @ObservationIgnored private(set) var api: DownlinkAPI?
    @ObservationIgnored private var restartedAutomatically = false
    /// Bumped by every engine start; a start that finds it changed gives up its engine.
    @ObservationIgnored private var engineGeneration = 0
    @ObservationIgnored private var startChain: Task<Void, Never>?
    @ObservationIgnored private var startTicket = 0
    @ObservationIgnored private let stateReader: StateFileReader
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var lastPoll: ContinuousClock.Instant?
    @ObservationIgnored private var previousUploaded: [String: Int64] = [:]
    @ObservationIgnored private var knownSizes: [String: Int64] = [:]
    @ObservationIgnored var ledger: DestinationLedger
    /// The add funnel's tail: each add waits for the one before it.
    @ObservationIgnored private var addChain: Task<Void, Never>?
    @ObservationIgnored private var alertReply: CheckedContinuation<(DriveAlertButton, URL?), Never>?
    /// Ids whose post-metadata check is under way.
    @ObservationIgnored private var postChecking: Set<String> = []
    /// Online-drive items being moved out of staging, and those asked to stop sharing first.
    @ObservationIgnored private var relocating: Set<String> = []
    @ObservationIgnored private var stopRequested: Set<String> = []
    /// What launch repair said to resume and start sharing once the engine is up.
    @ObservationIgnored private var afterStart = (resume: Set<String>(), startSeeding: Set<String>())
    /// Cached existence of finished items' files, checked off the main actor (D11).
    @ObservationIgnored private var existence: [String: (exists: Bool, at: ContinuousClock.Instant)] = [:]
    @ObservationIgnored private var existenceCheck: Task<Void, Never>?
    /// Downloads with data on disk when the app restarted the engine, until when they may
    /// read "Checking downloaded data…" (the engine re-hashes every piece first).
    @ObservationIgnored private var verifyingUntil: [String: Date] = [:]

    public init(environment: AppEnvironment, defaults: UserDefaults = .standard) {
        let settings = Settings(defaults: defaults, defaultDownloadDir: environment.defaultDownloadDir)
        self.environment = environment
        self.settings = settings
        self.stateReader = StateFileReader(stateDir: environment.engineStateDir)
        self.downloadDir = settings.downloadDir
        self.engineDir = settings.lastEngineDir ?? settings.downloadDir
        self.recentDestinations = settings.recentDestinations
        self.dockBadge = settings.dockBadge
        self.completionSound = settings.completionSound
        self.ledger = DestinationLedger.load(from: environment.ledgerFile)
        self.appUpdater = AppUpdater(environment: environment, settings: settings)
        self.music = MusicManager(environment: environment, settings: settings)
        self.music.onItemsChanged = { [weak self] in self?.rebuildTransfers() }
        rebuildTransfers()
    }

    // MARK: Tools

    /// Picks the engine (newest verified update, one previous, then the bundled one) and
    /// starts the first that runs, falling back down the order.
    public func locateTools() async {
        Task { await music.resolveTools() }
        toolPhase = .locating
        fallbackNotice = nil
        launched = nil
        await launch(engineOrder()[...], failed: [])
    }

    private struct LaunchFailure {
        var engine: EngineCandidate
        var reason: String
    }

    /// Tries each engine in turn. A healthy start settles the launch: updates that failed before
    /// it are rejected, since the fault was theirs. If every engine fails, nothing is rejected
    /// and the failed screen shows.
    private func launch(_ order: ArraySlice<EngineCandidate>, failed: [LaunchFailure]) async {
        var queue = order
        var failed = failed
        var restored = Set<SemVer>()
        var probed = false
        while let candidate = queue.first {
            guard let node = environment.node,
                  let tools = await runner.probe(node, candidate.cli, environment.home, environment.engineStateDir) else {
                queue.removeFirst()
                failed.append(LaunchFailure(engine: candidate, reason: "--version did not answer"))
                continue
            }
            probed = true
            if !restored.contains(candidate.version) { backUpStateIfNew(tools.torlnkVersion) }
            activeEngine = candidate
            toolPhase = .ready(tools)
            searchRunner = SearchRunner(node: tools.node, cli: tools.cli, environment: childEnvironment(tools))
            restartedAutomatically = false
            await startEngine(tools)
            if enginePhase == .running {
                let firstStart = settings.lastStartedTorlnk != tools.torlnkVersion
                settings.lastStartedTorlnk = tools.torlnkVersion
                launched = firstStart ? (Array(queue.dropFirst()), failed, .now) : nil
                settle(failed, using: tools)
                Task { await checkForUpdate(force: false) }
                return
            }
            // An older engine may fail only on state a newer one rewrote: its backup, once.
            if let last = settings.lastStartedTorlnk, last > candidate.version,
               !restored.contains(candidate.version), restoreBackup(candidate.version) {
                restored.insert(candidate.version)
                continue
            }
            queue.removeFirst()
            failed.append(LaunchFailure(engine: candidate, reason: "serve did not become healthy"))
        }
        if !probed {
            await stopEngine()
            activeEngine = nil
            toolPhase = .damaged
        }
    }

    private func settle(_ failed: [LaunchFailure], using tools: Tools) {
        let store = EngineStore(root: environment.engineUpdates)
        for failure in failed where failure.engine.origin == .update {
            try? store.reject(failure.engine.version, reason: failure.reason)
            store.remove(failure.engine.version)
        }
        if let first = failed.first {
            fallbackNotice = "torlink \(first.engine.version) didn't start, so the app is using \(tools.torlnkVersion)."
        }
    }

    private var dataDir: URL { environment.engineStateDir.appendingPathComponent("data", isDirectory: true) }

    /// Before a newer version's first start, `data/*.json` goes to `engine-backups/<previous>/`.
    private func backUpStateIfNew(_ version: SemVer) {
        guard let previous = settings.lastStartedTorlnk, previous < version else { return }
        StateBackup.copyJSON(from: dataDir, to: environment.engineBackups.appendingPathComponent(previous.description))
    }

    /// Puts `engine-backups/<version>/` back; false when there is none.
    private func restoreBackup(_ version: SemVer) -> Bool {
        let backup = environment.engineBackups.appendingPathComponent(version.description)
        guard FileManager.default.fileExists(atPath: backup.path) else { return false }
        StateBackup.copyJSON(from: backup, to: dataDir)
        return true
    }

    /// The launch order. Also sweeps unfinished installs and deletes updates the resolver dropped.
    private func engineOrder() -> [EngineCandidate] {
        let bundled = environment.bundledEngine.flatMap { EngineStore.candidate(at: $0, origin: .bundled) }
        if environment.developerOverride { return bundled.map { [$0] } ?? [] }
        let store = EngineStore(root: environment.engineUpdates)
        if !sweptStaging {
            store.sweepStaging()
            sweptStaging = true
        }
        let resolution = EngineResolver.resolve(bundled: bundled, updates: store.installed(), rejected: Set(store.rejected().keys))
        resolution.delete.forEach { store.remove($0.version) }
        return resolution.order
    }

    /// The installed torlnk when its major version is newer than the app was tested with.
    public var untestedTorlnk: SemVer? {
        guard case .ready(let tools) = toolPhase, EngineResolver.isUntested(tools.torlnkVersion) else { return nil }
        return tools.torlnkVersion
    }

    // MARK: Updating torlink

    /// The daily registry check (`force` for Check Now). Updates never apply to a developer's
    /// engine, and a rejected version is not offered again.
    public func checkForUpdate(force: Bool) async {
        guard case .ready(let tools) = toolPhase, !environment.developerOverride else { return }
        if force || UpdateCheck.isDue(lastCheck: settings.lastUpdateCheck) {
            settings.lastUpdateCheck = Date()
            if let latest = await UpdateCheck.latest(installed: tools.torlnkVersion, fetch: registryFetch) {
                settings.latestKnownTorlnk = latest.version
                settings.latestKnownNodeRange = latest.nodeRange
            }
        }
        let rejected = EngineStore(root: environment.engineUpdates).rejected()
        let bundledFeatures = environment.bundledEngine.flatMap { EngineStore.candidate(at: $0, origin: .bundled) }?.features ?? []
        guard updatePhase == .idle else { return }
        let offer = UpdateCheck.offer(latestKnown: settings.latestKnownTorlnk, installed: tools.torlnkVersion,
                                      rejected: Set(rejected.keys), bundledFeatures: bundledFeatures)
        availableUpdate = if case .install(let version) = offer { version } else { nil }
        upcomingTorlnk = if case .withNextApp(let version) = offer { version } else { nil }
    }

    /// The Update button: install the offered version beside the bundled engine, self-test it,
    /// then start it through the usual launch (which falls back if it misbehaves).
    public func runUpdate() async {
        guard updateTask == nil, updatePhase != .running, case .ready = toolPhase, let version = availableUpdate else { return }
        guard let node = environment.node, let npm = environment.npm, let bundled = environment.bundledEngine,
              let base = try? EngineManifest.read(bundled) else {
            updatePhase = .failed(stderrTail: "This copy of \(AppInfo.name) can't update its engine. Download it again.")
            return
        }
        updatePhase = .running
        let home = environment.home
        let installer = UpdateInstaller(
            node: node, npm: npm, store: EngineStore(root: environment.engineUpdates), cache: environment.npmCache,
            home: home, base: base,
            selfTest: { await EngineSelfTest.run(node: $0, engine: $1, version: $2, home: home) })
        let range = settings.latestKnownNodeRange
        let task = Task { [weak self] in
            let outcome = await installer.install(version, nodeRange: range)
            guard let self else { return }
            self.updateTask = nil
            switch outcome {
            case .installed:
                self.updatePhase = .idle
                self.availableUpdate = nil
                await self.locateTools()
            case .failed(let tail): self.updatePhase = .failed(stderrTail: tail)
            case .rejected(let reason): self.updatePhase = .rejected(reason: reason)
            case .needsNewerApp: self.updatePhase = .needsNewerApp
            }
        }
        updateTask = task
        await task.value
    }

    /// Settings' Revert to Built-In: delete every installed update and run the bundled engine.
    /// The update offer may come back; it is only ever an offer.
    public func revertToBuiltIn() async {
        guard activeEngine?.origin == .update, updatePhase != .running else { return }
        let store = EngineStore(root: environment.engineUpdates)
        store.installed().forEach { store.remove($0.version) }
        await locateTools()
    }

    /// THIRD_PARTY_NOTICES.txt in the bundle, when there is one.
    public var acknowledgements: URL? {
        environment.licenses.map { $0.appendingPathComponent("THIRD_PARTY_NOTICES.txt") }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    /// Stops npm; nothing is changed.
    public func cancelUpdate() { updateTask?.cancel() }

    /// Closes an offer that cannot be taken (rejected, or needs a newer app).
    public func dismissUpdate() {
        guard updatePhase != .running else { return }
        availableUpdate = nil
        updatePhase = .idle
    }

    // MARK: Engine

    private func childEnvironment(_ tools: Tools) -> [String: String] {
        tools.childEnvironment(home: environment.home, stateDir: environment.engineStateDir)
    }

    /// Serialised and coalesced: a start waits for the one before it, and one superseded while
    /// it waited never runs (a kill within 4 s of boot would trip torlink's safe mode).
    /// Returns once the newest requested start has finished.
    private func startEngine(_ tools: Tools) async {
        startTicket += 1
        let ticket = startTicket
        let previous = startChain
        let task = Task { [weak self] in
            await previous?.value
            guard let self, ticket == self.startTicket else { return }
            await self.startEngineNow(tools)
        }
        startChain = task
        var waited = task
        await task.value
        while let tail = startChain, tail != waited {
            waited = tail
            await tail.value
        }
    }

    private func startEngineNow(_ tools: Tools) async {
        engineGeneration += 1
        let generation = engineGeneration
        await stopEngine()
        guard generation == engineGeneration else { return }
        enginePhase = .starting
        await prepareSpawn()
        guard generation == engineGeneration else { return }
        let engine = runner.make(EngineConfig(
            node: tools.node,
            cli: tools.cli,
            environment: childEnvironment(tools),
            downloadDir: engineDir,
            pidFile: environment.pidFile))
        self.engine = engine
        engineEvents = Task { [weak self] in
            for await event in engine.events { self?.handle(event, from: engine) }
        }
        do {
            let endpoint = try await engine.start()
            // A Restart, folder change or update started another engine meanwhile.
            guard generation == engineGeneration else { _ = await engine.stop(); return }
            let api = DownlinkAPI(endpoint: endpoint)
            let features = try? await api.health(timeout: 2).features
            guard generation == engineGeneration else { _ = await engine.stop(); return }
            self.api = api
            engineFeatures = Set(features ?? [])
            enginePhase = .running
            if features == nil { retryFeatures(api, generation: generation) }
            // Links or files opened before the engine was up (a click that launched the app).
            let waiting = pendingOpens
            pendingOpens = []
            handleOpens(waiting)
            let (resume, startSeeding) = afterStart
            afterStart = ([], [])
            if resume.isEmpty && startSeeding.isEmpty {
                refreshSoon()
            } else {
                perform { api in
                    for id in resume { try? await api.control(id: id, action: .resume) }
                    for id in startSeeding { try? await api.control(id: id, action: .startSeed) }
                }
            }
        } catch {
            guard generation == engineGeneration else { return }
            enginePhase = .failed(
                message: "The download engine didn't start.", stderrTail: await engine.stderrTail)
        }
    }

    private func handle(_ event: EngineEvent, from source: any EngineHandle) {
        guard source === engine else { return }
        switch event {
        case .recoveredPaused:
            showRecoveredBanner = true
        case .exited(let code, let tail):
            api = nil
            guard case .ready(let tools) = toolPhase else { return }
            if let launched, let active = activeEngine, active.origin == .update, !launched.remaining.isEmpty,
               ContinuousClock.now - launched.at < .seconds(10) {
                // An update that dies right after its first start: try the next engine instead.
                self.launched = nil
                let failed = launched.failed + [LaunchFailure(engine: active, reason: "exited right after starting (code \(code))")]
                Task { await launch(launched.remaining[...], failed: failed) }
                return
            }
            if restartedAutomatically {
                enginePhase = .failed(message: "The download engine stopped (exit code \(code)).", stderrTail: tail)
            } else {
                restartedAutomatically = true
                Task { await startEngine(tools) }
            }
        }
    }

    /// Before every spawn: pick `--to` so the engine never starts on a drive that is gone.
    /// Also the launch repair (D7): after the orphan sweep, with no engine running, pause what
    /// is on a drive that is gone and repair or rebase what came back.
    private func prepareSpawn() async {
        await EngineProcess.sweepOrphan(pidFile: environment.pidFile)
        let mounted = await scanVolumes()
        let dataDir = self.dataDir
        let current = ledger
        let plan = await Task.detached { LaunchRepair.run(dataDir: dataDir, ledger: current, mounted: mounted) }.value
        if plan.ledger != ledger {
            ledger = plan.ledger
            saveLedger()
        }
        afterStart = (plan.resume, plan.startSeeding)
        let choice = EngineDirResolver.resolve(
            last: settings.lastEngineDir, default: downloadDir, fallback: environment.defaultDownloadDir, mounted: mountedPaths)
        engineDir = choice.dir
        if choice.defaultUnavailable { notice = defaultUnavailableNotice }
    }

    private var defaultUnavailableNotice: String {
        DestinationText.defaultNotConnected(downloadDir, fallback: environment.defaultDownloadDir, home: environment.home)
    }

    /// Settings' folder: new downloads go there. The engine moves to it on the next add;
    /// items already in the list keep the folder they were added with.
    public func setDownloadDir(_ url: URL) async {
        guard url != downloadDir else { return }
        settings.downloadDir = url
        downloadDir = url
        recentDestinations.removeAll { $0.standardizedFileURL == url.standardizedFileURL }
        settings.recentDestinations = recentDestinations
        await inspectPlaces()
        // Any macOS prompt for the folder appears now, naming the app (D8).
        guard let info = place(url), isConnected(url) else { return }
        enqueue { [weak self] in
            let staged = info.isStaged
            if await Task.detached(operation: { WriteProbe.check(url, cloud: staged) }).value == .blocked {
                await self?.ask(DrivePrompts.blockedAlert(appName: AppInfo.name))
            }
        }
    }

    /// The Restart button: a fresh launch down the whole order, which may fall back again.
    public func restartEngine() async {
        await locateTools()
    }

    private func stopEngine() async {
        pollTask?.cancel()
        pollTask = nil
        engineEvents?.cancel()
        engineEvents = nil
        api = nil
        let old = engine
        engine = nil
        enginePhase = .stopped
        engineFeatures = []
        totals = .zero
        if let old { _ = await old.stop() }
    }

    /// Quit: close the pipe so serve flushes its state and exits (downloads resume next launch).
    public func shutdown() async {
        cancelSearch()
        music.shutdown()
        updateTask?.cancel()
        // A start still queued or booting gives up its engine instead of outliving the quit.
        startTicket += 1
        engineGeneration += 1
        await stopEngine()
    }

    // MARK: Polling

    /// Poll now, then keep polling at PollPolicy's pace until nothing is active.
    public func refreshSoon() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let snapshot = await self.refresh(),
                      let interval = PollPolicy.interval(snapshot, windowVisible: self.windowVisible) else { return }
                try? await Task.sleep(for: interval)
            }
        }
    }

    @discardableResult
    private func refresh() async -> Snapshot? {
        guard let api, let snapshot = try? await api.downloads() else { return nil }
        let now = ContinuousClock.now
        let elapsed = lastPoll.map { (now - $0) / .seconds(1) } ?? 0
        lastPoll = now
        let result = TransferMerger.merge(MergeInput(
            snapshot: snapshot, queue: stateReader.queue(), history: stateReader.history(),
            knownSizes: knownSizes, previousUploaded: previousUploaded, elapsed: elapsed))
        previousUploaded = result.uploaded
        if downloads != result.downloads { downloads = result.downloads }
        if finished != result.finished { finished = result.finished }
        sharingCount = result.sharingCount
        uploadRate = result.uploadRate
        let missing = Set(result.finished.filter { !cachedExists($0) }.map(\.id))
        let missingFinal = Set(result.finished.filter { movedPath($0.id) != nil && !cachedExists($0) }.map(\.id))
        checkExistence(result.finished)
        var rows = PlacementDecorator.apply(
            TransferList.unify(downloads: result.downloads, finished: result.finished, missing: missing),
            ledger: ledger, mounted: mountedPaths, missingFinal: missingFinal)
        markVerifying(&rows)
        loadFileLists(rows)
        for i in rows.indices {
            rows[i].moveFraction = moveFractions[rows[i].id]
            if let files = torrentFiles[rows[i].id] {
                rows[i].fileCount = files.count
                rows[i].allBytes = files.totalLength
            }
        }
        driveRelocations(rows)
        saveTorrentCopies(rows)
        if torrentRows != rows {
            torrentRows = rows
        }
        music.refreshMissing()
        rebuildTransfers()
        let newTotals = TransferList.totals(rows, uploadRate: result.uploadRate)
        if totals != newTotals { totals = newTotals }
        pendingIds.subtract(result.downloads.map(\.id) + result.finished.map(\.id))
        offerPendingPicks(rows)
        runPostMetadataChecks()
        return snapshot
    }

    // MARK: Downloads

    public var activeDownloadCount: Int { downloads.filter(\.isActive).count + music.activeCount }

    /// True once the engine knows this info hash (or it was just added).
    public func isKnown(_ id: String) -> Bool {
        let id = id.lowercased()
        return pendingIds.contains(id) || downloads.contains { $0.id == id } || finished.contains { $0.id == id }
    }

    /// A magnet link or .torrent file opened from Finder or a browser; held until the engine runs.
    public func open(_ urls: [URL]) {
        let items = urls.compactMap(ExternalOpen.classify)
        if enginePhase == .running { handleOpens(items) } else { pendingOpens += items }
    }

    /// One .torrent opened on its own offers its files; several at once add everything.
    private func handleOpens(_ items: [ExternalOpen]) {
        let single = items.count == 1
        for item in items {
            switch item {
            case .magnet(let link): addMagnet(link)
            case .torrentFile(let url): addTorrentFile(url, offerChoice: single)
            }
        }
    }

    /// Each download's .torrent, copied beside it once torlink has it (once per item and launch).
    private func saveTorrentCopies(_ rows: [TransferRow]) {
        let cache = environment.engineStateDir.appendingPathComponent("data/torrents", isDirectory: true)
        for row in rows where !torrentCopied.contains(row.id) {
            // A staged item's folder is on its drive: copy only once the item has landed there.
            if row.placement?.staged == true, !row.hasLanded { continue }
            guard let dir = ledger[row.id]?.requestedDir ?? row.dir, isConnected(URL(fileURLWithPath: dir)) else { continue }
            let source = cache.appendingPathComponent("\(row.id).torrent")
            guard FileManager.default.fileExists(atPath: source.path) else { continue }
            let target = TorrentCopy.destination(name: row.name, folder: URL(fileURLWithPath: dir, isDirectory: true))
            let id = row.id
            torrentCopied.insert(id)
            Task { [weak self] in
                let ok = await Task.detached {
                    FileManager.default.fileExists(atPath: target.path) || (try? FileManager.default.copyItem(at: source, to: target)) != nil
                }.value
                if !ok { self?.torrentCopied.remove(id) }   // try again on a later refresh
            }
        }
    }

    /// A magnet link or info hash typed, pasted or dropped. `destination` nil is the default.
    /// `chooseFiles`: fetch the file list first and open the file sheet when it arrives.
    public func addMagnet(_ text: String, to destination: URL? = nil, chooseFiles: Bool = false) {
        let magnet = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = MagnetInput.infoHash(from: magnet) else {
            notice = "That isn't a magnet link or info hash."
            return
        }
        add(.magnet(magnet, id: id, facts: nil), to: destination, files: filesToAdd(id, chooseFiles: chooseFiles))
    }

    /// Choose Files…: the add carries an empty choice, and the sheet opens once the file list is in.
    private func filesToAdd(_ id: String, chooseFiles: Bool) -> [Int]? {
        guard chooseFiles, canPickFiles else { return nil }
        awaitingPick.insert(id.lowercased())
        return []
    }

    /// Opens the file sheet for an item added with Choose Files… once its file list is in. A
    /// torrent of one file just starts. Forgets items that left the list.
    private func offerPendingPicks(_ rows: [TransferRow]) {
        guard !awaitingPick.isEmpty else { return }
        let listed = Set(rows.map(\.id))
        for id in awaitingPick where !listed.contains(id) && !pendingIds.contains(id) { awaitingPick.remove(id) }
        guard filePick == nil, let row = rows.first(where: { awaitingPick.contains($0.id) && torrentFiles[$0.id] != nil }),
              let files = torrentFiles[row.id] else { return }
        awaitingPick.remove(row.id)
        guard row.awaitingChoice else { return }
        if files.count < 2 {
            Task { _ = await chooseFiles(row.id, nil) }
        } else {
            filePick = FilePick(kind: .added(id: row.id), name: row.name, files: files, destination: nil)
        }
    }

    /// serve caps a request body at 1 MB and base64 adds a third, so 700 KB is the limit.
    public static let maxTorrentFileBytes = 700 * 1024

    /// `offerChoice`: a torrent with more than one file opens the file sheet instead of adding
    /// at once (on an engine that picks files).
    public func addTorrentFile(_ url: URL, to destination: URL? = nil, offerChoice: Bool = false) {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= Self.maxTorrentFileBytes else {
            notice = "\(url.lastPathComponent) is too large to add (over 700 KB)."
            return
        }
        guard let data = try? Data(contentsOf: url) else {
            notice = "Couldn't read \(url.lastPathComponent)."
            return
        }
        if offerChoice, canPickFiles, let facts = TorrentMetaReader.read(data), facts.files.count > 1 {
            filePick = FilePick(kind: .torrent(data), name: facts.name ?? url.deletingPathExtension().lastPathComponent,
                                files: facts.files, destination: destination)
            return
        }
        add(.torrent(data), to: destination)
    }

    /// The file sheet's Add: the opened .torrent with these files (nil for all), or, for an
    /// item added with Choose Files…, its first choice.
    public func confirmFilePick(_ payload: [Int]?, to destination: URL?) {
        guard let pick = filePick else { return }
        filePick = nil
        switch pick.kind {
        case .torrent(let data): add(.torrent(data), to: destination, files: payload)
        case .added(let id): Task { _ = await chooseFiles(id, payload) }
        }
    }

    /// The file sheet's Cancel: nothing is added, and an item added with Choose Files… is
    /// removed again.
    public func cancelFilePick() {
        guard let pick = filePick else { return }
        filePick = nil
        if case .added(let id) = pick.kind { apply(.delete, to: [id]) }
    }

    /// The seed limit every add carries, unless the user keeps sharing.
    var addSeedTime: String? { settings.keepSharing ? nil : TransferActions.stopSharingSoon }

    /// Runs one user action against the engine, says what went wrong, then polls.
    private func perform(_ work: @escaping @MainActor (DownlinkAPI) async throws -> Void) {
        guard let api else { notice = "The download engine isn't running."; return }
        Task {
            do { try await work(api) } catch { notice = Self.describe(error) }
            refreshSoon()
        }
    }

    /// `chooseFiles`: as for `addMagnet`.
    public func download(_ result: SearchResult, to destination: URL? = nil, chooseFiles: Bool = false) {
        if result.sizeBytes > 0 { knownSizes[result.id.lowercased()] = result.sizeBytes }
        add(.magnet(result.magnet, id: result.id, facts: TorrentFacts(
            name: result.name, totalBytes: result.sizeBytes > 0 ? result.sizeBytes : nil)), to: destination,
            files: filesToAdd(result.id, chooseFiles: chooseFiles))
    }

    // MARK: The add funnel

    public enum AddSource: Sendable {
        /// `facts` holds what a search result said about the torrent, when it came from one.
        case magnet(String, id: String, facts: TorrentFacts?)
        case torrent(Data)

        var id: String? { if case .magnet(_, let id, _) = self { id.lowercased() } else { nil } }

        /// Exact for a .torrent; a search result's name and total; nothing for a bare magnet.
        var facts: TorrentFacts {
            switch self {
            case .magnet(_, _, let facts): facts ?? TorrentFacts(name: nil, totalBytes: nil)
            case .torrent(let data): TorrentMetaReader.read(data) ?? TorrentFacts(name: nil, totalBytes: nil)
            }
        }

        var exact: Bool { if case .torrent = self { true } else { false } }
    }

    /// Every add, Retry included, goes through here, one at a time.
    /// `files`: the file indices to download (nil for all, empty to choose once the file list
    /// is in); only sent to an engine that picks files.
    public func add(_ source: AddSource, to destination: URL?, files: [Int]? = nil) {
        guard api != nil else { notice = "The download engine isn't running."; return }
        if let id = source.id { pendingIds.insert(id) }
        _ = enqueueAdd(source, to: destination, files: canPickFiles ? files : nil)
    }

    private func enqueueAdd(_ source: AddSource, to destination: URL?, files: [Int]? = nil) -> Task<Void, Never> {
        enqueue { [weak self] in await self?.runAdd(source, to: destination, files: files) }
    }

    /// Runs after everything already queued: adds, and resume re-checks, which may ask a
    /// question too, so two alerts never race.
    @discardableResult
    private func enqueue(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = addChain
        let task = Task {
            await previous?.value
            await work()
        }
        addChain = task
        return task
    }

    /// Inspect, check, plan, probe, move the engine if needed, add, record.
    private func runAdd(_ source: AddSource, to destination: URL?, files: [Int]? = nil) async {
        defer { refreshSoon() }
        func drop() { if let id = source.id { pendingIds.remove(id) } }
        let explicit = destination != nil
        var target = (destination ?? downloadDir).standardizedFileURL
        let mounted = await scanVolumes().map(\.mountPath)
        if explicit, !EngineDirResolver.isReachable(target.path, mounted: mounted) {
            let drive = DestinationText.driveName(ofPath: target.path) ?? target.lastPathComponent
            _ = await ask(DriveAlert(title: "\(DestinationText.quoted(drive)) isn't connected.", message: "Connect it, or choose another place.", buttons: [.ok]))
            return drop()
        }
        if !explicit, !EngineDirResolver.isReachable(target.path, mounted: mounted) {
            target = environment.defaultDownloadDir
            if let drive = DestinationText.driveName(ofPath: downloadDir.path) {
                notice = "\(DestinationText.quoted(drive)) isn't connected, so this download went to \(DestinationText.homeRelative(target.path, home: environment.home))."
            }
        }
        let info = await inspect(target)
        if info.isOnlineRoot {
            _ = await ask(DriveAlert(title: "Choose a folder inside one of your online drives.", message: "\(AppInfo.name) can't download into CloudStorage itself.", buttons: [.ok]))
            return drop()
        }

        // Only the chosen files need room; with none chosen yet, the check waits for the choice.
        var facts = source.facts.choosing(files)
        if files?.isEmpty == true { facts.totalBytes = nil }
        let staging = info.isStaged ? await inspect(environment.stagingDir) : nil
        let findings = DestinationChecks.preAdd(
            info, facts: facts, reserved: reservedBytes(onVolumeOf: (staging ?? info).path, excluding: source.id), staging: staging)
        if let refusal = findings.first(where: \.isRefusal) {
            _ = await ask(refusal.alert)
            return drop()
        }
        for warning in findings where await ask(warning.alert).0 != .downloadAnyway {
            return drop()
        }

        let plan = StagingPlanner.plan(info, staging: environment.stagingDir, keepSharing: settings.keepSharing)
        let engineTarget = plan.engineDir
        let staged = plan.staged
        switch await Task.detached(operation: { [target, engineTarget] in
            let probe = WriteProbe.check(target, cloud: staged)
            return probe == .ok && staged ? WriteProbe.check(engineTarget, cloud: false) : probe
        }).value {
        case .ok: break
        case .blocked:
            _ = await ask(DrivePrompts.blockedAlert(appName: AppInfo.name))
            return drop()
        case .failed(let message):
            _ = await ask(DriveAlert(title: "Couldn't use this folder.", message: message, buttons: [.ok]))
            return drop()
        }

        guard await ensureEngineDir(engineTarget), let api else {
            notice = "The download engine isn't running."
            return drop()
        }
        let seedTime = plan.seedTime
        do {
            let result: AddResult = switch source {
            case .magnet(let magnet, _, _): try await api.add(magnet: magnet, seedTime: seedTime, files: files)
            case .torrent(let data): try await api.add(torrent: data, seedTime: seedTime, files: files)
            }
            if result.outcome == .duplicate {
                notice = "Already in your list"
            } else if let id = source.id ?? result.infoHash {
                ledger[id] = LedgerEntry(
                    requestedDir: target.path, engineDir: engineTarget.path, kind: info.kind,
                    driveName: info.driveName, volume: info.volume, checked: source.exact)
                saveLedger()
            }
            if explicit { noteRecent(target) }
        } catch {
            drop()
            notice = Self.describe(error)
        }
    }

    /// Restarts the engine with `--to dir` when it uses another folder. Restarts re-check
    /// in-flight data, so this only happens when an add needs it.
    private func ensureEngineDir(_ dir: URL) async -> Bool {
        if engineDir.standardizedFileURL == dir.standardizedFileURL, api != nil { return true }
        guard case .ready(let tools) = toolPhase else { return false }
        settings.lastEngineDir = dir
        noteVerifying()
        await startEngine(tools)
        return api != nil
    }

    /// Reads the folder's volume off the main actor (a hung share must not freeze the UI).
    @discardableResult
    public func inspect(_ url: URL) async -> DestinationInfo {
        let home = environment.home
        let info = await Task.detached { DestinationClassifier.classify(path: url.path, home: home, facts: VolumeFacts.read(url)) }.value
        places[url.standardizedFileURL.path] = info
        return info
    }

    /// Refreshes `places` for the default folder and the recents, and `mountedPaths`.
    public func inspectPlaces() async {
        await scanVolumes()
        for url in [downloadDir] + recentDestinations where isConnected(url) { _ = await inspect(url) }
    }

    /// The drive holding `url` is mounted.
    public func isConnected(_ url: URL) -> Bool {
        EngineDirResolver.isReachable(url.standardizedFileURL.path, mounted: mountedPaths)
    }

    public func place(_ url: URL) -> DestinationInfo? { places[url.standardizedFileURL.path] }

    func noteRecent(_ url: URL) {
        let url = url.standardizedFileURL
        guard url != downloadDir.standardizedFileURL else { return }
        recentDestinations = Array(([url] + recentDestinations.filter { $0.standardizedFileURL != url }).prefix(5))
        settings.recentDestinations = recentDestinations
    }

    public func clearRecentDestinations() {
        recentDestinations = []
        settings.recentDestinations = []
    }

    /// Shows `alert` and waits for the button (and, for Download Somewhere Else…, the folder).
    @discardableResult
    func ask(_ alert: DriveAlert) async -> (DriveAlertButton, URL?) {
        alertReply?.resume(returning: (.cancel, nil))
        return await withCheckedContinuation { continuation in
            alertReply = continuation
            self.alert = alert
        }
    }

    public func answer(_ button: DriveAlertButton, folder: URL? = nil) {
        alert = nil
        let reply = alertReply
        alertReply = nil
        reply?.resume(returning: (button, folder))
    }

    /// The mount a path is on: the longest mounted path that contains it.
    private func mount(of path: String) -> String {
        mountedPaths.filter { DestinationClassifier.below(path, $0) != nil }.max { $0.count < $1.count } ?? "/"
    }

    /// What active downloads writing to the same volume as `path` still need.
    private func reservedBytes(onVolumeOf path: String, excluding id: String?) -> Int64 {
        let volume = mount(of: path)
        return downloads.filter { $0.isActive && $0.id != id }.reduce(0) { sum, d in
            guard let total = d.totalBytes, total > 0,
                  let dir = ledger[d.id]?.engineDir ?? d.dir, mount(of: dir) == volume else { return sum }
            return sum + total * Int64(100 - d.progress) / 100
        }
    }

    /// A missed `/health` read at start would hide file picking until the next start, so it is
    /// tried twice more in the background.
    private func retryFeatures(_ api: DownlinkAPI, generation: Int) {
        Task { [weak self] in
            for _ in 0..<2 {
                try? await Task.sleep(for: .seconds(1))
                guard let self, generation == self.engineGeneration else { return }
                if let health = try? await api.health(timeout: 2) {
                    if generation == self.engineGeneration { self.engineFeatures = Set(health.features ?? []) }
                    return
                }
            }
        }
    }

    /// Reads the file list of items that have a .torrent cached and no list yet, off the main
    /// actor; a magnet still fetching metadata is tried again on a later refresh.
    private func loadFileLists(_ rows: [TransferRow]) {
        for row in rows where torrentFiles[row.id] == nil && !fileListsLoading.contains(row.id) {
            let id = row.id
            fileListsLoading.insert(id)
            Task { [weak self] in
                guard let self else { return }
                let files = await self.cachedFacts(id)?.files ?? []
                self.fileListsLoading.remove(id)
                if !files.isEmpty { self.torrentFiles[id] = files }
            }
        }
    }

    // MARK: Files

    /// The engine's live view of an item's files (progress and choice), or nil without one.
    public func liveFiles(_ id: String) async -> [EngineFile]? {
        guard canPickFiles, let api else { return nil }
        return try? await api.files(id: id)
    }

    /// Changes which files an unfinished download fetches; nil means every file. Taking on
    /// more runs the space and file-size checks first and refuses with their alert. False
    /// when nothing changed.
    public func chooseFiles(_ id: String, _ payload: [Int]?) async -> Bool {
        let done = Box(false)
        await enqueue { [weak self] in done.value = await self?.applyFileChoice(id, payload) ?? false }.value
        return done.value
    }

    private func applyFileChoice(_ id: String, _ payload: [Int]?) async -> Bool {
        guard canPickFiles, let api, let row = transfers([id]).first else { return false }
        if let files = torrentFiles[id], let entry = ledger[id] {
            var facts = TorrentFacts(name: row.name, files: files, totalBytes: files.totalLength).choosing(payload)
            // Compared with the files chosen now, not the row's size: an item added with Choose
            // Files… shows the search result's whole size until something is chosen.
            let current = FileSelection(lengths: files.map(\.length), selected: row.selectedFiles).chosenBytes
            let have = row.selectedFiles?.isEmpty == true ? 0 : Int64(Double(current) * Double(row.progress) / 100)
            if let wanted = facts.totalBytes, wanted > current {
                facts.totalBytes = wanted - have
                let info = await inspect(URL(fileURLWithPath: entry.requestedDir, isDirectory: true))
                let staging = info.isStaged ? await inspect(environment.stagingDir) : nil
                let findings = DestinationChecks.postMetadata(
                    info, facts: facts, reserved: reservedBytes(onVolumeOf: (staging ?? info).path, excluding: id), staging: staging)
                if let refusal = findings.first {
                    await ask(refusal.alert)
                    return false
                }
            }
        }
        do {
            try await api.selectFiles(id: id, payload)
            refreshSoon()
            return true
        } catch {
            notice = Self.describe(error)
            return false
        }
    }

    private func cachedFacts(_ id: String) async -> TorrentFacts? {
        let file = environment.engineStateDir.appendingPathComponent("data/torrents/\(id).torrent")
        return await Task.detached { (try? Data(contentsOf: file)).flatMap(TorrentMetaReader.read) }.value
    }

    /// Before an app-initiated restart: every download with data on disk will be re-checked.
    private func noteVerifying() {
        let until = Date().addingTimeInterval(10 * 60)
        for row in transfers where row.state == .downloading && row.progress > 0 { verifyingUntil[row.id] = until }
    }

    /// Until peers show up or ten minutes pass.
    private func markVerifying(_ rows: inout [TransferRow]) {
        guard !verifyingUntil.isEmpty else { return }
        let now = Date()
        for i in rows.indices {
            guard let until = verifyingUntil[rows[i].id] else { continue }
            if until < now || rows[i].peers > 0 || rows[i].state != .downloading {
                verifyingUntil[rows[i].id] = nil
            } else {
                rows[i].verifying = true
            }
        }
    }

    /// Exact checks once metadata is in: a failure pauses the item with a hold.
    private func runPostMetadataChecks() {
        for d in downloads where d.isActive && (d.totalBytes ?? 0) > 0 && !postChecking.contains(d.id) {
            guard let entry = ledger[d.id], !entry.checked else { continue }
            postChecking.insert(d.id)
            Task { [weak self] in
                await self?.postMetadataCheck(d)
                self?.postChecking.remove(d.id)
            }
        }
    }

    private func postMetadataCheck(_ d: DownloadRow) async {
        guard ledger[d.id] != nil else { return }
        let findings = await holdFindings(id: d.id, name: d.name, total: d.totalBytes, progress: 0, selected: d.selectedFiles)
        guard var entry = ledger[d.id] else { return }
        entry.checked = true
        if let hold = findings.first?.hold {
            entry.hold = hold
            control(d.id, .pause)
        }
        ledger[d.id] = entry
        saveLedger()
    }

    /// The space and file-size findings for an item in the list, from its cached .torrent.
    private func holdFindings(id: String, name: String, total: Int64?, progress: Int, selected: [Int]?) async -> [CheckResult] {
        guard let entry = ledger[id] else { return [] }
        // Only the chosen files, and the largest of them, need room.
        var facts = (await cachedFacts(id))?.choosing(selected) ?? TorrentFacts(name: name, totalBytes: total)
        // Only what is still to come needs room.
        facts.totalBytes = facts.totalBytes.map { $0 * Int64(100 - progress) / 100 }
        let info = await inspect(URL(fileURLWithPath: entry.requestedDir, isDirectory: true))
        let staging = info.isStaged ? await inspect(environment.stagingDir) : nil
        return DestinationChecks.postMetadata(
            info, facts: facts, reserved: reservedBytes(onVolumeOf: (staging ?? info).path, excluding: id), staging: staging)
    }

    /// Resume on an item held for space or file size checks again first; if it still fails,
    /// the user picks Resume Anyway (space only), Download Somewhere Else… or Cancel.
    private func recheckAndResume(_ row: TransferRow) async {
        let findings = await holdFindings(id: row.id, name: row.name, total: row.totalBytes, progress: row.progress,
                                          selected: row.selectedFiles)
        guard let finding = findings.first else { return resumeClearingHold(row.id) }
        var alert = finding.alert
        let canMove = row.magnet != nil
        alert.buttons = (finding.hold.map { if case .noSpace = $0 { [.resumeAnyway] } else { [] } } ?? [])
            + (canMove ? [.elsewhere] : []) + [.cancel]
        if canMove {
            alert.message += (alert.message.isEmpty ? "" : "\n\n")
                + "Download Somewhere Else deletes what has downloaded so far and starts again in the folder you choose."
        }
        switch await ask(alert) {
        case (.resumeAnyway, _):
            resumeClearingHold(row.id)
        case (.elsewhere, let folder?):
            guard let api, let magnet = row.magnet else { notice = "The download engine isn't running."; return }
            do {
                try await api.control(id: row.id, action: .delete)
                forget(row.id)
                add(.magnet(magnet, id: row.id, facts: nil), to: folder)
            } catch {
                notice = Self.describe(error)
            }
        default:
            break
        }
    }

    private func resumeClearingHold(_ id: String) {
        clearHold(id)
        control(id, .resume)
    }

    private func clearHold(_ id: String) {
        guard ledger[id]?.hold != nil else { return }
        ledger[id]?.hold = nil
        saveLedger()
    }

    func saveLedger() {
        try? ledger.save(to: environment.ledgerFile)
    }

    /// "Movies on “Elements”" for an item added somewhere other than the default folder.
    public func placeName(_ id: String) -> String? {
        guard let entry = ledger[id], entry.requestedDir != downloadDir.standardizedFileURL.path else { return nil }
        let url = URL(fileURLWithPath: entry.requestedDir, isDirectory: true)
        return place(url).map(DestinationText.label) ?? url.lastPathComponent
    }

    /// Where the ledger says this item was asked to go, for Retry.
    func requestedDir(_ id: String) -> URL? {
        ledger[id].map { URL(fileURLWithPath: $0.requestedDir, isDirectory: true) }
    }

    public func pause(_ id: String) { control(id, .pause) }
    public func resume(_ id: String) { control(id, .resume) }
    /// Forget the download; partial files stay on disk.
    public func remove(_ id: String) { apply(.remove, to: [id]) }
    /// Forget it and delete its files.
    public func deleteFiles(_ id: String) { apply(.delete, to: [id]) }

    /// Runs `action` over the transfers with these ids as one request batch. A failing call
    /// doesn't stop the rest (Pause All with one gone item still pauses the others).
    public func apply(_ action: TransferAction, to ids: Set<String>) {
        let allSelected = transfers(ids)
        let musicIDs = Set(allSelected.filter(\.isMusic).map(\.id))
        if !musicIDs.isEmpty {
            music.apply(action, to: musicIDs)
        }
        var rows = allSelected.filter { !$0.isMusic }
        if rows.isEmpty { return }
        if action == .resume {
            // A user Resume clears any hold; space and size holds are checked again first.
            let rechecked = rows.filter { row in row.state == .paused && ledger[row.id]?.hold?.isUserFixable == true }
            for row in rechecked { enqueue { [weak self] in await self?.recheckAndResume(row) } }
            rows.removeAll { row in rechecked.contains { $0.id == row.id } }
            let held = rows.filter { ledger[$0.id]?.hold != nil }
            if !held.isEmpty {
                for row in held { ledger[row.id]?.hold = nil }
                saveLedger()
            }
        }
        if action == .retry || action == .resume {
            // Retry removes before it re-adds: never for a folder whose drive is away.
            let away = rows.filter { row in row.state == .failed && requestedDir(row.id).map { !isConnected($0) } ?? false }
            if let first = away.first {
                notice = "\(DestinationText.quoted(first.placement?.driveName ?? "The drive")) isn't connected. Retry once it's back."
                rows.removeAll { row in away.contains { $0.id == row.id } }
            }
        }
        let calls = TransferActions.plan(action, rows: rows, keepSharing: settings.keepSharing)
        guard !calls.isEmpty else { return }
        // Retry re-adds through the funnel, to the folder the item was asked to go to.
        let retryDirs = Dictionary(rows.compactMap { row in row.magnet.map { ($0, requestedDir(row.id)) } }, uniquingKeysWith: { a, _ in a })
        perform { [weak self] api in
            var firstError: Error?
            for call in calls {
                do {
                    switch call {
                    case .control(let id, let action):
                        try await api.control(id: id, action: action)
                        if action == .remove || action == .delete { self?.forget(id) }
                    case .setSeedTime(let id, let limit): try await api.setSeedTime(id: id, limit)
                    case .add(let magnet, _):
                        guard let self, let id = MagnetInput.infoHash(from: magnet) else { continue }
                        self.pendingIds.insert(id)
                        await self.enqueueAdd(.magnet(magnet, id: id, facts: nil), to: retryDirs[magnet] ?? nil).value
                    case .retryMove(let id):
                        self?.ledger[id]?.relocation = .pending
                        self?.saveLedger()
                    case .trash(let path):
                        try await Task.detached { try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil) }.value
                    }
                } catch {
                    firstError = firstError ?? error
                }
            }
            if let firstError { throw firstError }
        }
    }

    /// True when `action` would do something for at least one of these ids.
    public func can(_ action: TransferAction, _ ids: Set<String>) -> Bool {
        transfers(ids).contains { TransferActions.canApply(action, to: $0) }
    }

    /// The transfers with these ids, in queue order.
    public func transfers(_ ids: Set<String>) -> [TransferRow] {
        transfers.filter { ids.contains($0.id) }
    }

    /// The app's own Remove and Delete are the only things that drop a ledger entry.
    private func forget(_ id: String) {
        guard ledger[id] != nil else { return }
        ledger[id] = nil
        saveLedger()
    }

    func control(_ id: String, _ action: ControlAction) {
        perform { api in try await api.control(id: id, action: action) }
    }

    // MARK: Sharing

    public func stopSharing(_ id: String) { control(id, .stopSeed) }

    /// Manual share of a finished item: clear any "1s" limit first (seedTime 0 = never stop),
    /// or the seed reaper would stop it again within 30 s.
    public func share(_ id: String) {
        perform { api in
            try await api.setSeedTime(id: id, .never)
            try await api.control(id: id, action: .startSeed)
        }
    }

    public func stopAllSharing() {
        for row in finished where row.isSharing { stopSharing(row.id) }
    }

    /// Off: every add carries seedTime "1s" and in-flight downloads get it too, so each stops
    /// sharing within about 30 s of finishing. On: in-flight downloads have the limit cleared.
    public func setKeepSharing(_ keep: Bool) {
        settings.keepSharing = keep
        guard api != nil else { return }
        // Staged items always stop sharing so they can move.
        let ids = downloads.map(\.id).filter { ledger[$0]?.isStaged != true }
        perform { api in
            for id in ids { try? await api.setSeedTime(id: id, keep ? .clear : .after(TransferActions.stopSharingSoon)) }
        }
    }

    /// The folder a transfer is in: the online drive's folder once moved there.
    public func folder(for row: TransferRow) -> URL {
        if let music = row.music {
            if let path = music.outputPath {
                return URL(fileURLWithPath: path).deletingLastPathComponent()
            }
            return URL(fileURLWithPath: music.destinationRoot, isDirectory: true)
        }
        if let final = row.placement?.finalPath { return URL(fileURLWithPath: final).deletingLastPathComponent() }
        return row.dir.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? downloadDir
    }

    /// Where a transfer's data is so far, or `.missing`.
    public func locate(_ row: TransferRow) -> FinishedItem {
        if let music = row.music {
            guard let path = music.outputPath, FileManager.default.fileExists(atPath: path) else { return .missing }
            return .file(URL(fileURLWithPath: path))
        }
        let chosen = torrentFiles[row.id].flatMap { FinishedItemLocator.chosenPaths($0, selected: row.selectedFiles) }
        if let final = row.placement?.finalPath { return FinishedItemLocator.resolve(url: URL(fileURLWithPath: final), chosen: chosen) }
        return FinishedItemLocator.resolve(dir: folder(for: row).path, name: row.name, chosen: chosen)
    }

    /// The inspector's Where: "Elements ▸ Movies", "Google Drive ▸ Movies (kept on this Mac
    /// until finished)", with the drive's symbol. Nil until the folder has been read.
    public func whereLine(_ row: TransferRow) -> (symbol: String, text: String)? {
        guard let placement = row.placement,
              let info = place(URL(fileURLWithPath: placement.requestedDir, isDirectory: true)) else { return nil }
        var text = DestinationText.whereLine(info)
        if placement.staged, placement.finalPath == nil { text += " (kept on this Mac until finished)" }
        return (DestinationText.symbol(placement.kind), text)
    }

    private func movedPath(_ id: String) -> String? {
        if case .moved(let path)? = ledger[id]?.relocation { path } else { nil }
    }

    // MARK: Online drives

    /// Each poll: stop sharing finished online-drive items, then move them out of staging.
    private func driveRelocations(_ rows: [TransferRow]) {
        for row in rows {
            guard let entry = ledger[row.id], entry.isStaged, !relocating.contains(row.id) else { continue }
            // Only a finished item that isn't moved yet needs a look on disk.
            let settled: Bool = switch entry.relocation { case .moved?, .failed?: true; default: false }
            guard !settled, [.finished, .seeding, .missing].contains(row.state) else { continue }
            let source = FinishedItemLocator.path(dir: entry.engineDir, name: row.name)
            switch StagingPlanner.next(entry, rowState: row.state, seeding: row.state == .seeding, sourceExists: source != nil) {
            case .stopSharing:
                guard let api, stopRequested.insert(row.id).inserted else { continue }
                let id = row.id
                Task { [weak self] in
                    do { try await api.control(id: id, action: .stopSeed) } catch { self?.stopRequested.remove(id) }
                    self?.refreshSoon()
                }
            case .move:
                guard let source else { continue }
                // A partial item moves only its chosen files; it waits for its file list.
                var chosen: [TorrentFile]?
                if let selected = row.selectedFiles {
                    guard let files = torrentFiles[row.id] else { continue }
                    chosen = selected.filter(files.indices.contains).map { files[$0] }
                }
                relocate(row.id, from: source, into: URL(fileURLWithPath: entry.requestedDir, isDirectory: true), chosen: chosen)
            case .markMoved(let path):
                ledger[row.id]?.relocation = .moved(path: path)
                saveLedger()
            case .none, .wait, .done, .awaitRetry:
                break
            }
        }
    }

    /// Off the main actor; the ledger records the target first so a quit mid-move resumes.
    private func relocate(_ id: String, from source: URL, into dir: URL, chosen: [TorrentFile]? = nil) {
        relocating.insert(id)
        Task { [weak self] in
            // After a quit mid-move, the name already chosen, if it is still free.
            var recorded: URL?
            if case .moving(let path)? = self?.ledger[id]?.relocation { recorded = URL(fileURLWithPath: path) }
            let target = await Task.detached { [recorded] in
                if let recorded, !FileManager.default.fileExists(atPath: recorded.path) { return recorded }
                return Relocator.target(for: source, into: dir)
            }.value
            self?.ledger[id]?.relocation = .moving(target: target.path)
            self?.saveLedger()
            // Measure the copy as it lands, alongside the move, every 2 s (a slow USB drive or
            // share shouldn't spend its time answering us).
            let measure = Task { [weak self] in
                let chosenBytes = chosen?.totalLength
                let total = await Task.detached { chosenBytes ?? MoveProgress.bytes(at: source) }.value
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    guard total > 0, !Task.isCancelled else { continue }
                    let copied = await Task.detached { MoveProgress.bytes(at: target) }.value
                    guard !Task.isCancelled else { break }
                    self?.setMoveFraction(id, min(0.99, Double(copied) / Double(total)))
                }
            }
            let outcome: Relocation
            do {
                try await Task.detached {
                    if let chosen { try Relocator.moveChosen(source, paths: chosen.map(\.path), to: target) }
                    else { try Relocator.move(source, to: target) }
                }.value
                outcome = .moved(path: target.path)
            } catch {
                outcome = .failed(message: (error as NSError).localizedFailureReason ?? error.localizedDescription)
            }
            measure.cancel()
            guard let self else { return }
            if self.ledger[id] != nil { self.ledger[id]?.relocation = outcome }
            self.saveLedger()
            self.relocating.remove(id)
            self.setMoveFraction(id, nil)
            self.stopRequested.remove(id)
            self.refreshSoon()
        }
    }

    private func setMoveFraction(_ id: String, _ fraction: Double?) {
        moveFractions[id] = fraction
        // Polling may have stopped (nothing downloading), so patch the row directly.
        if let i = transfers.firstIndex(where: { $0.id == id }), transfers[i].moveFraction != fraction {
            transfers[i].moveFraction = fraction
        }
    }

    /// The folder a finished item was downloaded into.
    public func folder(for row: FinishedRow) -> URL {
        row.dir.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? downloadDir
    }

    /// Where a finished item's data is, or `.missing`.
    public func locate(_ row: FinishedRow) -> FinishedItem {
        FinishedItemLocator.resolve(dir: folder(for: row).path, name: row.name)
    }

    /// The cached answer; unknown counts as there until the background check says otherwise.
    private func cachedExists(_ row: FinishedRow) -> Bool {
        existence[row.id]?.exists ?? true
    }

    /// Re-checks stale entries off the main actor: every poll for the home disk, every 10 s for
    /// a network share, never while the drive is away. A change polls again to show it.
    private func checkExistence(_ rows: [FinishedRow]) {
        guard existenceCheck == nil else { return }
        let now = ContinuousClock.now
        var due: [(id: String, dir: String, name: String, final: String?)] = []
        for row in rows {
            let entry = ledger[row.id]
            let final = movedPath(row.id)
            let dir = folder(for: row).path
            guard EngineDirResolver.isReachable(final ?? dir, mounted: mountedPaths) else { continue }
            let ttl: Duration = entry?.kind == .network ? .seconds(10) : .zero
            if let cached = existence[row.id], now - cached.at < ttl { continue }
            due.append((row.id, dir, row.name, final))
        }
        guard !due.isEmpty else { return }
        let batch = due
        existenceCheck = Task { [weak self] in
            let found = await Task.detached { [batch] in
                batch.map { item in
                    (item.id, item.final.map { FileManager.default.fileExists(atPath: $0) }
                        ?? (FinishedItemLocator.path(dir: item.dir, name: item.name) != nil))
                }
            }.value
            guard let self else { return }
            self.existenceCheck = nil
            let stamp = ContinuousClock.now
            var changed = false
            for (id, exists) in found {
                if self.existence[id]?.exists ?? true != exists { changed = true }
                self.existence[id] = (exists, stamp)
            }
            if changed { self.refreshSoon() }
        }
    }

    public func exists(_ row: FinishedRow) -> Bool {
        if let final = movedPath(row.id) { return FileManager.default.fileExists(atPath: final) }
        return FinishedItemLocator.path(dir: folder(for: row).path, name: row.name) != nil
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case APIError.badRequest(let message): message.prefix(1).uppercased() + message.dropFirst()
        case APIError.notFound: "That item is no longer in the list."
        case APIError.unauthorized: "The download engine refused the request."
        default: error.localizedDescription
        }
    }

    // MARK: Search

    public func submitSearch() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if MagnetInput.isMagnetOrHash(text) {
            addMagnet(text)
            query = ""
            return
        }
        guard !text.isEmpty, let runner = searchRunner else { return }
        let category = self.category
        searchTask?.cancel()
        searchPhase = .searching
        searchStillRunning = true
        let token = UUID()
        searchToken = token
        searchTask = Task { [weak self] in
            defer { if self?.searchToken == token { self?.searchStillRunning = false } }
            do {
                // Results show as each category answers; the last one ends the search.
                let show: @Sendable (SearchDocument) async -> Void = { [weak self] partial in
                    await self?.showPartial(partial, token: token)
                }
                let doc = try await runner.search(query: text, category: category, onPartial: show)
                guard self?.searchToken == token else { return }
                self?.searchPhase = .done(doc)
            } catch is CancellationError {
                // A newer search or a cancel owns the phase now.
            } catch SearchError.failed(_, let tail) {
                guard self?.searchToken == token else { return }
                self?.searchPhase = .failed(tail.isEmpty ? "torlnk search stopped unexpectedly." : tail)
            } catch {
                guard self?.searchToken == token else { return }
                self?.searchPhase = .failed(error.localizedDescription)
            }
        }
    }

    private func showPartial(_ doc: SearchDocument, token: UUID) {
        if searchToken == token { searchPhase = .done(doc) }
    }

    public func cancelSearch() {
        searchTask?.cancel()
        searchTask = nil
        searchToken = nil
        searchStillRunning = false
        if let runner = searchRunner { Task { await runner.cancel() } }
        // Results already on screen stay; only a search with nothing yet goes back to idle.
        if case .done = searchPhase { return }
        searchPhase = .idle
    }
}

// MARK: Drives coming and going

extension AppModel {
    public enum VolumeEvent: Sendable {
        case willUnmount(URL), didUnmount(URL), didMount(URL)
    }

    /// Reads the mounted volumes off the main actor and keeps `mountedPaths` current.
    @discardableResult
    func scanVolumes() async -> [VolumeIdentity] {
        let mounted = await Task.detached { Volumes.mounted() }.value
        let paths = mounted.map(\.mountPath)
        if paths != mountedPaths { mountedPaths = paths }
        return mounted
    }

    /// From NSWorkspace: pause before an eject, hold on unmount, resume (and repair) on mount.
    public func volumesChanged(_ event: VolumeEvent) async {
        switch event {
        case .willUnmount(let url):
            let path = url.standardizedFileURL.path
            let identity = await Task.detached { Volumes.identity(url) }.value
            await applyVolumePlan(VolumePlanner.onUnmount(mountPath: path, items: volumeItems(), ledger: ledger, ejecting: true))
            // Finder's eject failed (still mounted after 15 s): carry on.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(15))
                guard let self, await self.scanVolumes().contains(where: { $0.mountPath == path }) else { return }
                await self.applyVolumePlan(VolumePlanner.onMount(identity, items: self.volumeItems(), ledger: self.ledger))
            }
        case .didUnmount(let url):
            await scanVolumes()
            await applyVolumePlan(VolumePlanner.onUnmount(
                mountPath: url.standardizedFileURL.path, items: volumeItems(), ledger: ledger, ejecting: false))
        case .didMount(let url):
            let identity = await Task.detached { Volumes.identity(url) }.value
            await scanVolumes()
            await applyVolumePlan(VolumePlanner.onMount(identity, items: volumeItems(), ledger: ledger))
        }
        refreshSoon()
    }

    /// The app came back to the front: a mount or unmount may have been missed.
    /// Also retries a resume that didn't go through for a drive that is still mounted. Like a
    /// launch, a pause for eject stands while its drive is there.
    public func rescanVolumes() async {
        let mounted = await scanVolumes()
        await applyVolumePlan(VolumePlanner.launchPlan(items: volumeItems(), ledger: ledger, mounted: mounted))
    }

    /// A rebase or a failed item to repair needs the engine stopped: restart, and launch
    /// repair (which reads the same ledger) does the edits and the resumes.
    private func applyVolumePlan(_ plan: VolumePlan) async {
        if plan.needsRestart {
            guard case .ready(let tools) = toolPhase else { return }
            noteVerifying()
            await startEngine(tools)
            return
        }
        if plan.ledger != ledger {
            ledger = plan.ledger
            saveLedger()
        }
        // A resume that didn't go through (no engine right now, or the call failed) gets its hold
        // back, so the next rescan or launch resumes it instead of leaving it paused for good.
        var failed = plan.resume.union(plan.startSeeding)
        if let api {
            for id in plan.pause { try? await api.control(id: id, action: .pause) }
            for id in plan.stopSeeding { try? await api.control(id: id, action: .stopSeed) }
            for id in plan.resume where (try? await api.control(id: id, action: .resume)) != nil { failed.remove(id) }
            for id in plan.startSeeding where (try? await api.control(id: id, action: .startSeed)) != nil { failed.remove(id) }
        }
        if !failed.isEmpty {
            ledger = plan.restoringHolds(failed: failed, onto: ledger)
            saveLedger()
        }
    }

    func volumeItems() -> [VolumeItem] {
        transfers.compactMap { row in
            guard let dir = ledger[row.id]?.engineDir ?? row.dir else { return nil }
            let state: VolumeItem.State = switch row.state {
            case .downloading where row.hasAllBytes: .finishing
            case .downloading, .queued: .active
            case .paused, .unknown: .paused
            case .failed: .failed
            case .seeding: .seeding
            case .finished, .missing: .finished
            }
            return VolumeItem(id: row.id, dir: dir, state: state)
        }
    }

    /// A drive other than the home disk with something on it that the app can pause.
    public struct Drive: Hashable, Sendable {
        public var name: String
        public var mountPath: String
    }

    /// The drive a transfer writes to, when it isn't the home disk or staging.
    public func drive(of row: TransferRow) -> Drive? {
        // A staged item belongs to its drive only while it is moving there (an online drive's
        // move stays on this Mac, so it never counts).
        guard let placement = row.placement, placement.kind != .internal, !placement.kind.isOnline,
              !placement.staged || row.isMoving else { return nil }
        let mount = ledger[row.id]?.volume.mountPath ?? DestinationText.mountPath(ofPath: placement.requestedDir)
        return mount.map { Drive(name: placement.driveName, mountPath: $0) }
    }

    /// Drives with downloads or sharing under way, for "Pause Downloads on Drive ▸".
    public var activeDrives: [Drive] {
        var seen: [Drive] = []
        for row in transfers where [.downloading, .queued, .seeding].contains(row.state) || row.isMoving {
            if let drive = drive(of: row), !seen.contains(drive) { seen.append(drive) }
        }
        return seen
    }

    /// The one drive the selection's active items are on, for "Pause Downloads on “X”".
    public func activeDrive(_ ids: Set<String>) -> Drive? {
        let drives = Set(transfers(ids).filter { [.downloading, .queued, .seeding].contains($0.state) || $0.isMoving }.compactMap(drive(of:)))
        return drives.count == 1 ? drives.first : nil
    }

    /// The reliable way to eject: pause everything on the drive with a hold, then say so.
    public func pauseDownloads(on drive: Drive) {
        let plan = VolumePlanner.onUnmount(mountPath: drive.mountPath, items: volumeItems(), ledger: ledger, ejecting: true)
        let items = volumeItems()
        let finishing = items.filter { $0.state == .finishing && DestinationText.mountPath(ofPath: $0.dir) == drive.mountPath }.count
        let (paused, stopped) = (plan.pause.count, !plan.stopSeeding.isEmpty)
        let moving = ledger.entries.values.filter { entry in
            if case .moving(let target)? = entry.relocation { return DestinationText.mountPath(ofPath: target) == drive.mountPath }
            return false
        }.count
        Task {
            await applyVolumePlan(plan)
            notice = DestinationText.ejectNotice(paused: paused, finishing: finishing, moving: moving, stoppedSharing: stopped, drive: drive.name)
            refreshSoon()
        }
    }

    /// Drives that went away with downloads paused on them, for the banners.
    public var disconnectedDrives: [(name: String, paused: Int)] {
        var counts: [(name: String, paused: Int)] = []
        for row in transfers where row.placement?.hold == .disconnected && row.placement?.connected == false
            && (row.state == .paused || row.state == .failed) {
            let name = row.placement!.driveName
            if let i = counts.firstIndex(where: { $0.name == name }) { counts[i].paused += 1 } else { counts.append((name, 1)) }
        }
        return counts
    }
}

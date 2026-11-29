import Foundation
import Observation

public enum ToolPhase: Equatable, Sendable {
    case locating
    case setup(ToolStatus)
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
    case failed(stderrTail: String)
    case manual(command: String)
    case managedByNix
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
    /// The main window's one list: downloads, then finished items.
    public private(set) var transfers: [TransferRow] = []
    public private(set) var totals = TransferTotals.zero
    /// Settings' "Show transfer speeds on the Dock icon". Observable, unlike `settings`.
    public var dockBadge: Bool {
        didSet { settings.dockBadge = dockBadge }
    }
    /// A short message about the last action ("Already in your list"), cleared by the view.
    public var notice: String?
    /// Ids added this session but not yet in a snapshot, so the Download button flips at once.
    public private(set) var pendingIds: Set<String> = []

    /// A newer torlnk on npm, offered with an Update button (never run automatically).
    public private(set) var availableUpdate: SemVer?
    public private(set) var updatePhase: UpdatePhase = .idle
    /// Swapped in tests; the real one asks registry.npmjs.org.
    @ObservationIgnored public var registryFetch: @Sendable () async throws -> Data = UpdateCheck.fetchRegistry

    /// Set by the window: polling backs off while it is hidden.
    public var windowVisible = true {
        didSet { if windowVisible && !oldValue { refreshSoon() } }
    }

    @ObservationIgnored private var searchRunner: SearchRunner?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var engine: EngineProcess?
    @ObservationIgnored private var engineEvents: Task<Void, Never>?
    @ObservationIgnored private(set) var api: TorlinkAPI?
    @ObservationIgnored private var restartedAutomatically = false
    /// Bumped by every engine start; a start that finds it changed gives up its engine.
    @ObservationIgnored private var engineGeneration = 0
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
    /// Swapped in tests; the real one asks macOS.
    @ObservationIgnored public var mountedVolumes: @Sendable () -> [String] = Volumes.mountedPaths

    public init(environment: AppEnvironment, defaults: UserDefaults = .standard) {
        let settings = Settings(defaults: defaults, defaultDownloadDir: environment.defaultDownloadDir)
        self.environment = environment
        self.settings = settings
        self.stateReader = StateFileReader(stateDir: environment.engineStateDir)
        self.downloadDir = settings.downloadDir
        self.engineDir = settings.lastEngineDir ?? settings.downloadDir
        self.recentDestinations = settings.recentDestinations
        self.dockBadge = settings.dockBadge
        self.ledger = DestinationLedger.load(from: environment.ledgerFile)
    }

    // MARK: Tools

    public func locateTools() async {
        toolPhase = .locating
        let status = await ToolLocator.locate(
            home: environment.home, systemDirs: environment.systemDirs, override: settings.torlnkOverride)
        guard case .ready(let tools) = status else {
            await stopEngine()
            toolPhase = .setup(status)
            return
        }
        toolPhase = .ready(tools)
        Task { await checkForUpdateIfDue(tools) }
        searchRunner = SearchRunner(torlnk: tools.torlnk, environment: childEnvironment(tools))
        await startEngine(tools)
    }

    public func useTorlnk(at url: URL) async {
        settings.torlnkOverride = url
        await locateTools()
    }

    /// The installed torlnk when its major version is newer than the app was tested with.
    public var untestedTorlnk: SemVer? {
        guard case .ready(let tools) = toolPhase, ToolLocator.isUntested(tools.torlnkVersion) else { return nil }
        return tools.torlnkVersion
    }

    // MARK: Updating torlink

    private func checkForUpdateIfDue(_ tools: Tools) async {
        if UpdateCheck.isDue(lastCheck: settings.lastUpdateCheck) {
            settings.lastUpdateCheck = Date()
            if let latest = await UpdateCheck.latest(installed: tools.torlnkVersion, fetch: registryFetch) {
                settings.latestKnownTorlnk = latest
            }
        }
        availableUpdate = settings.latestKnownTorlnk.flatMap { $0 > tools.torlnkVersion ? $0 : nil }
    }

    /// The Update button: npm install, then find the tools again and restart the engine.
    public func runUpdate() async {
        guard case .ready(let tools) = toolPhase, updatePhase != .running else { return }
        updatePhase = .running
        switch await TorlinkUpdater(tools: tools).update() {
        case .updated:
            updatePhase = .idle
            availableUpdate = nil
            await locateTools()
        case .failed(let tail):
            updatePhase = .failed(stderrTail: tail)
        case .manual(let command):
            updatePhase = .manual(command: command)
        case .managedByNix:
            updatePhase = .managedByNix
        }
    }

    // MARK: Engine

    private func childEnvironment(_ tools: Tools) -> [String: String] {
        tools.childEnvironment(home: environment.home, stateDir: environment.engineStateDir)
    }

    private func startEngine(_ tools: Tools) async {
        engineGeneration += 1
        let generation = engineGeneration
        await stopEngine()
        guard generation == engineGeneration else { return }
        enginePhase = .starting
        await prepareSpawn()
        guard generation == engineGeneration else { return }
        let engine = EngineProcess(config: EngineConfig(
            torlnk: tools.torlnk,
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
            api = TorlinkAPI(endpoint: endpoint)
            enginePhase = .running
            refreshSoon()
        } catch {
            guard generation == engineGeneration else { return }
            enginePhase = .failed(
                message: "The download engine didn't start.", stderrTail: await engine.stderrTail)
        }
    }

    private func handle(_ event: EngineEvent, from source: EngineProcess) {
        guard source === engine else { return }
        switch event {
        case .recoveredPaused:
            showRecoveredBanner = true
        case .exited(let code, let tail):
            api = nil
            guard case .ready(let tools) = toolPhase else { return }
            if restartedAutomatically {
                enginePhase = .failed(message: "The download engine stopped (exit code \(code)).", stderrTail: tail)
            } else {
                restartedAutomatically = true
                Task { await startEngine(tools) }
            }
        }
    }

    /// Before every spawn: pick `--to` so the engine never starts on a drive that is gone.
    private func prepareSpawn() async {
        let mounted = await Task.detached { [mountedVolumes] in mountedVolumes() }.value
        mountedPaths = mounted
        let choice = EngineDirResolver.resolve(
            last: settings.lastEngineDir, default: downloadDir, fallback: environment.defaultDownloadDir, mounted: mounted)
        engineDir = choice.dir
        if choice.defaultUnavailable { notice = defaultUnavailableNotice }
    }

    private var defaultUnavailableNotice: String {
        let drive = DestinationText.driveName(ofPath: downloadDir.path).map(DestinationText.quoted) ?? "The downloads folder's drive"
        return "\(drive) isn't connected. New downloads go to \(DestinationText.homeRelative(environment.defaultDownloadDir.path, home: environment.home)) until it's back."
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
    }

    /// The Restart button: a fresh start that may auto-restart once again.
    public func restartEngine() async {
        guard case .ready(let tools) = toolPhase else { return }
        restartedAutomatically = false
        await startEngine(tools)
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
        totals = .zero
        if let old { _ = await old.stop() }
    }

    /// Quit: close the pipe so serve flushes its state and exits (downloads resume next launch).
    public func shutdown() async {
        cancelSearch()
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
        let missing = Set(result.finished.filter { !exists($0) }.map(\.id))
        let missingFinal = Set(result.finished.filter { movedPath($0.id).map { !FileManager.default.fileExists(atPath: $0) } ?? false }.map(\.id))
        let rows = PlacementDecorator.apply(
            TransferList.unify(downloads: result.downloads, finished: result.finished, missing: missing),
            ledger: ledger, mounted: mountedPaths, missingFinal: missingFinal)
        driveRelocations(rows)
        if transfers != rows { transfers = rows }
        let newTotals = TransferList.totals(rows, uploadRate: result.uploadRate)
        if totals != newTotals { totals = newTotals }
        pendingIds.subtract(result.downloads.map(\.id) + result.finished.map(\.id))
        runPostMetadataChecks()
        return snapshot
    }

    // MARK: Downloads

    public var activeDownloadCount: Int { downloads.filter(\.isActive).count }

    /// True once the engine knows this info hash (or it was just added).
    public func isKnown(_ id: String) -> Bool {
        let id = id.lowercased()
        return pendingIds.contains(id) || downloads.contains { $0.id == id } || finished.contains { $0.id == id }
    }

    /// A magnet link or info hash typed, pasted or dropped. `destination` nil is the default.
    public func addMagnet(_ text: String, to destination: URL? = nil) {
        let magnet = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = MagnetInput.infoHash(from: magnet) else {
            notice = "That isn't a magnet link or info hash."
            return
        }
        add(.magnet(magnet, id: id, facts: nil), to: destination)
    }

    /// serve caps a request body at 1 MB and base64 adds a third, so 700 KB is the limit.
    public static let maxTorrentFileBytes = 700 * 1024

    public func addTorrentFile(_ url: URL, to destination: URL? = nil) {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= Self.maxTorrentFileBytes else {
            notice = "\(url.lastPathComponent) is too large to add (over 700 KB)."
            return
        }
        guard let data = try? Data(contentsOf: url) else {
            notice = "Couldn't read \(url.lastPathComponent)."
            return
        }
        add(.torrent(data), to: destination)
    }

    /// The seed limit every add carries, unless the user keeps sharing.
    var addSeedTime: String? { settings.keepSharing ? nil : TransferActions.stopSharingSoon }

    /// Runs one user action against the engine, says what went wrong, then polls.
    private func perform(_ work: @escaping @MainActor (TorlinkAPI) async throws -> Void) {
        guard let api else { notice = "The download engine isn't running."; return }
        Task {
            do { try await work(api) } catch { notice = Self.describe(error) }
            refreshSoon()
        }
    }

    public func download(_ result: SearchResult, to destination: URL? = nil) {
        if result.sizeBytes > 0 { knownSizes[result.id.lowercased()] = result.sizeBytes }
        add(.magnet(result.magnet, id: result.id, facts: TorrentFacts(
            name: result.name, totalBytes: result.sizeBytes > 0 ? result.sizeBytes : nil)), to: destination)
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
    public func add(_ source: AddSource, to destination: URL?) {
        guard api != nil else { notice = "The download engine isn't running."; return }
        if let id = source.id { pendingIds.insert(id) }
        _ = enqueueAdd(source, to: destination)
    }

    private func enqueueAdd(_ source: AddSource, to destination: URL?) -> Task<Void, Never> {
        let previous = addChain
        let task = Task { [weak self] in
            await previous?.value
            await self?.runAdd(source, to: destination)
        }
        addChain = task
        return task
    }

    /// Inspect, check, plan, probe, move the engine if needed, add, record.
    private func runAdd(_ source: AddSource, to destination: URL?) async {
        defer { refreshSoon() }
        func drop() { if let id = source.id { pendingIds.remove(id) } }
        let explicit = destination != nil
        var target = (destination ?? downloadDir).standardizedFileURL
        let mounted = await Task.detached { [mountedVolumes] in mountedVolumes() }.value
        mountedPaths = mounted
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

        let facts = source.facts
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
            case .magnet(let magnet, _, _): try await api.add(magnet: magnet, seedTime: seedTime)
            case .torrent(let data): try await api.add(torrent: data, seedTime: seedTime)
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
        mountedPaths = await Task.detached { [mountedVolumes] in mountedVolumes() }.value
        for url in [downloadDir] + recentDestinations where isConnected(url) { _ = await inspect(url) }
    }

    /// The drive holding `url` is mounted.
    public func isConnected(_ url: URL) -> Bool {
        EngineDirResolver.isReachable(url.standardizedFileURL.path, mounted: mountedPaths)
    }

    public func place(_ url: URL) -> DestinationInfo? { places[url.standardizedFileURL.path] }

    private func noteRecent(_ url: URL) {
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

    private func cachedFacts(_ id: String) async -> TorrentFacts? {
        let file = environment.engineStateDir.appendingPathComponent("data/torrents/\(id).torrent")
        return await Task.detached { (try? Data(contentsOf: file)).flatMap(TorrentMetaReader.read) }.value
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
        let findings = await holdFindings(id: d.id, name: d.name, total: d.totalBytes, progress: 0)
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
    private func holdFindings(id: String, name: String, total: Int64?, progress: Int) async -> [CheckResult] {
        guard let entry = ledger[id] else { return [] }
        var facts = await cachedFacts(id) ?? TorrentFacts(name: name, totalBytes: total)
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
        let findings = await holdFindings(id: row.id, name: row.name, total: row.totalBytes, progress: row.progress)
        guard let finding = findings.first else { return resumeClearingHold(row.id) }
        var alert = finding.alert
        alert.buttons = (finding.hold.map { if case .noSpace = $0 { [.resumeAnyway] } else { [] } } ?? []) + [.elsewhere, .cancel]
        switch await ask(alert) {
        case (.resumeAnyway, _):
            resumeClearingHold(row.id)
        case (.elsewhere, let folder?):
            guard let api, let magnet = row.magnet else { return }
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
        var rows = transfers(ids)
        if action == .resume {
            // A user Resume clears any hold; space and size holds are checked again first.
            let rechecked = rows.filter { row in
                switch ledger[row.id]?.hold { case .noSpace?, .fileTooLarge?: row.state == .paused; default: false }
            }
            for row in rechecked { Task { await recheckAndResume(row) } }
            rows.removeAll { row in rechecked.contains { $0.id == row.id } }
            rows.forEach { clearHold($0.id) }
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
        !TransferActions.plan(action, rows: transfers(ids), keepSharing: false).isEmpty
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
        let ids = downloads.map(\.id)
        perform { api in
            for id in ids { try? await api.setSeedTime(id: id, keep ? .clear : .after(TransferActions.stopSharingSoon)) }
        }
    }

    /// The folder a transfer is in: the online drive's folder once moved there.
    public func folder(for row: TransferRow) -> URL {
        if let final = row.placement?.finalPath { return URL(fileURLWithPath: final).deletingLastPathComponent() }
        return row.dir.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? downloadDir
    }

    /// Where a transfer's data is so far, or `.missing`.
    public func locate(_ row: TransferRow) -> FinishedItem {
        if let final = row.placement?.finalPath { return FinishedItemLocator.resolve(url: URL(fileURLWithPath: final)) }
        return FinishedItemLocator.resolve(dir: folder(for: row).path, name: row.name)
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
            guard let entry = ledger[row.id], entry.kind.isOnline, !relocating.contains(row.id) else { continue }
            let source = FinishedItemLocator.path(dir: entry.engineDir, name: row.name)
            switch StagingPlanner.next(entry, rowState: row.state, seeding: row.state == .seeding, sourceExists: source != nil) {
            case .stopSharing:
                if stopRequested.insert(row.id).inserted { control(row.id, .stopSeed) }
            case .move:
                if let source { relocate(row.id, from: source, into: URL(fileURLWithPath: entry.requestedDir, isDirectory: true)) }
            case .markMoved(let path):
                ledger[row.id]?.relocation = .moved(path: path)
                saveLedger()
            case .none, .wait, .done, .awaitRetry:
                break
            }
        }
    }

    /// Off the main actor; the ledger records the target first so a quit mid-move resumes.
    private func relocate(_ id: String, from source: URL, into dir: URL) {
        relocating.insert(id)
        Task { [weak self] in
            let target = await Task.detached { Relocator.target(for: source, into: dir) }.value
            self?.ledger[id]?.relocation = .moving(target: target.path)
            self?.saveLedger()
            let outcome: Relocation
            do {
                try await Task.detached { try Relocator.move(source, to: target) }.value
                outcome = .moved(path: target.path)
            } catch {
                outcome = .failed(message: (error as NSError).localizedFailureReason ?? error.localizedDescription)
            }
            guard let self else { return }
            if self.ledger[id] != nil { self.ledger[id]?.relocation = outcome }
            self.saveLedger()
            self.relocating.remove(id)
            self.stopRequested.remove(id)
            self.refreshSoon()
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
        searchTask = Task { [weak self] in
            do {
                let doc = try await runner.search(query: text, category: category)
                self?.searchPhase = .done(doc)
            } catch is CancellationError {
                // A newer search or a cancel owns the phase now.
            } catch SearchError.failed(_, let tail) {
                self?.searchPhase = .failed(tail.isEmpty ? "torlnk search stopped unexpectedly." : tail)
            } catch {
                self?.searchPhase = .failed(error.localizedDescription)
            }
        }
    }

    public func cancelSearch() {
        searchTask?.cancel()
        searchTask = nil
        if let runner = searchRunner { Task { await runner.cancel() } }
        searchPhase = .idle
    }
}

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

    public init(environment: AppEnvironment, defaults: UserDefaults = .standard) {
        let settings = Settings(defaults: defaults, defaultDownloadDir: environment.defaultDownloadDir)
        self.environment = environment
        self.settings = settings
        self.stateReader = StateFileReader(stateDir: environment.engineStateDir)
        self.downloadDir = settings.downloadDir
        self.dockBadge = settings.dockBadge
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
        let engine = EngineProcess(config: EngineConfig(
            torlnk: tools.torlnk,
            environment: childEnvironment(tools),
            downloadDir: downloadDir,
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

    /// Settings' folder: new downloads go there. Restarts the engine; items already in the
    /// list keep the folder they were added with.
    public func setDownloadDir(_ url: URL) async {
        guard url != downloadDir else { return }
        settings.downloadDir = url
        downloadDir = url
        await restartEngine()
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
        let rows = TransferList.unify(downloads: result.downloads, finished: result.finished, missing: missing)
        if transfers != rows { transfers = rows }
        let newTotals = TransferList.totals(rows, uploadRate: result.uploadRate)
        if totals != newTotals { totals = newTotals }
        pendingIds.subtract(result.downloads.map(\.id) + result.finished.map(\.id))
        return snapshot
    }

    // MARK: Downloads

    public var activeDownloadCount: Int { downloads.filter(\.isActive).count }

    /// True once the engine knows this info hash (or it was just added).
    public func isKnown(_ id: String) -> Bool {
        let id = id.lowercased()
        return pendingIds.contains(id) || downloads.contains { $0.id == id } || finished.contains { $0.id == id }
    }

    /// A magnet link or info hash typed, pasted or dropped.
    public func addMagnet(_ text: String) {
        let magnet = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = MagnetInput.infoHash(from: magnet) else {
            notice = "That isn't a magnet link or info hash."
            return
        }
        add(id: id) { api, seedTime in try await api.add(magnet: magnet, seedTime: seedTime) }
    }

    /// serve caps a request body at 1 MB and base64 adds a third, so 700 KB is the limit.
    public static let maxTorrentFileBytes = 700 * 1024

    public func addTorrentFile(_ url: URL) {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= Self.maxTorrentFileBytes else {
            notice = "\(url.lastPathComponent) is too large to add (over 700 KB)."
            return
        }
        guard let data = try? Data(contentsOf: url) else {
            notice = "Couldn't read \(url.lastPathComponent)."
            return
        }
        add(id: nil) { api, seedTime in try await api.add(torrent: data, seedTime: seedTime) }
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

    public func download(_ result: SearchResult) {
        if result.sizeBytes > 0 { knownSizes[result.id] = result.sizeBytes }
        add(id: result.id) { api, seedTime in try await api.add(magnet: result.magnet, seedTime: seedTime) }
    }

    /// Adds `perform`'s torrent, marking `id` (when known up front) as added straight away.
    func add(id: String?, _ send: @escaping @Sendable (TorlinkAPI, String?) async throws -> AddOutcome) {
        guard api != nil else { notice = "The download engine isn't running."; return }
        if let id { pendingIds.insert(id) }
        let seedTime = addSeedTime
        perform { [weak self] api in
            do {
                if try await send(api, seedTime) == .duplicate { self?.notice = "Already in your list" }
            } catch {
                if let id { self?.pendingIds.remove(id) }
                throw error
            }
        }
    }

    public func pause(_ id: String) { control(id, .pause) }
    public func resume(_ id: String) { control(id, .resume) }
    /// Forget the download; partial files stay on disk.
    public func remove(_ id: String) { control(id, .remove) }
    /// Forget it and delete its files.
    public func deleteFiles(_ id: String) { control(id, .delete) }

    /// torlink has no retry action and re-adding a failed id is a duplicate, so retry is
    /// remove followed by add with the magnet from queue.json.
    public func retry(_ row: DownloadRow) {
        guard let magnet = row.magnet else { return }
        let seedTime = addSeedTime
        perform { api in
            try await api.control(id: row.id, action: .remove)
            try await api.add(magnet: magnet, seedTime: seedTime)
        }
    }

    /// Runs `action` over the transfers with these ids as one request batch. A failing call
    /// doesn't stop the rest (Pause All with one gone item still pauses the others).
    public func apply(_ action: TransferAction, to ids: Set<String>) {
        let calls = TransferActions.plan(action, rows: transfers(ids), keepSharing: settings.keepSharing)
        guard !calls.isEmpty else { return }
        perform { api in
            var firstError: Error?
            for call in calls {
                do {
                    switch call {
                    case .control(let id, let action): try await api.control(id: id, action: action)
                    case .setSeedTime(let id, let limit): try await api.setSeedTime(id: id, limit)
                    case .add(let magnet, let seedTime): try await api.add(magnet: magnet, seedTime: seedTime)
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

    /// The folder a transfer downloads into.
    public func folder(for row: TransferRow) -> URL {
        row.dir.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? downloadDir
    }

    /// Where a transfer's data is so far, or `.missing`.
    public func locate(_ row: TransferRow) -> FinishedItem {
        FinishedItemLocator.resolve(dir: folder(for: row).path, name: row.name)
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
        FinishedItemLocator.path(dir: folder(for: row).path, name: row.name) != nil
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

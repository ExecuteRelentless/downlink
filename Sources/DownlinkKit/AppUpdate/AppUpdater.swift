import Foundation
import Observation

/// Downlink's own updates from GitHub Releases: check daily, offer, download and verify on
/// Install, stage and swap on Restart to Update. Nothing installs without both clicks. Every
/// side effect is an injected closure, so the whole phase machine runs in tests.
@MainActor @Observable
public final class AppUpdater {
    /// Where the offer stands; the banner, sheet and menus follow it.
    public enum Phase: Equatable, Sendable {
        case idle
        case offer(UpdateManifest)
        case downloading(UpdateManifest, received: Int64)
        case ready(UpdateManifest, dmg: URL)
        /// Staging the new copy, just before the restart.
        case preparing(UpdateManifest)
        /// The offer stays; `canRetry` is false for a refusal that Try Again can't fix.
        case failed(UpdateManifest, Failure)
        case needsNewerMacOS(UpdateManifest)
    }

    public struct Failure: Equatable, Sendable {
        public var message: String
        public var canRetry: Bool

        public init(message: String, canRetry: Bool) {
            self.message = message
            self.canRetry = canRetry
        }
    }

    /// What the last swap left behind, shown as a banner at launch.
    public struct InstallFailure: Equatable, Sendable {
        public var message: String
        /// The verified disk image, for a drag install.
        public var diskImage: URL?

        public init(message: String, diskImage: URL?) {
            self.message = message
            self.diskImage = diskImage
        }
    }

    /// The answer to one check, for the manual check's alert.
    public enum CheckResult: Equatable, Sendable {
        case upToDate, offer, needsNewerMacOS, couldNotCheck, disabled
    }

    /// Every side effect, swapped for fakes in tests; `.live` is the real one.
    public struct Effects: Sendable {
        public var fetch: @Sendable (URL) async throws -> Data
        /// (DMG URL, the signed entry, the `app-updates` folder, progress) -> the verified file.
        public var download: @Sendable (URL, UpdateManifest.DMG, URL, @escaping @Sendable (Int64) -> Void) async throws -> URL
        /// (`app-updates`, the DMG, its version, the plan) -> the staged copy.
        public var stage: @Sendable (URL, URL, String, InstallPlan) async throws -> URL
        /// (the running bundle, why updates are off) -> the plan or a refusal.
        public var plan: @Sendable (URL?, String?) -> Result<InstallPlan, InstallPlan.Refusal>
        /// Starts a process that outlives the app: tool, arguments, log file.
        public var launch: @Sendable (URL, [String], URL) throws -> Void
        /// Lets go of a mount left by a crash, before the launch sweep removes its folder.
        public var detach: @Sendable (URL) async -> Void
        public var macOS: SemVer
        public var now: @Sendable () -> Date

        public init(fetch: @escaping @Sendable (URL) async throws -> Data,
                    download: @escaping @Sendable (URL, UpdateManifest.DMG, URL, @escaping @Sendable (Int64) -> Void) async throws -> URL,
                    stage: @escaping @Sendable (URL, URL, String, InstallPlan) async throws -> URL,
                    plan: @escaping @Sendable (URL?, String?) -> Result<InstallPlan, InstallPlan.Refusal>,
                    launch: @escaping @Sendable (URL, [String], URL) throws -> Void,
                    detach: @escaping @Sendable (URL) async -> Void,
                    macOS: SemVer, now: @escaping @Sendable () -> Date) {
            self.fetch = fetch
            self.download = download
            self.stage = stage
            self.plan = plan
            self.launch = launch
            self.detach = detach
            self.macOS = macOS
            self.now = now
        }

        public static let live = Effects(
            fetch: { try await AppUpdateFetch.data(from: $0, limit: SignedUpdate.maxEnvelopeBytes) },
            download: { url, dmg, dir, progress in
                try await DownloadVerifier.download(AppUpdateFetch.chunks(from: url), dmg, into: dir, progress: progress)
            },
            stage: { updates, dmg, version, plan in
                try await AppUpdateStager(updates: updates).stage(dmg: dmg, version: version, plan: plan)
            },
            plan: { InstallPlan.make(bundle: $0, disabledReason: $1) },
            launch: { try DetachedLauncher.spawn($0, $1, log: $2) },
            detach: { mount in
                _ = try? await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/hdiutil"), ["detach", "-force", mount.path],
                                                 timeout: .seconds(30))
            },
            macOS: AppUpdateCheck.currentMacOS,
            now: { Date() })
    }

    public private(set) var phase: Phase = .idle
    /// Later: the banner stays away until the next launch or daily check.
    public private(set) var hidden = false
    public private(set) var checking = false
    public private(set) var lastChecked: Date?
    /// "Downlink is now 1.2.1.", after a swap that worked.
    public var installNotice: String?
    public var installFailure: InstallFailure?
    /// Set once Restart to Update has spawned the swap; the quit alert is skipped.
    public private(set) var restartConfirmed = false
    /// Why updates are off in this build (D5), or nil.
    public let disabledReason: String?
    public let runningVersion: SemVer?
    public let feed: AppUpdateFeed
    public var autoCheck: Bool {
        didSet { settings.autoCheckAppUpdates = autoCheck }
    }
    /// Set by the app: quits so the swap can run.
    @ObservationIgnored public var onRestart: (() -> Void)?

    @ObservationIgnored private let environment: AppEnvironment
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let trustedKeys: [String]
    @ObservationIgnored private let effects: Effects
    @ObservationIgnored private var installTask: Task<Void, Never>?
    @ObservationIgnored private var checkTask: Task<CheckResult, Never>?

    public init(environment: AppEnvironment, settings: Settings, trustedKeys: [String] = UpdateTrust.publicKeys,
                effects: Effects = .live) {
        self.environment = environment
        self.settings = settings
        self.trustedKeys = trustedKeys
        self.effects = effects
        self.runningVersion = environment.appVersion
        self.feed = AppUpdateFeed(base: environment.updateBase)
        self.autoCheck = settings.autoCheckAppUpdates
        self.lastChecked = settings.lastAppUpdateCheck
        self.disabledReason = Self.disabledReason(environment, trustedKeys: trustedKeys)
    }

    /// Off without an `.app` bundle (`swift run`), for any other bundle id, with no trusted key,
    /// or when the bundle's version can't be read.
    nonisolated static func disabledReason(_ environment: AppEnvironment, trustedKeys: [String]) -> String? {
        guard environment.appBundle != nil, environment.appVersion != nil else { return AppUpdateText.noBundle }
        guard environment.bundleID == UpdateTrust.bundleID else { return AppUpdateText.wrongBundleID }
        guard !trustedKeys.isEmpty else { return AppUpdateText.noKeys }
        return nil
    }

    private var updates: URL { environment.appUpdates }
    private var cachedEnvelope: URL { updates.appendingPathComponent("update.json") }
    private var resultFile: URL { updates.appendingPathComponent("install-result") }

    /// The offered (or failed, or ready) release.
    public var manifest: UpdateManifest? {
        switch phase {
        case .idle: nil
        case .offer(let m), .downloading(let m, _), .ready(let m, _), .preparing(let m), .failed(let m, _), .needsNewerMacOS(let m): m
        }
    }

    /// An installable offer exists (the menus' "Update to Downlink 1.2.1…").
    public var offeredVersion: String? {
        if case .needsNewerMacOS = phase { return nil }
        return manifest?.version
    }

    // MARK: Launch

    /// At launch, before and independent of the engine: the last swap's result, the sweep, the
    /// cached offer, then the daily check if it is due.
    public func start() async {
        guard disabledReason == nil else { return }
        let rescue = readInstallResult()
        await sweep(keepingStages: rescue)
        loadCachedOffer()
        await checkIfDue()
    }

    /// True when the swap could not put the old copy back: its stage folder then holds the
    /// only copy and the sweep must leave it.
    private func readInstallResult() -> Bool {
        switch InstallResult.take(resultFile) {
        case .installed(let version) where version == runningVersion?.description:
            installNotice = "Downlink is now \(version)."
        case .failed("restore", let message):
            let path = message.firstMatch(of: /The previous copy is in (.+)/).map { String($0.1) } ?? message
            installFailure = InstallFailure(message: AppUpdateText.restoreFailed(path), diskImage: nil)
            return true
        case .failed(let step, let message):
            // mv's message comes from strerror, which macOS doesn't translate.
            let blocked = step == "aside" && message.contains("Operation not permitted")
            installFailure = InstallFailure(message: blocked ? AppUpdateText.appManagement : AppUpdateText.swapFailed,
                                            diskImage: nil)
        default:
            break
        }
        return false
    }

    /// Stale stage folders beside the bundle, mounts and `.part` files from a crash, and disk
    /// images of versions this copy already has.
    private func sweep(keepingStages: Bool) async {
        let fm = FileManager.default
        if !keepingStages, let parent = environment.appBundle?.deletingLastPathComponent() {
            for name in (try? fm.contentsOfDirectory(atPath: parent.path)) ?? []
            where name.hasPrefix(InstallPlan.stagePrefix) && name.hasSuffix(".noindex") {
                try? fm.removeItem(at: parent.appendingPathComponent(name))
            }
        }
        for name in (try? fm.contentsOfDirectory(atPath: updates.path)) ?? [] {
            let url = updates.appendingPathComponent(name)
            if name.hasPrefix("mount-") {
                await effects.detach(url)
                rmdir(url.path)  // never recursive: a mount that is still there stays
            } else if name.hasSuffix(".part") {
                try? fm.removeItem(at: url)
            } else if let match = name.wholeMatch(of: /Downlink-(\d+\.\d+\.\d+)\.dmg/),
                      let version = SemVer(parsing: String(match.1)), let running = runningVersion, version <= running {
                try? fm.removeItem(at: url)
            }
        }
    }

    /// The last verified envelope, verified again: UserDefaults is never trusted for an offer.
    private func loadCachedOffer() {
        guard let data = try? Data(contentsOf: cachedEnvelope) else { return }
        guard let manifest = try? SignedUpdate.verify(data, trustedKeys: trustedKeys), let running = runningVersion else {
            try? FileManager.default.removeItem(at: cachedEnvelope)
            return
        }
        switch AppUpdateCheck.evaluate(manifest, running: running, macOS: effects.macOS) {
        case .offer(let m): phase = .offer(m)
        case .needsNewerMacOS(let m): phase = .needsNewerMacOS(m)
        case .upToDate, .invalid: try? FileManager.default.removeItem(at: cachedEnvelope)
        }
        if installFailure != nil, let manifest = self.manifest {
            let dmg = updates.appendingPathComponent(manifest.dmg.name)
            if FileManager.default.fileExists(atPath: dmg.path) { installFailure?.diskImage = dmg }
        }
    }

    // MARK: Checking

    /// At launch and on activation: only with the toggle on and 24 h since the last check.
    public func checkIfDue() async {
        guard disabledReason == nil, !checking,
              AppUpdateCheck.isDue(lastCheck: settings.lastAppUpdateCheck, autoCheck: autoCheck, now: effects.now()) else { return }
        _ = await check()
    }

    /// One request for `update.json`; a check already running is shared, not repeated. A failure
    /// never clears an offer already shown.
    @discardableResult
    public func check() async -> CheckResult {
        guard disabledReason == nil, let running = runningVersion else { return .disabled }
        if let checkTask { return await checkTask.value }
        let task = Task { await self.fetchAndEvaluate(running: running) }
        checkTask = task
        checking = true
        let result = await task.value
        checkTask = nil
        checking = false
        return result
    }

    private func fetchAndEvaluate(running: SemVer) async -> CheckResult {
        let now = effects.now()
        settings.lastAppUpdateCheck = now
        lastChecked = now
        guard let data = try? await effects.fetch(feed.manifestURL),
              let manifest = try? SignedUpdate.verify(data, trustedKeys: trustedKeys) else { return .couldNotCheck }
        let outcome = AppUpdateCheck.evaluate(manifest, running: running, macOS: effects.macOS)
        if busy { return outcome.result }
        switch outcome {
        case .offer(let m):
            if self.manifest != m || phase == .needsNewerMacOS(m) { phase = .offer(m) }
            hidden = false
            cache(data)
        case .needsNewerMacOS(let m):
            phase = .needsNewerMacOS(m)
            cache(data)
        case .upToDate:
            phase = .idle
            try? FileManager.default.removeItem(at: cachedEnvelope)
        case .invalid:
            return .couldNotCheck
        }
        return outcome.result
    }

    private var busy: Bool {
        switch phase {
        case .downloading, .preparing: true
        default: false
        }
    }

    private func cache(_ envelope: Data) {
        try? FileManager.default.createDirectory(at: updates, withIntermediateDirectories: true)
        try? envelope.write(to: cachedEnvelope, options: .atomic)
    }

    // MARK: Installing

    /// Install: the plan first, then a verified download (or a verified copy already here).
    public func install() async {
        guard installTask == nil, let manifest else { return }
        switch phase {
        case .offer, .failed: break
        default: return
        }
        installFailure = nil
        if case .failure(let refusal) = effects.plan(environment.appBundle, disabledReason) {
            phase = .failed(manifest, Failure(message: AppUpdateText.refusal(refusal), canRetry: false))
            return
        }
        phase = .downloading(manifest, received: 0)
        let updates = self.updates
        let download = effects.download
        let url = feed.dmgURL(manifest)
        let report: @Sendable (Int64) -> Void = { received in Task { @MainActor in self.progressed(manifest, received) } }
        let task = Task { [weak self] in
            let result: Result<URL, Error>
            if let cached = await Task.detached(operation: { DownloadVerifier.cached(manifest.dmg, in: updates) }).value {
                result = .success(cached)
            } else {
                do {
                    result = .success(try await download(url, manifest.dmg, updates, report))
                } catch {
                    result = .failure(error)
                }
            }
            guard let self else { return }
            self.installTask = nil
            switch result {
            case .success(let dmg): self.phase = .ready(manifest, dmg: dmg)
            // First: a cancelled download stream just ends, which reads as a short file.
            case .failure where Task.isCancelled:
                self.phase = .offer(manifest)
            case .failure(let error as DownloadVerifier.Failure) where error == .mismatch:
                self.phase = .failed(manifest, Failure(message: AppUpdateText.incomplete, canRetry: true))
            case .failure:
                self.phase = .failed(manifest, Failure(message: AppUpdateText.couldNotDownload, canRetry: true))
            }
        }
        installTask = task
        await task.value
    }

    private func progressed(_ manifest: UpdateManifest, _ received: Int64) {
        guard case .downloading(let current, let shown) = phase, current == manifest, received > shown else { return }
        phase = .downloading(manifest, received: received)
    }

    /// Stops the download; the `.part` file is removed and the offer stays.
    public func cancel() { installTask?.cancel() }

    public func later() { hidden = true }

    // MARK: Restart to Update

    /// Stages the new copy beside the bundle, starts `swap.sh`, then quits through `onRestart`.
    /// Any failure here changes nothing outside `app-updates/` and the stage folder.
    public func restartToUpdate() async {
        guard case .ready(let manifest, let dmg) = phase else { return }
        let plan: InstallPlan
        switch effects.plan(environment.appBundle, disabledReason) {
        case .success(let p): plan = p
        case .failure(let refusal):
            phase = .failed(manifest, Failure(message: AppUpdateText.refusal(refusal), canRetry: false))
            return
        }
        phase = .preparing(manifest)
        do {
            _ = try await effects.stage(updates, dmg, manifest.version, plan)
        } catch let failure as AppUpdateStager.Failure {
            phase = .failed(manifest, Failure(message: AppUpdateText.stageFailure(failure), canRetry: true))
            return
        } catch {
            phase = .failed(manifest, Failure(message: AppUpdateText.couldNotPrepare, canRetry: true))
            return
        }
        let script = updates.appendingPathComponent("swap.sh")
        do {
            try BundleSwap.script.write(to: script, atomically: true, encoding: .utf8)
            let args = BundleSwap.arguments(pid: ProcessInfo.processInfo.processIdentifier, enginePidFile: environment.pidFile,
                                            target: plan.target, stageDir: plan.stageDir, resultFile: resultFile,
                                            version: manifest.version)
            try effects.launch(URL(fileURLWithPath: "/bin/sh"), [script.path] + args, updates.appendingPathComponent("install.log"))
        } catch {
            try? FileManager.default.removeItem(at: plan.stageDir)
            phase = .failed(manifest, Failure(message: AppUpdateText.couldNotPrepare, canRetry: true))
            return
        }
        restartConfirmed = true
        onRestart?()
    }
}

private extension AppUpdateCheck.Outcome {
    var result: AppUpdater.CheckResult {
        switch self {
        case .upToDate: .upToDate
        case .offer: .offer
        case .needsNewerMacOS: .needsNewerMacOS
        case .invalid: .couldNotCheck
        }
    }
}

import CryptoKit
import Foundation
import Testing
import DownlinkKit

/// Fakes for every side effect the updater has, counting what was asked of them.
final class UpdaterFakes: @unchecked Sendable {
    private let lock = NSLock()
    private var _fetches: [URL] = []
    private var _downloads: [URL] = []
    private var _stages = 0
    private var _launches: [(URL, [String], URL)] = []
    private var _detaches: [URL] = []
    var envelope: Result<Data, Error> = .failure(URLError(.notConnectedToInternet))
    var fetchGate: AsyncStream<Void>?
    var downloadResult: (@Sendable (URL) throws -> Data)?
    var downloadGate: AsyncStream<Void>?
    var stageError: AppUpdateStager.Failure?
    var plan: Result<InstallPlan, InstallPlan.Refusal>?

    var fetches: [URL] { lock.withLock { _fetches } }
    var downloads: [URL] { lock.withLock { _downloads } }
    var stages: Int { lock.withLock { _stages } }
    var launches: [(URL, [String], URL)] { lock.withLock { _launches } }
    var detaches: [URL] { lock.withLock { _detaches } }

    func effects(macOS: SemVer = SemVer(15, 4, 0), now: Date) -> AppUpdater.Effects {
        AppUpdater.Effects(
            fetch: { url in
                self.lock.withLock { self._fetches.append(url) }
                if let gate = self.fetchGate { for await _ in gate { break } }
                return try self.envelope.get()
            },
            download: { url, dmg, dir, progress in
                self.lock.withLock { self._downloads.append(url) }
                if let gate = self.downloadGate { for await _ in gate { break } }
                // Like AppUpdateFetch.chunks: a cancelled stream just ends, short.
                let body = Task.isCancelled ? Data() : try self.downloadResult?(url) ?? Data()
                return try await DownloadVerifier.download(AsyncStream { $0.yield(body); $0.finish() }, dmg, into: dir, progress: progress)
            },
            stage: { _, _, _, plan in
                self.lock.withLock { self._stages += 1 }
                if let error = self.stageError { throw error }
                return plan.stagedApp
            },
            plan: { bundle, disabled in
                self.plan ?? InstallPlan.make(bundle: bundle, volumeReadOnly: false, parentWritable: true,
                                              freeBytes: nil, disabledReason: disabled)
            },
            launch: { tool, args, log in self.lock.withLock { self._launches.append((tool, args, log)) } },
            detach: { mount in self.lock.withLock { self._detaches.append(mount) } },
            macOS: macOS,
            now: { now })
    }
}

@MainActor
@Suite struct AppUpdaterTests {
    let dir: TempDir
    let defaults: UserDefaults
    let signer = TestSigner()
    let fakes = UpdaterFakes()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    /// 1 MB, the smallest disk image the check accepts.
    let body = Data((0..<1_000_000).map { UInt8($0 % 253) })

    init() throws {
        dir = try TempDir()
        defaults = UserDefaults(suiteName: dir.path("defaults").path)!
    }

    var bundle: URL { dir.path("Apps/Downlink.app") }
    var updates: URL { dir.path("state/app-updates") }

    func environment(bundle: URL? = nil, bundleID: String? = UpdateTrust.bundleID, version: SemVer? = SemVer(1, 2, 0)) -> AppEnvironment {
        AppEnvironment(home: dir.url, stateRoot: dir.path("state"), defaultDownloadDir: dir.path("dl"),
                       appBundle: bundle ?? self.bundle, bundleID: bundleID, appVersion: version)
    }

    func updater(_ env: AppEnvironment? = nil, keys: [String]? = nil, macOS: SemVer = SemVer(15, 4, 0)) -> AppUpdater {
        AppUpdater(environment: env ?? environment(), settings: Settings(defaults: defaults, defaultDownloadDir: dir.path("dl")),
                   trustedKeys: keys ?? [signer.publicKey], effects: fakes.effects(macOS: macOS, now: now))
    }

    func signed(_ version: String = "1.2.1", minOS: String = "15.0", sha: String? = nil) throws -> Data {
        let digest = sha ?? SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        return try signer.envelope(TestSigner.manifest(version: version, size: Int64(body.count), sha256: digest, minOS: minOS))
    }

    func offering(_ version: String = "1.2.1") throws {
        fakes.envelope = .success(try signed(version))
        let body = self.body
        fakes.downloadResult = { _ in body }
    }

    // MARK: Off for development builds (D5)

    @Test func developmentBuildsAreOffAndNeverFetch() async throws {
        try offering()
        let cases: [(AppEnvironment, [String])] = [
            (AppEnvironment(home: dir.url, stateRoot: dir.path("state"), defaultDownloadDir: dir.path("dl")), [signer.publicKey]),
            (environment(bundleID: "com.executerelentless.downlink.debug"), [signer.publicKey]),
            (environment(), []),
            (environment(version: nil), [signer.publicKey]),
        ]
        for (env, keys) in cases {
            let updater = updater(env, keys: keys)
            #expect(updater.disabledReason != nil)
            #expect(await updater.check() == .disabled)
        }
        #expect(fakes.fetches.isEmpty)
        #expect(updater().disabledReason == nil)
    }

    // MARK: Checking

    @Test func aNewerReleaseIsOfferedCachedAndTimed() async throws {
        try offering()
        let updater = updater()
        #expect(await updater.check() == .offer)
        #expect(fakes.fetches == [URL(string: "https://github.com/ExecuteRelentless/downlink/releases/latest/download/update.json")!])
        guard case .offer(let manifest) = updater.phase else { Issue.record("no offer"); return }
        #expect(manifest.version == "1.2.1")
        #expect(updater.lastChecked == now)
        #expect(FileManager.default.fileExists(atPath: updates.appendingPathComponent("update.json").path))
    }

    @Test func upToDateCouldNotCheckAndNewerMacOS() async throws {
        let updater = updater()
        fakes.envelope = .success(try signed("1.2.0"))
        #expect(await updater.check() == .upToDate)
        #expect(updater.phase == .idle)
        fakes.envelope = .failure(URLError(.timedOut))
        #expect(await updater.check() == .couldNotCheck)
        fakes.envelope = .success(try TestSigner().envelope(TestSigner.manifest()))
        #expect(await updater.check() == .couldNotCheck, "an unverifiable envelope is not an answer")
        fakes.envelope = .success(try signed(minOS: "16.0"))
        #expect(await updater.check() == .needsNewerMacOS)
        guard case .needsNewerMacOS(let manifest) = updater.phase else { Issue.record("no macOS phase"); return }
        #expect(AppUpdateText.needsMacOS(manifest) == "Downlink 1.2.1 needs macOS 16 or later.")
    }

    @Test func aFailedCheckKeepsTheOffer() async throws {
        try offering()
        let updater = updater()
        _ = await updater.check()
        fakes.envelope = .failure(URLError(.notConnectedToInternet))
        #expect(await updater.check() == .couldNotCheck)
        guard case .offer = updater.phase else { Issue.record("offer lost"); return }
    }

    @Test func theAutomaticCheckRunsOnceADayAndOnlyWithTheToggleOn() async throws {
        try offering()
        let updater = updater()
        await updater.checkIfDue()
        await updater.checkIfDue()
        #expect(fakes.fetches.count == 1)
        defaults.set(now.addingTimeInterval(-25 * 3600), forKey: "lastAppUpdateCheck")
        updater.autoCheck = false
        await updater.checkIfDue()
        #expect(fakes.fetches.count == 1)
        #expect(defaults.bool(forKey: "autoCheckAppUpdates") == false)
        updater.autoCheck = true
        await updater.checkIfDue()
        #expect(fakes.fetches.count == 2)
    }

    @Test func aManualCheckDuringAnAutomaticOneSharesItsAnswer() async throws {
        try offering()
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        fakes.fetchGate = gate
        let updater = updater()
        let automatic = Task { await updater.check() }
        while fakes.fetches.isEmpty { await Task.yield() }
        let manual = Task { await updater.check() }
        await Task.yield()
        open.yield()
        open.finish()
        #expect(await automatic.value == .offer)
        #expect(await manual.value == .offer)
        #expect(fakes.fetches.count == 1)
    }

    @Test func laterHidesTheOfferUntilTheNextCheckFindsIt() async throws {
        try offering()
        let updater = updater()
        _ = await updater.check()
        updater.later()
        #expect(updater.hidden)
        _ = await updater.check()
        #expect(!updater.hidden)
    }

    // MARK: Installing

    @Test func installDownloadsVerifiesAndIsReady() async throws {
        try offering()
        let updater = updater()
        _ = await updater.check()
        await updater.install()
        #expect(fakes.downloads == [URL(string: "https://github.com/ExecuteRelentless/downlink/releases/download/v1.2.1/Downlink-1.2.1.dmg")!])
        guard case .ready(_, let dmg) = updater.phase else { Issue.record("not ready: \(updater.phase)"); return }
        #expect(dmg == updates.appendingPathComponent("Downlink-1.2.1.dmg"))
    }

    @Test func aVerifiedDiskImageAlreadyThereIsReused() async throws {
        try offering()
        try FileManager.default.createDirectory(at: updates, withIntermediateDirectories: true)
        try body.write(to: updates.appendingPathComponent("Downlink-1.2.1.dmg"))
        let updater = updater()
        _ = await updater.check()
        await updater.install()
        #expect(fakes.downloads.isEmpty)
        guard case .ready = updater.phase else { Issue.record("not ready"); return }
    }

    @Test func aChangedDownloadFailsButKeepsTheOffer() async throws {
        try offering()
        fakes.downloadResult = { _ in Data(count: 1_000_000) }
        let updater = updater()
        _ = await updater.check()
        await updater.install()
        guard case .failed(let manifest, let failure) = updater.phase else { Issue.record("not failed"); return }
        #expect(manifest.version == "1.2.1")
        #expect(failure == .init(message: AppUpdateText.incomplete, canRetry: true))
        #expect(!FileManager.default.fileExists(atPath: updates.appendingPathComponent("Downlink-1.2.1.dmg.part").path))
    }

    @Test func cancelGoesBackToTheOffer() async throws {
        try offering()
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        fakes.downloadGate = gate
        let updater = updater()
        _ = await updater.check()
        let install = Task { await updater.install() }
        while fakes.downloads.isEmpty { await Task.yield() }
        guard case .downloading = updater.phase else { Issue.record("not downloading"); return }
        updater.cancel()
        open.yield()
        await install.value
        guard case .offer = updater.phase else { Issue.record("not back to the offer: \(updater.phase)"); return }
    }

    @Test func aRefusedPlanSaysWhyWithoutDownloading() async throws {
        try offering()
        fakes.plan = .failure(.notWritable)
        let updater = updater()
        _ = await updater.check()
        await updater.install()
        guard case .failed(_, let failure) = updater.phase else { Issue.record("not refused"); return }
        #expect(failure == .init(message: AppUpdateText.refusal(.notWritable), canRetry: false))
        #expect(fakes.downloads.isEmpty)
    }

    // MARK: Restart to Update

    @Test func restartStagesWritesTheScriptLaunchesItThenQuits() async throws {
        try offering()
        let updater = updater()
        var quits = 0
        updater.onRestart = { quits += 1 }
        _ = await updater.check()
        await updater.install()
        await updater.restartToUpdate()
        #expect(fakes.stages == 1)
        let script = updates.appendingPathComponent("swap.sh")
        #expect(try String(contentsOf: script, encoding: .utf8) == BundleSwap.script)
        let launch = try #require(fakes.launches.first)
        #expect(launch.0.path == "/bin/sh")
        #expect(launch.1.first == script.path)
        #expect(Array(launch.1.dropFirst()).count == 7)
        #expect(launch.1[1] == String(ProcessInfo.processInfo.processIdentifier))
        #expect(launch.1[2] == dir.path("state/engine.pid").path)
        #expect(launch.1[3] == bundle.path)
        #expect(launch.1[5] == updates.appendingPathComponent("install-result").path)
        #expect(launch.1[6] == "1.2.1")
        #expect(launch.1[7] == "/usr/bin/open")
        #expect(launch.2 == updates.appendingPathComponent("install.log"))
        #expect(updater.restartConfirmed)
        #expect(quits == 1)
    }

    @Test func aStagingFailureSaysUnverifiedAndDoesNotQuit() async throws {
        try offering()
        fakes.stageError = .wrongVersion
        let updater = updater()
        var quits = 0
        updater.onRestart = { quits += 1 }
        _ = await updater.check()
        await updater.install()
        await updater.restartToUpdate()
        guard case .failed(_, let failure) = updater.phase else { Issue.record("not failed"); return }
        #expect(failure.message == AppUpdateText.unverified)
        #expect(fakes.launches.isEmpty)
        #expect(quits == 0)
        #expect(!updater.restartConfirmed)
    }

    // MARK: Launch

    @Test func theCachedEnvelopeIsReverifiedAtLaunch() async throws {
        try offering()
        _ = await updater().check()
        defaults.set(now, forKey: "lastAppUpdateCheck")
        let relaunched = updater()
        await relaunched.start()
        #expect(fakes.fetches.count == 1, "not due: the offer comes from the cache")
        guard case .offer = relaunched.phase else { Issue.record("no offer from the cache"); return }

        let rotated = updater(keys: [TestSigner().publicKey])
        await rotated.start()
        #expect(rotated.phase == .idle, "a cache no trusted key signed is dropped")
        #expect(!FileManager.default.fileExists(atPath: updates.appendingPathComponent("update.json").path))
    }

    @Test func anInstalledResultBecomesANotice() async throws {
        try FileManager.default.createDirectory(at: updates, withIntermediateDirectories: true)
        try "installed version=1.2.0\n".write(to: updates.appendingPathComponent("install-result"), atomically: true, encoding: .utf8)
        defaults.set(false, forKey: "autoCheckAppUpdates")
        let updater = updater()
        await updater.start()
        #expect(updater.installNotice == "Downlink is now 1.2.0.")
        #expect(updater.installFailure == nil)
        #expect(!FileManager.default.fileExists(atPath: updates.appendingPathComponent("install-result").path))
    }

    @Test func aBlockedSwapBecomesTheAppManagementBannerWithTheDiskImage() async throws {
        try offering()
        _ = await updater().check()
        try body.write(to: updates.appendingPathComponent("Downlink-1.2.1.dmg"))
        try "failed step=aside\nmv: rename x to y: Operation not permitted\n"
            .write(to: updates.appendingPathComponent("install-result"), atomically: true, encoding: .utf8)
        defaults.set(now, forKey: "lastAppUpdateCheck")
        let updater = updater()
        await updater.start()
        #expect(updater.installFailure == .init(message: AppUpdateText.appManagement,
                                                diskImage: updates.appendingPathComponent("Downlink-1.2.1.dmg")))
        guard case .offer = updater.phase else { Issue.record("Try Again needs the offer"); return }
    }

    @Test func aFailedRestoreKeepsTheRescueCopyAndSaysWhere() async throws {
        let stage = dir.path("Apps/.Downlink-update-0000.noindex")
        try FileManager.default.createDirectory(at: stage.appendingPathComponent("previous.app"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: updates, withIntermediateDirectories: true)
        try "failed step=restore\nmv: busy\nThe previous copy is in \(stage.path)/previous.app\n"
            .write(to: updates.appendingPathComponent("install-result"), atomically: true, encoding: .utf8)
        defaults.set(false, forKey: "autoCheckAppUpdates")
        let updater = updater()
        await updater.start()
        #expect(FileManager.default.fileExists(atPath: stage.appendingPathComponent("previous.app").path))
        #expect(updater.installFailure == .init(message: AppUpdateText.restoreFailed(stage.appendingPathComponent("previous.app").path), diskImage: nil))
    }

    @Test func otherSwapFailuresSayNothingChanged() async throws {
        try FileManager.default.createDirectory(at: updates, withIntermediateDirectories: true)
        try "failed step=wait\n".write(to: updates.appendingPathComponent("install-result"), atomically: true, encoding: .utf8)
        defaults.set(false, forKey: "autoCheckAppUpdates")
        let updater = updater()
        await updater.start()
        #expect(updater.installFailure == .init(message: AppUpdateText.swapFailed, diskImage: nil))
    }

    @Test func launchSweepsLeftoversButKeepsTheOfferedDiskImage() async throws {
        try offering()
        _ = await updater().check()
        let fm = FileManager.default
        let stale = dir.path("Apps/.Downlink-update-0000.noindex/Downlink.app")
        try fm.createDirectory(at: stale, withIntermediateDirectories: true)
        try fm.createDirectory(at: updates.appendingPathComponent("mount-1234"), withIntermediateDirectories: true)
        try Data().write(to: updates.appendingPathComponent("Downlink-1.2.1.dmg.part"))
        try Data().write(to: updates.appendingPathComponent("Downlink-1.1.0.dmg"))
        try Data().write(to: updates.appendingPathComponent("Downlink-1.2.1.dmg"))
        try fm.createDirectory(at: dir.path("Apps/Other.noindex"), withIntermediateDirectories: true)
        defaults.set(now, forKey: "lastAppUpdateCheck")
        await updater().start()
        #expect(!fm.fileExists(atPath: dir.path("Apps/.Downlink-update-0000.noindex").path))
        #expect(fm.fileExists(atPath: dir.path("Apps/Other.noindex").path))
        #expect(fakes.detaches.map(\.path) == [updates.appendingPathComponent("mount-1234").path])
        #expect(try fm.contentsOfDirectory(atPath: updates.path).sorted() == ["Downlink-1.2.1.dmg", "update.json"])
    }

    // MARK: QuitPrompt

    @Test func quitAndRestartAskOnlyWithActiveDownloads() {
        #expect(QuitPrompt.quit(activeDownloads: 0) == nil)
        #expect(QuitPrompt.restart(activeDownloads: 0) == nil)
        #expect(QuitPrompt.quit(activeDownloads: 2) == QuitPrompt(
            title: "Quit Downlink?", message: "Downloads pause and pick up next time. Sharing stops while Downlink is closed.", confirm: "Quit"))
        #expect(QuitPrompt.restart(activeDownloads: 1) == QuitPrompt(
            title: "Restart Downlink to update?", message: "Downloads pause and pick up when Downlink reopens.", confirm: "Restart"))
    }
}

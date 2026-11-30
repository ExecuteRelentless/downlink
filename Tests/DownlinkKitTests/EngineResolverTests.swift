import Foundation
import Testing
import DownlinkKit

/// Which engine the app tries first, second and last. Pure: nothing runs, nothing is read.
@Suite struct EngineResolverTests {
    func bundled(_ v: SemVer) -> EngineCandidate {
        EngineCandidate(version: v, dir: URL(fileURLWithPath: "/App.app/Contents/Resources/engine"), origin: .bundled)
    }

    func update(_ v: SemVer) -> EngineCandidate {
        EngineCandidate(version: v, dir: URL(fileURLWithPath: "/updates/\(v)"), origin: .update)
    }

    func resolve(_ bundled: EngineCandidate?, _ updates: [EngineCandidate], rejected: Set<SemVer> = []) -> EngineResolution {
        EngineResolver.resolve(bundled: bundled, updates: updates, rejected: rejected)
    }

    @Test func withNoUpdatesTheBundledEngineIsTheOnlyChoice() {
        let r = resolve(bundled(SemVer(1, 11, 1)), [])
        #expect(r.order == [bundled(SemVer(1, 11, 1))])
        #expect(r.delete.isEmpty)
    }

    @Test func newestUpdateThenOnePreviousThenBundledAndOlderOnesGo() {
        let r = resolve(bundled(SemVer(1, 11, 1)), [update(SemVer(1, 11, 5)), update(SemVer(1, 13, 0)), update(SemVer(1, 12, 0))])
        #expect(r.order == [update(SemVer(1, 13, 0)), update(SemVer(1, 12, 0)), bundled(SemVer(1, 11, 1))])
        #expect(r.delete == [update(SemVer(1, 11, 5))])
    }

    @Test func anAppUpgradeMakesUpdatesAtOrBelowItsEngineStale() {
        let r = resolve(bundled(SemVer(1, 12, 0)), [update(SemVer(1, 11, 5)), update(SemVer(1, 12, 0))])
        #expect(r.order == [bundled(SemVer(1, 12, 0))])
        #expect(Set(r.delete.map(\.version)) == [SemVer(1, 11, 5), SemVer(1, 12, 0)])
    }

    @Test func aRejectedVersionIsDroppedAndDeleted() {
        let r = resolve(bundled(SemVer(1, 11, 1)), [update(SemVer(1, 13, 0)), update(SemVer(1, 12, 0))], rejected: [SemVer(1, 13, 0)])
        #expect(r.order == [update(SemVer(1, 12, 0)), bundled(SemVer(1, 11, 1))])
        #expect(r.delete == [update(SemVer(1, 13, 0))])
    }

    @Test func withoutABundledEngineUpdatesStillCountButNotBelowTheMinimum() {
        let r = resolve(nil, [update(SemVer(1, 10, 0)), update(SemVer(1, 12, 0))])
        #expect(r.order == [update(SemVer(1, 12, 0))])
        #expect(r.delete == [update(SemVer(1, 10, 0))])
    }

    /// A bundled engine with file picking: an update without it is dropped and deleted, so
    /// installing a plain npm release can't take the feature away.
    @Test func anUpdateMissingABundledFeatureIsDroppedAndDeleted() {
        let picking = EngineCandidate(version: SemVer(1, 11, 1), dir: URL(fileURLWithPath: "/App"), origin: .bundled,
                                      features: ["file-selection"])
        let plain = update(SemVer(1, 12, 0))
        let capable = EngineCandidate(version: SemVer(1, 13, 0), dir: URL(fileURLWithPath: "/updates/1.13.0"), origin: .update,
                                      features: ["file-selection", "more"])
        let r = resolve(picking, [plain, capable])
        #expect(r.order == [capable, picking])
        #expect(r.delete == [plain])
    }

    @Test func nothingToRunIsAnEmptyOrder() {
        #expect(resolve(nil, []).order.isEmpty)
        #expect(resolve(nil, [update(SemVer(1, 12, 0))], rejected: [SemVer(1, 12, 0)]).order.isEmpty)
    }
}

/// `engine-updates/` on disk.
@Suite struct EngineStoreTests {
    let dir: TempDir
    let store: EngineStore
    init() throws {
        dir = try TempDir()
        store = EngineStore(root: dir.path("engine-updates"))
    }

    /// A finished install as the updater leaves it.
    @discardableResult
    func install(_ version: String, manifest: Bool = true) throws -> URL {
        let root = dir.path("engine-updates/\(version)")
        try dir.file("engine-updates/\(version)/node_modules/torlnk/package.json", #"{"name":"torlnk","version":"\#(version)"}"#)
        try dir.file("engine-updates/\(version)/node_modules/torlnk/dist/cli.cjs", "")
        if manifest { try EngineManifest(torlnk: version, node: "24.22.3", npm: "11.19.1", archs: ["arm64"]).write(to: root) }
        return root
    }

    @Test func scansFinishedInstallsAndIgnoresHalfWrittenOnes() throws {
        try install("1.12.0")
        try install("1.13.0", manifest: false)
        try dir.file("engine-updates/not-a-version/engine.json", "{}")
        try dir.file("engine-updates/rejected.json", "{}")
        let found = store.installed()
        #expect(found == [EngineCandidate(version: SemVer(1, 12, 0), dir: dir.path("engine-updates/1.12.0"), origin: .update)])
    }

    @Test func aMissingFolderHasNothingInstalled() {
        #expect(store.installed().isEmpty)
        #expect(store.rejected().isEmpty)
    }

    @Test func stagingIsSweptAndPromotionIsARenameIntoPlace() throws {
        let leftover = try store.makeStaging()
        try dir.file("engine-updates/\(leftover.lastPathComponent)/junk", "x")
        store.sweepStaging()
        #expect(!FileManager.default.fileExists(atPath: leftover.path))

        let staging = try store.makeStaging()
        #expect(staging.lastPathComponent.hasPrefix(".staging-"))
        try dir.file("engine-updates/\(staging.lastPathComponent)/node_modules/torlnk/dist/cli.cjs", "")
        try EngineManifest(torlnk: "1.12.0", node: "24.22.3", npm: "11.19.1", archs: ["arm64"]).write(to: staging)
        let promoted = try store.promote(staging, version: SemVer(1, 12, 0))
        #expect(promoted == EngineCandidate(version: SemVer(1, 12, 0), dir: dir.path("engine-updates/1.12.0"), origin: .update))
        #expect(!FileManager.default.fileExists(atPath: staging.path))
        #expect(store.installed().map(\.version) == [SemVer(1, 12, 0)])
    }

    @Test func promotingAVersionAgainReplacesIt() throws {
        let old = try install("1.12.0")
        try dir.file("engine-updates/1.12.0/stale", "x")
        let staging = try store.makeStaging()
        try EngineManifest(torlnk: "1.12.0", node: "24.22.3", npm: "11.19.1", archs: ["arm64"]).write(to: staging)
        _ = try store.promote(staging, version: SemVer(1, 12, 0))
        #expect(!FileManager.default.fileExists(atPath: old.appendingPathComponent("stale").path))
    }

    @Test func rejectionsRoundTripAndRemoveDeletes() throws {
        try store.reject(SemVer(1, 13, 0), reason: "serve did not become healthy")
        try store.reject(SemVer(1, 14, 0), reason: "--version printed 1.13.9")
        #expect(EngineStore(root: store.root).rejected() == [
            SemVer(1, 13, 0): "serve did not become healthy", SemVer(1, 14, 0): "--version printed 1.13.9",
        ])
        let text = try String(contentsOf: dir.path("engine-updates/rejected.json"), encoding: .utf8)
        #expect(text.contains(#""1.13.0":"serve did not become healthy""#))

        try install("1.12.0")
        store.remove(SemVer(1, 12, 0))
        #expect(store.installed().isEmpty)
    }

    @Test func featuresAreReadFromTheManifest() throws {
        let root = try install("1.12.0")
        try EngineManifest(torlnk: "1.12.0", node: "24.22.3", npm: "11.19.1", archs: ["arm64"], features: ["file-selection"]).write(to: root)
        #expect(store.installed().first?.features == ["file-selection"])
        #expect(EngineStore.candidate(at: root, origin: .bundled)?.features == ["file-selection"])
        try install("1.13.0")
        #expect(store.installed().last?.features == [])
    }

    @Test func theBundledEngineIsReadFromItsManifestOrItsPackage() throws {
        try install("1.12.0")
        #expect(EngineStore.candidate(at: dir.path("engine-updates/1.12.0"), origin: .bundled)?.version == SemVer(1, 12, 0))
        // A developer's engine folder (an npm prefix) has no engine.json.
        try dir.file("dev/node_modules/torlnk/package.json", #"{"name":"torlnk","version":"1.11.3"}"#)
        #expect(EngineStore.candidate(at: dir.path("dev"), origin: .bundled)?.version == SemVer(1, 11, 3))
        #expect(EngineStore.candidate(at: dir.path("nowhere"), origin: .bundled) == nil)
    }
}

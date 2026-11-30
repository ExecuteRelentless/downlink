import Foundation
import Testing
import DownlinkKit

/// Records every command and plays `hdiutil attach` by filling the mountpoint it was given.
final class FakeCommands: @unchecked Sendable {
    enum App { case good, symlink, missing, otherID, otherVersion }
    private let lock = NSLock()
    private var _calls: [[String]] = []
    var app: App = .good
    var failing: Set<String> = []   // "attach", "codesign", "ditto", "detach", "detach -force"

    var calls: [[String]] { lock.withLock { _calls } }

    func plist(id: String, version: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
        <key>CFBundleIdentifier</key><string>\(id)</string>
        <key>CFBundleShortVersionString</key><string>\(version)</string>
        </dict></plist>
        """
    }

    func makeApp(at dir: URL) throws {
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        let id = app == .otherID ? "com.example.other" : "com.executerelentless.downlink"
        try plist(id: id, version: app == .otherVersion ? "1.2.0" : "1.2.1")
            .write(to: dir.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8)
        try "bin".write(to: dir.appendingPathComponent("Contents/MacOS/Downlink"), atomically: true, encoding: .utf8)
    }

    func run(_ tool: URL, _ args: [String]) async throws -> ProcessResult {
        let call = [tool.lastPathComponent] + args
        lock.withLock { _calls.append(call) }
        let key: String
        switch (tool.lastPathComponent, args.first) {
        case ("hdiutil", "attach"): key = "attach"
        case ("hdiutil", "detach"): key = args.contains("-force") ? "detach -force" : "detach"
        default: key = tool.lastPathComponent
        }
        if failing.contains(key) { return ProcessResult(exitCode: 1, stdout: Data(), stderr: Data("\(key) failed".utf8), timedOut: false) }
        if key == "attach", let index = args.firstIndex(of: "-mountpoint") {
            let mount = URL(fileURLWithPath: args[index + 1])
            let app = mount.appendingPathComponent("Downlink.app")
            switch self.app {
            case .missing: break
            case .symlink:
                let real = mount.appendingPathComponent(".real.app")
                try makeApp(at: real)
                try FileManager.default.createSymbolicLink(at: app, withDestinationURL: real)
            default: try makeApp(at: app)
            }
        }
        if key == "ditto" {
            try FileManager.default.copyItem(at: URL(fileURLWithPath: args[0]), to: URL(fileURLWithPath: args[1]))
        }
        if key == "detach" || key == "detach -force", let path = args.last {
            // What a real detach leaves: an empty mountpoint folder.
            for name in (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] {
                try? FileManager.default.removeItem(atPath: path + "/" + name)
            }
        }
        return ProcessResult(exitCode: 0, stdout: Data(), stderr: Data(), timedOut: false)
    }
}

@Suite struct AppUpdateStagerTests {
    let dir: TempDir
    let fake = FakeCommands()
    init() throws { dir = try TempDir() }

    var updates: URL { dir.path("app-updates") }
    var dmg: URL { updates.appendingPathComponent("Downlink-1.2.1.dmg") }
    var plan: InstallPlan {
        try! InstallPlan.make(bundle: dir.path("Apps/Downlink.app"), volumeReadOnly: false, parentWritable: true,
                              freeBytes: nil, disabledReason: nil).get()
    }
    var stager: AppUpdateStager { AppUpdateStager(updates: updates, run: fake.run) }

    func leftovers() -> [String] {
        let mounts = ((try? FileManager.default.contentsOfDirectory(atPath: updates.path)) ?? []).filter { $0.hasPrefix("mount-") }
        let stage = FileManager.default.fileExists(atPath: plan.stageDir.path) ? [plan.stageDir.lastPathComponent] : []
        return mounts + stage
    }

    @Test func attachChecksCopiesClearsQuarantineAndDetachesInOrder() async throws {
        try FileManager.default.createDirectory(at: dir.path("Apps"), withIntermediateDirectories: true)
        let plan = self.plan
        let staged = try await stager.stage(dmg: dmg, version: "1.2.1", plan: plan)
        #expect(staged == plan.stagedApp)
        #expect(FileManager.default.fileExists(atPath: staged.appendingPathComponent("Contents/MacOS/Downlink").path))
        let calls = fake.calls
        #expect(calls.map(\.[0]) == ["hdiutil", "codesign", "ditto", "xattr", "hdiutil"])
        let mount = calls[0][calls[0].firstIndex(of: "-mountpoint")! + 1]
        #expect(calls[0] == ["hdiutil", "attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount, dmg.path])
        #expect(mount.hasPrefix(updates.path + "/mount-"))
        #expect(calls[1] == ["codesign", "--verify", "--deep", "--strict", mount + "/Downlink.app"])
        #expect(calls[2] == ["ditto", mount + "/Downlink.app", plan.stagedApp.path])
        #expect(calls[3] == ["xattr", "-dr", "com.apple.quarantine", plan.stagedApp.path])
        #expect(calls[4] == ["hdiutil", "detach", mount])
        #expect(!FileManager.default.fileExists(atPath: mount), "the empty mountpoint is removed")
    }

    func expectFailure(_ failure: AppUpdateStager.Failure) async {
        try? FileManager.default.createDirectory(at: dir.path("Apps"), withIntermediateDirectories: true)
        await #expect(throws: failure) { try await stager.stage(dmg: dmg, version: "1.2.1", plan: plan) }
        #expect(leftovers().isEmpty)
    }

    @Test func aSymlinkedAppIsRefusedAndDetached() async {
        fake.app = .symlink
        await expectFailure(.notTheApp)
        #expect(fake.calls.last?.prefix(2) == ["hdiutil", "detach"])
        #expect(!fake.calls.contains { $0.first == "ditto" })
    }

    @Test func aMissingAppIsRefused() async {
        fake.app = .missing
        await expectFailure(.notTheApp)
    }

    @Test func anotherBundleIDOrVersionIsRefused() async {
        fake.app = .otherID
        await expectFailure(.notTheApp)
        fake.app = .otherVersion
        await expectFailure(.wrongVersion)
        #expect(fake.calls.filter { $0.prefix(2) == ["hdiutil", "detach"] }.count == 2)
    }

    @Test func aBrokenSignatureIsRefusedAndDetached() async {
        fake.failing = ["codesign"]
        await expectFailure(.brokenSignature("codesign failed"))
        #expect(fake.calls.last?.prefix(2) == ["hdiutil", "detach"])
    }

    @Test func aFailedCopyRemovesTheStageAndDetaches() async {
        fake.failing = ["ditto"]
        await expectFailure(.copy("ditto failed"))
        #expect(fake.calls.last?.prefix(2) == ["hdiutil", "detach"])
    }

    @Test func aFailedAttachLeavesNoMountpoint() async {
        fake.failing = ["attach"]
        await expectFailure(.attach("attach failed"))
        #expect(fake.calls.count == 1)
    }

    @Test func aStuckDetachIsForced() async throws {
        try FileManager.default.createDirectory(at: dir.path("Apps"), withIntermediateDirectories: true)
        fake.failing = ["detach"]
        _ = try await stager.stage(dmg: dmg, version: "1.2.1", plan: plan)
        let attach = fake.calls[0]
        let mount = attach[attach.firstIndex(of: "-mountpoint")! + 1]
        #expect(fake.calls.filter { $0.prefix(2) == ["hdiutil", "detach"] } == [["hdiutil", "detach", mount], ["hdiutil", "detach", "-force", mount]])
    }
}

/// Opt-in (`DOWNLINK_DMG_TESTS=1`): the real hdiutil, codesign, ditto and xattr on a tiny image
/// mounted at a temp mountpoint, then detached.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["DOWNLINK_DMG_TESTS"] == "1"))
struct AppUpdateStagerDMGTests {
    @Test func aRealImageStagesAndDetaches() async throws {
        let dir = try TempDir()
        let app = dir.path("src/Downlink.app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try FakeCommands().plist(id: "com.executerelentless.downlink", version: "1.2.1")
            .write(to: app.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: app.appendingPathComponent("Contents/MacOS/Downlink"))
        let sh = URL(fileURLWithPath: "/usr/bin/env")
        #expect(try await ProcessRunner.run(sh, ["codesign", "--force", "--sign", "-", "--timestamp=none", app.path]).exitCode == 0)
        let updates = dir.path("app-updates")
        try FileManager.default.createDirectory(at: updates, withIntermediateDirectories: true)
        let dmg = updates.appendingPathComponent("Downlink-1.2.1.dmg")
        let create = try await ProcessRunner.run(sh, ["hdiutil", "create", "-quiet", "-volname", "Downlink 1.2.1",
                                                      "-srcfolder", dir.path("src").path, "-fs", "HFS+", "-format", "UDZO", dmg.path])
        #expect(create.exitCode == 0, "\(create.outputTail)")
        try FileManager.default.createDirectory(at: dir.path("Apps"), withIntermediateDirectories: true)
        let plan = try InstallPlan.make(bundle: dir.path("Apps/Downlink.app"), volumeReadOnly: false, parentWritable: true,
                                        freeBytes: nil, disabledReason: nil).get()

        let staged = try await AppUpdateStager(updates: updates).stage(dmg: dmg, version: "1.2.1", plan: plan)
        #expect(FileManager.default.isExecutableFile(atPath: staged.appendingPathComponent("Contents/MacOS/Downlink").path))
        let mounts = try await ProcessRunner.run(sh, ["hdiutil", "info"]).stdoutText
        #expect(!mounts.contains(updates.path), "the image is detached")
        #expect(try FileManager.default.contentsOfDirectory(atPath: updates.path) == ["Downlink-1.2.1.dmg"])
    }
}

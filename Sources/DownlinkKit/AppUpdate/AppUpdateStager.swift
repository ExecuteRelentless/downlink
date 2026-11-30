import Foundation

/// Mounts the verified disk image, checks the app inside, and copies it next to the running
/// bundle. `hdiutil` only ever sees bytes whose hash already matched the signed manifest.
/// The image is detached on every path, forced if it won't let go.
public struct AppUpdateStager: Sendable {
    public typealias Run = @Sendable (URL, [String]) async throws -> ProcessResult

    public enum Failure: Error, Equatable, Sendable {
        case attach(String)
        /// No real `Downlink.app` directory with our bundle id in the image.
        case notTheApp
        case wrongVersion
        case brokenSignature(String)
        case copy(String)
    }

    static let hdiutil = URL(fileURLWithPath: "/usr/bin/hdiutil")
    static let codesign = URL(fileURLWithPath: "/usr/bin/codesign")
    static let ditto = URL(fileURLWithPath: "/usr/bin/ditto")
    static let xattr = URL(fileURLWithPath: "/usr/bin/xattr")

    let updates: URL
    let run: Run

    public init(updates: URL, run: @escaping Run = { try await ProcessRunner.run($0, $1, timeout: .seconds(300)) }) {
        self.updates = updates
        self.run = run
    }

    /// The staged copy, at `plan.stagedApp`.
    public func stage(dmg: URL, version: String, plan: InstallPlan) async throws(Failure) -> URL {
        let mount = updates.appendingPathComponent("mount-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        } catch {
            throw .attach(error.localizedDescription)
        }
        let attach = await call(Self.hdiutil, ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, dmg.path])
        if let attach {
            rmdir(mount.path)
            throw .attach(attach)
        }
        do {
            try await copy(from: mount.appendingPathComponent("Downlink.app", isDirectory: true), version: version, plan: plan)
            await detach(mount)
            return plan.stagedApp
        } catch {
            try? FileManager.default.removeItem(at: plan.stageDir)
            await detach(mount)
            throw error
        }
    }

    private func copy(from app: URL, version: String, plan: InstallPlan) async throws(Failure) {
        // attributesOfItem doesn't follow a symlink, so a link to an app elsewhere is refused.
        let attributes = try? FileManager.default.attributesOfItem(atPath: app.path)
        guard attributes?[.type] as? FileAttributeType == .typeDirectory,
              let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == UpdateTrust.bundleID else { throw .notTheApp }
        guard info["CFBundleShortVersionString"] as? String == version else { throw .wrongVersion }
        // For a broken build, not for trust: the signature is ad-hoc.
        if let failure = await call(Self.codesign, ["--verify", "--deep", "--strict", app.path]) { throw .brokenSignature(failure) }
        do {
            try FileManager.default.createDirectory(at: plan.stageDir, withIntermediateDirectories: true)
        } catch {
            throw .copy(error.localizedDescription)
        }
        if let failure = await call(Self.ditto, [app.path, plan.stagedApp.path]) { throw .copy(failure) }
        // Normally a no-op: files this app writes carry no quarantine.
        _ = await call(Self.xattr, ["-dr", "com.apple.quarantine", plan.stagedApp.path])
    }

    private func detach(_ mount: URL) async {
        if await call(Self.hdiutil, ["detach", mount.path]) != nil {
            _ = await call(Self.hdiutil, ["detach", "-force", mount.path])
        }
        // rmdir, never a recursive delete: a mount that is somehow still there is left to the sweep.
        rmdir(mount.path)
    }

    /// nil on success, else the tail of what the tool said.
    private func call(_ tool: URL, _ args: [String]) async -> String? {
        do {
            let result = try await run(tool, args)
            return result.exitCode == 0 ? nil : result.outputTail
        } catch {
            return error.localizedDescription
        }
    }
}

import Foundation

/// Whether this copy can replace itself, decided before anything is downloaded. The target is
/// always the running bundle's own path, so a renamed app keeps its name; the new copy waits in
/// a hidden sibling folder so both moves are renames on one volume.
public struct InstallPlan: Equatable, Sendable {
    public enum Refusal: Error, Equatable, Sendable {
        case developmentBuild(String)
        case translocated
        case diskImage
        case notWritable
        case lowSpace
    }

    public static let requiredSpace: Int64 = 700_000_000
    public static let stagePrefix = ".Downlink-update-"

    public var target: URL
    public var stageDir: URL
    public var stagedApp: URL

    public static func make(bundle: URL?, volumeReadOnly: Bool, parentWritable: Bool, freeBytes: Int64?,
                            disabledReason: String?, id: UUID = UUID()) -> Result<InstallPlan, Refusal> {
        if let disabledReason { return .failure(.developmentBuild(disabledReason)) }
        guard let bundle else { return .failure(.developmentBuild(AppUpdateText.noBundle)) }
        switch InstallLocation.classify(bundlePath: bundle.path, volumeReadOnly: volumeReadOnly) {
        case .translocated: return .failure(.translocated)
        case .diskImage: return .failure(.diskImage)
        case .fine: break
        }
        guard parentWritable, !volumeReadOnly else { return .failure(.notWritable) }
        if let freeBytes, freeBytes < requiredSpace { return .failure(.lowSpace) }
        let stage = bundle.deletingLastPathComponent()
            .appendingPathComponent("\(stagePrefix)\(id.uuidString).noindex", isDirectory: true)
        return .success(InstallPlan(target: bundle, stageDir: stage,
                                    stagedApp: stage.appendingPathComponent(bundle.lastPathComponent, isDirectory: true)))
    }

    /// The real checks on `bundle`'s folder and volume.
    public static func make(bundle: URL?, disabledReason: String?) -> Result<InstallPlan, Refusal> {
        let parent = bundle?.deletingLastPathComponent()
        let values = try? parent?.resourceValues(forKeys: [.volumeIsReadOnlyKey, .volumeAvailableCapacityForImportantUsageKey])
        return make(bundle: bundle, volumeReadOnly: values?.volumeIsReadOnly ?? false,
                    parentWritable: parent.map { FileManager.default.isWritableFile(atPath: $0.path) } ?? false,
                    freeBytes: values?.volumeAvailableCapacityForImportantUsage, disabledReason: disabledReason)
    }
}

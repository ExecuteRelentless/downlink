import Foundation

/// The mounted volumes, as paths. Not called by tests.
public enum Volumes {
    static let identityKeys: Set<URLResourceKey> = [.volumeUUIDStringKey, .volumeURLForRemountingKey, .volumeLocalizedNameKey]

    /// Every mounted volume with its identity and mount path.
    public static func mounted() -> [VolumeIdentity] {
        (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(identityKeys), options: []) ?? []).map(identity)
    }

    /// The identity of the volume mounted at `url`.
    public static func identity(_ url: URL) -> VolumeIdentity {
        let values = try? url.resourceValues(forKeys: identityKeys)
        return VolumeIdentity(
            uuid: values?.volumeUUIDString, remountURL: values?.volumeURLForRemounting?.absoluteString,
            name: values?.volumeLocalizedName ?? url.lastPathComponent, mountPath: url.standardizedFileURL.path)
    }
}

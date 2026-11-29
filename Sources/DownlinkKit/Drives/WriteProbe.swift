import Foundation

public enum ProbeResult: Equatable, Sendable {
    case ok
    /// macOS (or the folder's permissions) refuses: EPERM or EACCES.
    case blocked
    case failed(String)
}

/// Run by the app as soon as a destination is chosen, so any macOS privacy prompt appears
/// then, naming the app, rather than when the engine first writes.
public enum WriteProbe {
    /// Creates the folder, then writes and deletes `.write-test-<uuid>`. Online folders only
    /// get create and list: a file there would be uploaded.
    public static func check(_ dir: URL, cloud: Bool) -> ProbeResult {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            if cloud {
                _ = try fm.contentsOfDirectory(atPath: dir.path)
            } else {
                let probe = dir.appendingPathComponent(".write-test-\(UUID().uuidString)")
                try Data().write(to: probe)
                try fm.removeItem(at: probe)
            }
            return .ok
        } catch {
            return isPermission(error) ? .blocked : .failed(error.localizedDescription)
        }
    }

    static func isPermission(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, [NSFileWriteNoPermissionError, NSFileReadNoPermissionError].contains(ns.code) { return true }
        let posix = ns.domain == NSPOSIXErrorDomain ? ns : ns.userInfo[NSUnderlyingErrorKey] as? NSError
        return posix?.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(posix?.code ?? 0)
    }
}

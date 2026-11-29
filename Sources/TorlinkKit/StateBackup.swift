import Foundation

/// Copies an engine's `data/*.json` state files, for the backup before a newer engine's first
/// start and the restore when an older one cannot read what it left.
enum StateBackup {
    static func copyJSON(from source: URL, to target: URL) {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: source.path)) ?? []).filter { $0.hasSuffix(".json") }
        guard !names.isEmpty, (try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)) != nil else { return }
        for name in names {
            let destination = target.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: destination)
            try? FileManager.default.copyItem(at: source.appendingPathComponent(name), to: destination)
        }
    }
}

import Foundation

public enum NoticesError: Error, Equatable, CustomStringConvertible {
    /// "name version: licence" for each package outside the allowlist.
    case disallowed([String])

    public var description: String {
        switch self {
        case .disallowed(let lines): "licences outside the allowlist:\n" + lines.joined(separator: "\n")
        }
    }
}

/// THIRD_PARTY_NOTICES.txt: name, version, licence id and licence text of every package.
public enum Notices {
    public struct Result: Sendable {
        public var packages: [PackageInfo]
        public var text: String
        public var warnings: [String]
    }

    public static func make(roots: [URL]) throws -> Result {
        var seen = Set<String>()
        let packages = roots.flatMap(PackageScan.packages)
            .filter { seen.insert("\($0.name)@\($0.version)").inserted }
            .sorted { ($0.name, $0.version) < ($1.name, $1.version) }

        let disallowed = packages.filter { !Licence.isAllowed($0.licence) }.map { "\($0.name) \($0.version): \($0.licence)" }
        guard disallowed.isEmpty else { throw NoticesError.disallowed(disallowed) }

        var warnings: [String] = []
        var text = "THIRD-PARTY NOTICES\n\nDownlink includes the software listed below. Node.js's own licence is in NODE-LICENSE.txt.\n"
        for package in packages {
            text += "\n" + String(repeating: "=", count: 72) + "\n\(package.name) \(package.version) (\(package.licence))\n"
            let files = licenceFiles(package.dir)
            if files.isEmpty {
                warnings.append("\(package.name) \(package.version): no licence file, listed by its id (\(package.licence)) only")
                text += "No licence file is shipped with this package.\n"
            }
            for file in files {
                let body = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
                text += "\n" + body.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
            }
        }
        return Result(packages: packages, text: text, warnings: warnings)
    }

    private static func licenceFiles(_ dir: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter(Licence.isLicenceFile).sorted().map { dir.appendingPathComponent($0) }.filter {
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: $0.path, isDirectory: &isDir) && !isDir.boolValue
        }
    }
}

import Foundation

/// One npm package found on disk.
public struct PackageInfo: Equatable, Sendable {
    public var name: String
    public var version: String
    /// The licence as an SPDX-style id or expression, "UNKNOWN" when package.json has none.
    public var licence: String
    public var dir: URL
}

enum PackageScan {
    /// Every package under `root`. A `node_modules` folder yields what it holds, nested trees
    /// included; a package folder yields itself and then its own tree.
    static func packages(_ root: URL) -> [PackageInfo] {
        if root.lastPathComponent == "node_modules" { return tree(root) }
        return (read(root).map { [$0] } ?? []) + tree(root.appendingPathComponent("node_modules"))
    }

    private static func tree(_ modules: URL) -> [PackageInfo] {
        children(modules).flatMap { entry -> [PackageInfo] in
            if entry.lastPathComponent.hasPrefix("@") { return children(entry).flatMap(packages) }
            return packages(entry)
        }
    }

    private static func children(_ dir: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted().map { dir.appendingPathComponent($0) }
    }

    static func read(_ dir: URL) -> PackageInfo? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("package.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = json["name"] as? String else { return nil }
        let version = json["version"] as? String ?? "0.0.0"
        return PackageInfo(name: name, version: version, licence: licence(json["license"] ?? json["licenses"]), dir: dir)
    }

    /// `"MIT"`, `{"type":"MIT"}` or `[{"type":"MIT"},{"type":"Apache-2.0"}]` (an OR).
    static func licence(_ field: Any?) -> String {
        switch field {
        case let text as String: return Licence.normalise(text)
        case let object as [String: Any]: return licence(object["type"])
        case let list as [Any]:
            let ids = list.map(licence).filter { $0 != "UNKNOWN" }
            if ids.isEmpty { return "UNKNOWN" }
            return ids.count == 1 ? ids[0] : "(" + ids.joined(separator: " OR ") + ")"
        default: return "UNKNOWN"
        }
    }
}

enum Licence {
    /// Licences the app may ship. Anything else fails the build.
    static let allowed: Set<String> = [
        "MIT", "ISC", "Apache-2.0", "BSD-2-Clause", "BSD-3-Clause", "0BSD", "BlueOak-1.0.0",
        "CC0-1.0", "CC-BY-3.0", "CC-BY-4.0", "Artistic-2.0", "Unlicense", "Python-2.0",
    ]

    /// Spellings seen in package.json files that mean an SPDX id.
    static let aliases = ["Apache 2.0": "Apache-2.0", "MPL 2.0": "MPL-2.0", "BSD": "BSD-2-Clause"]

    static func normalise(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return aliases[trimmed] ?? trimmed
    }

    /// An OR passes when one side does; an AND needs every part.
    static func isAllowed(_ expression: String) -> Bool {
        let flat = expression.replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
        return flat.components(separatedBy: " OR ").contains { term in
            term.components(separatedBy: " AND ").allSatisfy { allowed.contains(normalise($0)) }
        }
    }

    /// LICENSE, LICENCE.md, license-mit, COPYING, NOTICE, … (Apache asks for NOTICE too).
    static func isLicenceFile(_ name: String) -> Bool {
        name.range(of: #"^(licen[cs]e|copying|notice)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

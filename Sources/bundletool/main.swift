import BundleKit
import Foundation

// bundletool notices <out-file> <root>...    THIRD_PARTY_NOTICES.txt for every package under the roots
// bundletool prune <engine-dir>              drop what the bundled engine never loads
// bundletool manifest <engine-dir> <node-version> <npm-dir> <arch>[,<arch>]
let args = Array(CommandLine.arguments.dropFirst())

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("bundletool: \(message)\n".utf8))
    exit(1)
}

do {
    switch (args.first, args.count) {
    case ("notices", 3...):
        let result = try Notices.make(roots: args.dropFirst(2).map { URL(fileURLWithPath: $0) })
        try result.text.write(toFile: args[1], atomically: true, encoding: .utf8)
        result.warnings.forEach { print("warning: \($0)") }
        print("notices: \(result.packages.count) packages")
    case ("prune", 2):
        let report = try Prune.run(URL(fileURLWithPath: args[1]))
        print("prune: removed \(report.removed) items, \(report.bytes / 1_000_000) MB")
    case ("manifest", 5):
        let manifest = try Manifest.write(engine: URL(fileURLWithPath: args[1]), node: args[2],
                                          npm: URL(fileURLWithPath: args[3]), archs: args[4].split(separator: ",").map(String.init))
        print("manifest: torlnk \(manifest.torlnk), node \(manifest.node), npm \(manifest.npm), \(manifest.archs.joined(separator: "+"))")
    default:
        fail("usage: bundletool notices <out> <root>... | prune <dir> | manifest <engine> <node> <npm-dir> <archs>")
    }
} catch {
    fail("\(error)")
}

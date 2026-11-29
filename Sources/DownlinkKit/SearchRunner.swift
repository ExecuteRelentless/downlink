import Foundation

public enum SearchCategory: String, CaseIterable, Sendable, Identifiable {
    case all, movies, tv, anime, games
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: "All"
        case .movies: "Movies"
        case .tv: "TV"
        case .anime: "Anime"
        case .games: "Games"
        }
    }
}

public enum SearchError: Error, Equatable {
    /// torlnk exited without printing a readable document.
    case failed(exitCode: Int32, stderrTail: String)
}

/// Runs `node <cli> search`. All runs one search per category side by side and hands each
/// result over as it lands, because torlnk prints nothing until its slowest source is done.
/// A new search (or `cancel()`) terminates the ones in flight, and a generation token makes
/// sure a superseded search can never deliver its output.
public actor SearchRunner {
    /// Per source. A dead site costs at most this long, and the other categories don't wait for it.
    public static let timeout = "8s"

    private let node: URL
    private let cli: URL
    private let environment: [String: String]
    private var generation = 0
    private var current: Task<SearchDocument, Error>?

    public init(node: URL, cli: URL, environment: [String: String]) {
        self.node = node
        self.cli = cli
        self.environment = environment
    }

    public func search(query: String, category: SearchCategory,
                       onPartial: (@Sendable (SearchDocument) async -> Void)? = nil) async throws -> SearchDocument {
        generation += 1
        let mine = generation
        current?.cancel()
        let (node, cli, environment) = (self.node, self.cli, self.environment)
        let categories = category == .all ? SearchCategory.allCases.filter { $0 != .all } : [category]
        let task = Task<SearchDocument, Error> {
            try await withThrowingTaskGroup(of: SearchDocument.self) { group in
                for c in categories {
                    group.addTask { try await Self.runOne(node: node, cli: cli, environment: environment, query: query, category: c) }
                }
                var docs: [SearchDocument] = []
                var firstError: Error?
                while let next = await group.nextResult() {
                    switch next {
                    case .success(let doc):
                        docs.append(doc)
                        if categories.count > 1, docs.count < categories.count, let onPartial, await self.isCurrent(mine) {
                            await onPartial(.merged(docs, query: query))
                        }
                    case .failure(let error):
                        if error is CancellationError || Task.isCancelled { throw CancellationError() }
                        firstError = firstError ?? error
                    }
                }
                guard !docs.isEmpty else { throw firstError ?? CancellationError() }
                // Most seeders first, also for a single category (owner 2026-11-29).
                return .merged(docs, query: query, category: category.rawValue)
            }
        }
        current = task
        let doc = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        guard mine == generation else { throw CancellationError() }
        current = nil
        return doc
    }

    private func isCurrent(_ mine: Int) -> Bool { mine == generation }

    /// A pasted release name uses dots or underscores between words, and some sources match
    /// the text literally ("big.buck.bunny" finds nothing there), so it is searched with
    /// spaces. Only a name with no spaces and 2 or more separators counts: "Mr. Robot" and
    /// "H.264 web" stay as typed.
    public static func searchable(_ query: String) -> String {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.contains(where: \.isWhitespace), text.filter({ $0 == "." || $0 == "_" }).count >= 2 else { return text }
        return text.replacingOccurrences(of: "[._]+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    private static func runOne(node: URL, cli: URL, environment: [String: String], query: String,
                               category: SearchCategory) async throws -> SearchDocument {
        let args = [cli.path, "search", searchable(query), "--category", category.rawValue, "--timeout", timeout]
        let result = try await ProcessRunner.run(node, args, environment: environment)
        // Exit 1 still prints a valid document: it means every source failed.
        if let doc = try? SearchDocument.decode(result.stdout) { return doc }
        throw SearchError.failed(exitCode: result.exitCode, stderrTail: result.outputTail)
    }

    public func cancel() {
        generation += 1
        current?.cancel()
        current = nil
    }
}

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

/// Runs `node <cli> search`. A new search (or `cancel()`) terminates the one in flight, and a
/// generation token makes sure a superseded search can never deliver its output.
public actor SearchRunner {
    public static let timeout = "20s"

    private let node: URL
    private let cli: URL
    private let environment: [String: String]
    private var generation = 0
    private var current: Task<ProcessResult, Error>?

    public init(node: URL, cli: URL, environment: [String: String]) {
        self.node = node
        self.cli = cli
        self.environment = environment
    }

    public func search(query: String, category: SearchCategory) async throws -> SearchDocument {
        generation += 1
        let mine = generation
        current?.cancel()

        var args = [cli.path, "search", query]
        if category != .all { args += ["--category", category.rawValue] }
        args += ["--timeout", Self.timeout]
        let (node, environment) = (self.node, self.environment)
        let task = Task { try await ProcessRunner.run(node, args, environment: environment) }
        current = task

        let result = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        guard mine == generation else { throw CancellationError() }
        current = nil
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

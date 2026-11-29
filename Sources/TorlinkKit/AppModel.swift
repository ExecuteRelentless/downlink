import Foundation
import Observation

public enum ToolPhase: Equatable, Sendable {
    case locating
    case setup(ToolStatus)
    case ready(Tools)
}

public enum SearchPhase: Equatable, Sendable {
    case idle
    case searching
    case done(SearchDocument)
    case failed(String)
}

/// Everything the views read and every action they take. Lives in the Kit so it can be
/// exercised without SwiftUI.
@MainActor @Observable
public final class AppModel {
    public let environment: AppEnvironment
    public let settings: Settings

    public private(set) var toolPhase: ToolPhase = .locating

    public var query = ""
    public var category: SearchCategory = .all
    public private(set) var searchPhase: SearchPhase = .idle

    @ObservationIgnored private var searchRunner: SearchRunner?
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    public init(environment: AppEnvironment, defaults: UserDefaults = .standard) {
        self.environment = environment
        self.settings = Settings(defaults: defaults, defaultDownloadDir: environment.defaultDownloadDir)
    }

    // MARK: Tools

    public func locateTools() async {
        toolPhase = .locating
        let status = await ToolLocator.locate(
            home: environment.home, systemDirs: environment.systemDirs, override: settings.torlnkOverride)
        guard case .ready(let tools) = status else {
            toolPhase = .setup(status)
            return
        }
        toolPhase = .ready(tools)
        searchRunner = SearchRunner(torlnk: tools.torlnk, environment: childEnvironment(tools))
    }

    public func useTorlnk(at url: URL) async {
        settings.torlnkOverride = url
        await locateTools()
    }

    /// The environment every torlnk child gets: a PATH that finds node, and app-owned state.
    func childEnvironment(_ tools: Tools) -> [String: String] {
        let process = ProcessInfo.processInfo.environment
        var env: [String: String] = [
            "PATH": tools.searchPath,
            "HOME": environment.home.path,
            "TMPDIR": process["TMPDIR"] ?? NSTemporaryDirectory(),
            "TORLINK_STATE_DIR": environment.engineStateDir.path,
            "TORLINK_NO_UPDATE_CHECK": "1",
        ]
        if let lang = process["LANG"] { env["LANG"] = lang }
        return env
    }

    // MARK: Search

    public func submitSearch() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let runner = searchRunner else { return }
        let category = self.category
        searchTask?.cancel()
        searchPhase = .searching
        searchTask = Task { [weak self] in
            do {
                let doc = try await runner.search(query: text, category: category)
                self?.searchPhase = .done(doc)
            } catch is CancellationError {
                // A newer search or a cancel owns the phase now.
            } catch SearchError.failed(_, let tail) {
                self?.searchPhase = .failed(tail.isEmpty ? "torlnk search stopped unexpectedly." : tail)
            } catch {
                self?.searchPhase = .failed(error.localizedDescription)
            }
        }
    }

    public func cancelSearch() {
        searchTask?.cancel()
        searchTask = nil
        if let runner = searchRunner { Task { await runner.cancel() } }
        searchPhase = .idle
    }
}

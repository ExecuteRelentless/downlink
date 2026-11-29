import Foundation
import Observation

public enum ToolPhase: Equatable, Sendable {
    case locating
    case setup(ToolStatus)
    case ready(Tools)
}

public enum EnginePhase: Equatable, Sendable {
    case stopped
    case starting
    case running
    case failed(message: String, stderrTail: String)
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
    public private(set) var enginePhase: EnginePhase = .stopped
    /// torlink restored everything paused after a crashed start.
    public var showRecoveredBanner = false

    public var query = ""
    public var category: SearchCategory = .all
    public private(set) var searchPhase: SearchPhase = .idle

    @ObservationIgnored private var searchRunner: SearchRunner?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var engine: EngineProcess?
    @ObservationIgnored private var engineEvents: Task<Void, Never>?
    @ObservationIgnored private(set) var api: TorlinkAPI?
    @ObservationIgnored private var restartedAutomatically = false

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
        searchRunner = SearchRunner(torlnk: tools.torlnk, environment: tools.childEnvironment(home: environment.home, stateDir: environment.engineStateDir))
        await startEngine(tools)
    }

    public func useTorlnk(at url: URL) async {
        settings.torlnkOverride = url
        await locateTools()
    }

    // MARK: Engine

    private func startEngine(_ tools: Tools) async {
        await stopEngine()
        enginePhase = .starting
        let engine = EngineProcess(config: EngineConfig(
            torlnk: tools.torlnk,
            environment: tools.childEnvironment(home: environment.home, stateDir: environment.engineStateDir),
            downloadDir: settings.downloadDir,
            pidFile: environment.pidFile))
        self.engine = engine
        engineEvents = Task { [weak self] in
            for await event in engine.events { self?.handle(event, from: engine) }
        }
        do {
            api = TorlinkAPI(endpoint: try await engine.start())
            enginePhase = .running
        } catch {
            enginePhase = .failed(
                message: "The download engine didn't start.", stderrTail: await engine.stderrTail)
        }
    }

    private func handle(_ event: EngineEvent, from source: EngineProcess) {
        guard source === engine else { return }
        switch event {
        case .recoveredPaused:
            showRecoveredBanner = true
        case .exited(let code, let tail):
            api = nil
            guard case .ready(let tools) = toolPhase else { return }
            if restartedAutomatically {
                enginePhase = .failed(message: "The download engine stopped (exit code \(code)).", stderrTail: tail)
            } else {
                restartedAutomatically = true
                Task { await startEngine(tools) }
            }
        }
    }

    /// The Restart button: a fresh start that may auto-restart once again.
    public func restartEngine() async {
        guard case .ready(let tools) = toolPhase else { return }
        restartedAutomatically = false
        await startEngine(tools)
    }

    private func stopEngine() async {
        engineEvents?.cancel()
        engineEvents = nil
        api = nil
        if let engine { _ = await engine.stop() }
        engine = nil
        enginePhase = .stopped
    }

    /// Quit: close the pipe so serve flushes its state and exits (downloads resume next launch).
    public func shutdown() async {
        cancelSearch()
        await stopEngine()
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

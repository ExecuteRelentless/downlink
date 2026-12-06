import Foundation
import Testing
import DownlinkKit

/// The API's error paths against a real `torlnk serve`. None of these reach the network:
/// torlink creates its torrent client lazily on the first successful add.
@Suite(.serialized, .enabled(if: InstalledTools.available, "torlnk is not installed"))
struct DownlinkAPITests {
    @Test(.timeLimit(.minutes(1)))
    func errorPaths() async throws {
        let sandbox = try await EngineSandbox.make()
        let engine = sandbox.engine()
        let endpoint = try await engine.start()
        let api = DownlinkAPI(endpoint: endpoint)

        let snapshot = try await api.downloads()
        #expect(snapshot.downloads.isEmpty && snapshot.seeds.isEmpty)

        let stranger = DownlinkAPI(endpoint: Endpoint(port: endpoint.port, token: "wrong"))
        await #expect(throws: APIError.unauthorized) { try await stranger.downloads() }

        await #expect(throws: APIError.badRequest("invalid magnet, info hash or torrent link")) {
            try await api.add(magnet: "magnet:?xt=urn:btih:nothex", seedTime: "1s")
        }
        await #expect(throws: APIError.badRequest("invalid seedTime")) {
            try await api.add(magnet: "a9df29de659e590a8ad3cb084407be38ec2ce4f2", seedTime: "soon")
        }
        await #expect(throws: APIError.badRequest("invalid .torrent")) {
            try await api.add(torrent: Data("d4:infoe".utf8), seedTime: nil)
        }
        await #expect(throws: APIError.notFound("no such torrent")) {
            try await api.control(id: "0000000000000000000000000000000000000000", action: .pause)
        }

        #expect(await engine.stop() == .exited(code: 0))
    }

    @Test(.timeLimit(.minutes(1)))
    func seedTimeRequests() async throws {
        let sandbox = try await EngineSandbox.make()
        let engine = sandbox.engine()
        let api = DownlinkAPI(endpoint: try await engine.start())

        await #expect(throws: APIError.badRequest("invalid seedTime")) {
            try await api.setSeedTime(id: "0000000000000000000000000000000000000000", .after("whenever"))
        }
        // A good value reaches the queue, which knows no such torrent.
        await #expect(throws: APIError.notFound("no such torrent")) {
            try await api.setSeedTime(id: "0000000000000000000000000000000000000000", .never)
        }
        await #expect(throws: APIError.notFound("no such torrent")) {
            try await api.setSeedTime(id: "0000000000000000000000000000000000000000", .clear)
        }
        #expect(await engine.stop() == .exited(code: 0))
    }
}

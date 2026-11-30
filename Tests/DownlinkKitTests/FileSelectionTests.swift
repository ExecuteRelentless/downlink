import Foundation
import Testing
import DownlinkKit

/// Which files of a torrent are picked: pure.
@Suite struct FileSelectionTests {
    let lengths: [Int64] = [100, 2_000, 30]

    @Test func everythingIsChosenByDefaultAndSendsNoList() {
        let s = FileSelection(lengths: lengths, selected: nil)
        #expect(s.chosenCount == 3 && s.allChosen)
        #expect(s.payload == nil)
        #expect(s.chosenBytes == 2_130 && s.totalBytes == 2_130)
    }

    @Test func aSavedChoiceIsReadBackAndSentSorted() {
        let s = FileSelection(lengths: lengths, selected: [2, 0])
        #expect(s.isChosen(0) && !s.isChosen(1) && s.isChosen(2))
        #expect(s.payload == [0, 2])
        #expect(s.chosenBytes == 130)
        #expect(s.largestChosen == 100)
    }

    @Test func indicesPastTheEndAreDropped() {
        #expect(FileSelection(lengths: lengths, selected: [1, 7]).payload == [1])
    }

    /// As the engine does: a choice naming no real file means every file.
    @Test func aChoiceOfOnlyMissingFilesMeansEverything() {
        #expect(FileSelection(lengths: lengths, selected: [5, 9]).allChosen)
    }

    @Test func anEmptyChoiceIsNothingYet() {
        let s = FileSelection(lengths: lengths, selected: [])
        #expect(s.chosenCount == 0 && s.payload == [] && s.chosenBytes == 0 && s.largestChosen == nil)
    }

    @Test func togglingChangesTheChoiceButNeverClearsTheLastFile() {
        var s = FileSelection(lengths: lengths, selected: nil)
        var steps: [Bool] = []
        steps.append(s.toggle(1))
        #expect(s.payload == [0, 2])
        steps.append(s.toggle(0))
        steps.append(s.toggle(2)) // the last checked file stays
        #expect(s.payload == [2])
        steps.append(s.toggle(1))
        #expect(s.payload == [1, 2])
        steps.append(s.toggle(9))
        #expect(steps == [true, true, false, true, false])
    }

    @Test func selectAllAndNone() {
        var s = FileSelection(lengths: lengths, selected: [1])
        s.selectAll()
        #expect(s.payload == nil)
        s.selectNone()
        #expect(s.payload == [])
        let flipped = s.toggle(2)
        #expect(flipped && s.payload == [2])
    }
}

@Suite struct FileSelectionDecoding {
    @Test func healthFeaturesAreOptional() throws {
        let with = try JSONDecoder().decode(Health.self, from: Data(#"{"ok":true,"version":"1.11.1","features":["file-selection"]}"#.utf8))
        #expect(with.features == ["file-selection"])
        let without = try JSONDecoder().decode(Health.self, from: Data(#"{"ok":true,"version":"1.11.1"}"#.utf8))
        #expect(without.features == nil)
    }

    @Test func theFilesPayloadDecodesAndDropsOddRows() {
        let json = """
        {"id":"abc","files":[
          {"index":0,"path":"Pack/a.mkv","length":100,"downloaded":50,"selected":true},
          {"index":1,"path":"Pack/b.mkv","length":200,"downloaded":0,"selected":false},
          {"path":"no index"}
        ]}
        """
        let files = EngineFiles.decode(Data(json.utf8))
        #expect(files == [
            EngineFile(index: 0, path: "Pack/a.mkv", length: 100, downloaded: 50, selected: true),
            EngineFile(index: 1, path: "Pack/b.mkv", length: 200, downloaded: 0, selected: false),
        ])
    }

    @Test func noFilesYetIsNil() {
        #expect(EngineFiles.decode(Data(#"{"id":"abc","files":null}"#.utf8)) == nil)
        #expect(EngineFiles.decode(Data("nonsense".utf8)) == nil)
    }

    @Test func stateFilesCarryTheChoice() {
        let queue = StateFiles.decodeQueue(Data("""
        [{"id":"a","selectedFiles":[0,2]},{"id":"b"},{"id":"c","selectedFiles":"all"},{"id":"d","selectedFiles":[1,-1]}]
        """.utf8))
        #expect(queue.map(\.selectedFiles) == [[0, 2], nil, nil, nil])
        let history = StateFiles.decodeHistory(Data(#"[{"id":"a","selectedFiles":[]},{"id":"b"}]"#.utf8))
        #expect(history.map(\.selectedFiles) == [[], nil])
    }
}

/// What the client sends and how it reads the answers, against a stub that never reaches a
/// real engine.
@Suite(.serialized) struct DownlinkAPIFileRequests {
    let api: DownlinkAPI
    let port: UInt16

    init() {
        port = UInt16.random(in: 20_000...60_000)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        api = DownlinkAPI(endpoint: Endpoint(port: port, token: "t"), session: URLSession(configuration: config))
    }

    func body(_ request: URLRequest) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: request.bodyData) as? [String: Any]) ?? [:]
    }

    @Test func addSendsTheChoiceOnlyWhenThereIsOne() async throws {
        StubProtocol.answer(port, status: 200, json: #"{"ok":true,"outcome":"added"}"#)
        try await api.add(magnet: "magnet:?xt=urn:btih:abc", seedTime: nil, files: [0, 2])
        #expect(body(try #require(StubProtocol.last(port)))["files"] as? [Int] == [0, 2])
        try await api.add(torrent: Data("d4:infoe".utf8), seedTime: nil, files: [])
        #expect(body(try #require(StubProtocol.last(port)))["files"] as? [Int] == [])
        try await api.add(magnet: "magnet:?xt=urn:btih:abc", seedTime: nil)
        #expect(body(try #require(StubProtocol.last(port)))["files"] == nil)
    }

    @Test func filesAsksForTheTorrentsList() async throws {
        StubProtocol.answer(port, status: 200, json: #"{"id":"abc","files":[{"index":0,"path":"a","length":1,"downloaded":1,"selected":true}]}"#)
        let files = try await api.files(id: "abc")
        let request = try #require(StubProtocol.last(port))
        #expect(request.httpMethod == "GET" && request.url?.path == "/files/abc")
        #expect(files == [EngineFile(index: 0, path: "a", length: 1, downloaded: 1, selected: true)])
    }

    @Test func selectFilesSendsTheListOrNull() async throws {
        StubProtocol.answer(port, status: 200, json: #"{"ok":true}"#)
        try await api.selectFiles(id: "abc", [1, 3])
        var sent = body(try #require(StubProtocol.last(port)))
        #expect(sent["id"] as? String == "abc" && sent["action"] as? String == "select-files")
        #expect(sent["files"] as? [Int] == [1, 3])
        try await api.selectFiles(id: "abc", nil)
        sent = body(try #require(StubProtocol.last(port)))
        #expect(sent["files"] is NSNull)
    }

    @Test func refusalsMapToErrors() async throws {
        StubProtocol.answer(port, status: 400, json: #"{"error":"torrent is not downloading"}"#)
        await #expect(throws: APIError.badRequest("torrent is not downloading")) { try await api.selectFiles(id: "abc", [0]) }
        StubProtocol.answer(port, status: 404, json: #"{"error":"no such torrent"}"#)
        await #expect(throws: APIError.notFound("no such torrent")) { _ = try await api.files(id: "abc") }
    }
}

/// Answers every request to a port with a canned response and remembers the request.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) private static var answers: [Int: (Int, String)] = [:]
    nonisolated(unsafe) private static var requests: [Int: URLRequest] = [:]
    private static let lock = NSLock()

    static func answer(_ port: UInt16, status: Int, json: String) {
        lock.withLock { answers[Int(port)] = (status, json) }
    }

    static func last(_ port: UInt16) -> URLRequest? {
        lock.withLock { requests[Int(port)] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let port = request.url?.port ?? 0
        let answer = Self.lock.withLock { () -> (Int, String)? in
            Self.requests[port] = request
            return Self.answers[port]
        }
        let (status, json) = answer ?? (500, "{}")
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

extension URLRequest {
    /// A URLProtocol sees the body as a stream.
    var bodyData: Data {
        if let httpBody { return httpBody }
        guard let stream = httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}

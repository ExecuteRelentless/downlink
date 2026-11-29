import Foundation
import Testing
import TorlinkKit

@Suite struct SearchDocumentDecoding {
    @Test func decodesARealSearchCapture() throws {
        let doc = try SearchDocument.decode(Fixture.data("search-ok.json"))
        #expect(doc.query == "big buck bunny")
        #expect(doc.count == 13)
        #expect(doc.results.count == 13)
        let first = try #require(doc.results.first)
        #expect(first.id == "a9df29de659e590a8ad3cb084407be38ec2ce4f2")
        #expect(first.sizeBytes == 219_538_056)
        #expect(first.seeders == 1)
        #expect(first.source == "tpb-movies")
        #expect(first.added == 1_290_433_222)
        #expect(first.magnet.hasPrefix("magnet:?xt=urn:btih:a9df29de"))
        #expect(doc.sources["bittorrented"]?.ok == false)
        #expect(doc.sources["bittorrented"]?.code == "HTTP 401")
        #expect(doc.sources.values.filter(\.ok).count == 7)
    }

    @Test func toleratesFractionalAddedAndMissingFields() throws {
        let json = """
        {"query":"x","category":"anime","count":2,"sources":{},"results":[
          {"infoHash":"ABCDEF0123456789ABCDEF0123456789ABCDEF01","name":"A","sizeBytes":10,
           "seeders":3,"leechers":null,"source":"nyaa","magnet":"magnet:?xt=urn:btih:abc","added":1732800000.75},
          {"name":"no hash, dropped"}
        ]}
        """
        let doc = try SearchDocument.decode(Data(json.utf8))
        #expect(doc.results.count == 1)
        let r = try #require(doc.results.first)
        #expect(r.id == "abcdef0123456789abcdef0123456789abcdef01")
        #expect(r.added == 1_732_800_000.75)
        #expect(r.leechers == 0)
        #expect(r.numFiles == nil)
    }

    @Test func allSourcesFailedStillDecodes() throws {
        let doc = try SearchDocument.decode(Fixture.data("search-all-failed.json"))
        #expect(doc.results.isEmpty)
        #expect(doc.allSourcesFailed)
        #expect(doc.sources["eztv"]?.error == "timed out after 20s")
    }
}

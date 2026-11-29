import Testing
import DownlinkKit

/// The source list belongs to whichever torlnk is installed; the app's table is only labels.
@Suite struct SourcesTests {
    @Test func unknownSourcesGetAReadableLabel() throws {
        let doc = try SearchDocument.decode(Fixture.data("search-unknown-source.json"))
        #expect(doc.sources.keys.sorted() == ["fresh-feed", "newsite", "subsplease", "yts"])
        #expect(Sources.label("newsite") == "Newsite")
        #expect(Sources.label("fresh-feed") == "Fresh Feed")
        #expect(Sources.label("tpb-movies") == "TPB Movies")
        #expect(Sources.label("yts") == "YTS")
    }

    @Test func onlyFeedsWithoutSwarmHealthHideAZeroSeedCount() throws {
        let doc = try SearchDocument.decode(Fixture.data("search-unknown-source.json"))
        let newsite = try #require(doc.results.first { $0.source == "newsite" })
        let subsplease = try #require(doc.results.first { $0.source == "subsplease" })
        #expect(Sources.seedsKnown(newsite))
        #expect(!Sources.seedsKnown(subsplease))
    }
}

import Testing
import DownlinkKit

@Suite struct MagnetInputTests {
    let hex = "a9df29de659e590a8ad3cb084407be38ec2ce4f2"

    @Test func recognisesMagnetsAndBareHashes() {
        #expect(MagnetInput.isMagnetOrHash("magnet:?xt=urn:btih:A9DF29DE659E590A8AD3CB084407BE38EC2CE4F2&dn=Big"))
        #expect(MagnetInput.isMagnetOrHash("  magnet:?dn=x&xt=urn:btih:VHPSTXTFTZMQVCWTZMEEIB56HDWCZZHS  "))
        #expect(MagnetInput.isMagnetOrHash(hex))
        #expect(MagnetInput.isMagnetOrHash(hex.uppercased()))
    }

    @Test func leavesOrdinaryQueriesAlone() {
        #expect(!MagnetInput.isMagnetOrHash("big buck bunny"))
        #expect(!MagnetInput.isMagnetOrHash(String(hex.dropLast())))
        #expect(!MagnetInput.isMagnetOrHash("magnet:?dn=no-hash"))
        #expect(!MagnetInput.isMagnetOrHash("see magnet:?xt=urn:btih:\(hex)"))
    }

    @Test func extractsALowercaseHexInfoHash() {
        #expect(MagnetInput.infoHash(from: "magnet:?xt=urn:btih:A9DF29DE659E590A8AD3CB084407BE38EC2CE4F2&dn=Big") == hex)
        #expect(MagnetInput.infoHash(from: "magnet:?xt=urn:btih:VHPSTXTFTZMQVCWTZMEEIB56HDWCZZHS") == hex)
        #expect(MagnetInput.infoHash(from: hex.uppercased()) == hex)
        #expect(MagnetInput.infoHash(from: "dune") == nil)
    }
}

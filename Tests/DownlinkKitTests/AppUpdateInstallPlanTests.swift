import Foundation
import Testing
import DownlinkKit

/// `InstallPlan`: can this copy replace itself, and where does the new copy wait?
@Suite struct AppUpdateInstallPlanTests {
    let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    let apps = URL(fileURLWithPath: "/Applications/Downlink.app", isDirectory: true)

    func plan(_ bundle: URL?, readOnly: Bool = false, writable: Bool = true, free: Int64? = 50_000_000_000,
              disabled: String? = nil) -> Result<InstallPlan, InstallPlan.Refusal> {
        InstallPlan.make(bundle: bundle, volumeReadOnly: readOnly, parentWritable: writable, freeBytes: free,
                         disabledReason: disabled, id: id)
    }

    @Test func aWritableApplicationsFolderGetsASiblingStageOnTheSameVolume() throws {
        let result = try plan(apps).get()
        #expect(result.target == apps)
        #expect(result.stageDir.path == "/Applications/.Downlink-update-11111111-2222-3333-4444-555555555555.noindex")
        #expect(result.stagedApp.path == "/Applications/.Downlink-update-11111111-2222-3333-4444-555555555555.noindex/Downlink.app")
    }

    @Test func aRenamedBundleKeepsItsName() throws {
        let renamed = URL(fileURLWithPath: "/Users/me/Apps/Downlink Torrent (2).app", isDirectory: true)
        let result = try plan(renamed).get()
        #expect(result.target == renamed)
        #expect(result.stagedApp.lastPathComponent == "Downlink Torrent (2).app")
        #expect(result.stageDir.deletingLastPathComponent().path == "/Users/me/Apps")
    }

    @Test func aDevelopmentBuildIsRefusedFirst() {
        #expect(plan(nil, disabled: "Updates are off in development builds.") == .failure(.developmentBuild("Updates are off in development builds.")))
        #expect(plan(apps, writable: false, disabled: "x") == .failure(.developmentBuild("x")))
        #expect(plan(nil) == .failure(.developmentBuild(AppUpdateText.noBundle)))
    }

    @Test func translocatedAndDiskImageCopiesAreRefused() {
        let translocated = URL(fileURLWithPath: "/private/var/folders/x/T/AppTranslocation/ABC/d/Downlink.app")
        #expect(plan(translocated, readOnly: true) == .failure(.translocated))
        #expect(plan(URL(fileURLWithPath: "/Volumes/Downlink 1.2.0/Downlink.app"), readOnly: true) == .failure(.diskImage))
    }

    @Test func aFolderThisUserCantWriteIsRefused() {
        #expect(plan(apps, writable: false) == .failure(.notWritable))
        #expect(plan(URL(fileURLWithPath: "/System/Applications/Downlink.app"), readOnly: true) == .failure(.notWritable),
                "a read-only volume that isn't a disk image")
    }

    @Test func lessThan700MBFreeIsRefused() {
        #expect(plan(apps, free: 699_999_999) == .failure(.lowSpace))
        #expect((try? plan(apps, free: 700_000_000).get()) != nil)
        #expect((try? plan(apps, free: nil).get()) != nil, "unknown free space doesn't block; the copy fails plainly if it must")
    }

    @Test func everyRefusalHasPlainWords() {
        let refusals: [InstallPlan.Refusal] = [.translocated, .diskImage, .notWritable, .lowSpace, .developmentBuild("Off here.")]
        for refusal in refusals {
            #expect(!AppUpdateText.refusal(refusal).isEmpty)
        }
        #expect(AppUpdateText.refusal(.developmentBuild("Off here.")) == "Off here.")
    }
}

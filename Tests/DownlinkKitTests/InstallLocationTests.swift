import Testing
import DownlinkKit

/// Is the app running from somewhere it should be moved out of first?
@Suite struct InstallLocationTests {
    @Test func aTranslocatedCopyIsCaughtEvenOnAReadOnlyVolume() {
        let path = "/private/var/folders/m3/kpkt0vkn/T/AppTranslocation/8A1F2C3D-0000-4E5F-9ABC-1234567890AB/d/Downlink.app"
        #expect(InstallLocation.classify(bundlePath: path, volumeReadOnly: true) == .translocated)
        #expect(InstallLocation.classify(bundlePath: path, volumeReadOnly: false) == .translocated)
    }

    @Test func theMountedDiskImageIsCaught() {
        #expect(InstallLocation.classify(bundlePath: "/Volumes/Downlink 1.0.0/Downlink.app", volumeReadOnly: true) == .diskImage)
    }

    @Test func applicationsAWritableDriveAndADevBuildAreFine() {
        #expect(InstallLocation.classify(bundlePath: "/Applications/Downlink.app", volumeReadOnly: false) == .fine)
        #expect(InstallLocation.classify(bundlePath: "/Users/me/Applications/Downlink.app", volumeReadOnly: false) == .fine)
        #expect(InstallLocation.classify(bundlePath: "/Volumes/Elements/Apps/Downlink.app", volumeReadOnly: false) == .fine)
        #expect(InstallLocation.classify(bundlePath: "/Users/me/Documents/Downlink/mac/build.nosync/Downlink (Debug).app",
                                         volumeReadOnly: false) == .fine)
        // The sealed system volume is read-only but is not a disk image.
        #expect(InstallLocation.classify(bundlePath: "/System/Applications/Downlink.app", volumeReadOnly: true) == .fine)
    }
}

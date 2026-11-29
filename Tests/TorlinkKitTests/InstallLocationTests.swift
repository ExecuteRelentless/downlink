import Testing
import TorlinkKit

/// Is the app running from somewhere it should be moved out of first?
@Suite struct InstallLocationTests {
    @Test func aTranslocatedCopyIsCaughtEvenOnAReadOnlyVolume() {
        let path = "/private/var/folders/m3/kpkt0vkn/T/AppTranslocation/8A1F2C3D-0000-4E5F-9ABC-1234567890AB/d/Torlink.app"
        #expect(InstallLocation.classify(bundlePath: path, volumeReadOnly: true) == .translocated)
        #expect(InstallLocation.classify(bundlePath: path, volumeReadOnly: false) == .translocated)
    }

    @Test func theMountedDiskImageIsCaught() {
        #expect(InstallLocation.classify(bundlePath: "/Volumes/Torlink 1.0.0/Torlink.app", volumeReadOnly: true) == .diskImage)
    }

    @Test func applicationsAWritableDriveAndADevBuildAreFine() {
        #expect(InstallLocation.classify(bundlePath: "/Applications/Torlink.app", volumeReadOnly: false) == .fine)
        #expect(InstallLocation.classify(bundlePath: "/Users/me/Applications/Torlink.app", volumeReadOnly: false) == .fine)
        #expect(InstallLocation.classify(bundlePath: "/Volumes/Elements/Apps/Torlink.app", volumeReadOnly: false) == .fine)
        #expect(InstallLocation.classify(bundlePath: "/Users/me/Documents/Torlink/mac/build.nosync/Torlink (Debug).app",
                                         volumeReadOnly: false) == .fine)
        // The sealed system volume is read-only but is not a disk image.
        #expect(InstallLocation.classify(bundlePath: "/System/Applications/Torlink.app", volumeReadOnly: true) == .fine)
    }
}

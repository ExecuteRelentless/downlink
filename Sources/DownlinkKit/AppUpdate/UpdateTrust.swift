import Foundation

/// The keys a Downlink update must be signed with, and the one app they update.
public enum UpdateTrust {
    /// Base64 raw Ed25519 public keys. Empty until the owner makes the signing key
    /// (`scripts/make-update-key.sh`); while it is empty the updater is off. To rotate, ship a
    /// release signed by the old key that lists both.
    public static let publicKeys: [String] = ["GLfbQ1Eer+5YWmvZS70xKN//3H2goxL8IZGUPbD/oiY="]

    /// The only bundle id the updater runs for (D5).
    public static let bundleID = "com.executerelentless.downlink"
}

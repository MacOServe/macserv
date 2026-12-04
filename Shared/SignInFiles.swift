#if SIGN_IN
import Foundation

/// Paths shared by the app and the helper for Sign-in (Authelia).
enum SignInFiles {
    static var directory: String { MSConstants.rootDataDirectory + "/signin" }
    static var dataDirectory: String { directory + "/data" }
    /// Where Authelia writes the messages it would email (codes for setting up a second factor).
    static var messages: String { dataDirectory + "/messages.txt" }
    static let messagesTailBytes = 65_536
    /// Authelia's secrets: the helper never hands these back to the app.
    static var secretsDirectory: String { directory + "/secrets" }
}
#endif

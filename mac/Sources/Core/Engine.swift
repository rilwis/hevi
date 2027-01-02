import Foundation

/// Where speech becomes text. A failure never switches it: a user who chose this Mac must not have their voice sent away.
enum Engine: String {
    case local, cloud

    /// Nil until the user chooses. People who saved a key before there was a choice stay on the cloud.
    static var current: Engine? {
        get { UserDefaults.standard.string(forKey: "engine").flatMap(Engine.init) ?? (Keychain.get() == nil ? nil : .cloud) }
        set { UserDefaults.standard.set(newValue?.rawValue, forKey: "engine") }
    }
}

import Foundation
import BotsCore

/// Permission applies to one normalized dashboard URL, account, and disclosure.
struct AISharingConsent: Codable, Equatable {
    static let currentVersion = 1
    static let requiredMessage = "Review and allow AI data sharing in Connection before connecting to this server."

    let serverURL: String
    let username: String
    let version: Int

    init(profile: ServerProfile) throws {
        serverURL = try profile.validatedURL().absoluteString
        username = profile.username
        version = Self.currentVersion
    }

    func covers(_ profile: ServerProfile) -> Bool {
        version == Self.currentVersion && username == profile.username
            && serverURL == (try? profile.validatedURL().absoluteString)
    }
}

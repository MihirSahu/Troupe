import Foundation
import BotsCore

struct AppInformation: Equatable {
    let version: String
    let build: String
    let platform: String
    let operatingSystem: String

    static var current: Self {
        #if os(iOS)
        let platform = "iOS / iPadOS"
        #else
        let platform = "macOS"
        #endif
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return Self(version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development",
                    build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "Unavailable",
                    platform: platform,
                    operatingSystem: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")
    }
}

/// An allowlist of technical state, never a serialization of the model or logs.
struct SupportReport: Equatable {
    enum Connection: String { case sample, notConfigured = "Not configured", disconnected, connecting, connected }
    enum Address: String { case notConfigured = "Not configured", invalid, https = "HTTPS", httpException = "HTTP exception" }

    let app: AppInformation
    let connection: Connection
    let address: Address
    let sharingAllowed: Bool
    let conversationReady: Bool
    let connectionIssuePresent: Bool
    let unreadableCache: Bool
    let cleanupNeeded: Bool

    var text: String {
        """
        Troupe support report (format 1)
        App version: \(app.version)
        App build: \(app.build)
        Platform: \(app.platform)
        OS version: \(app.operatingSystem)
        Connection: \(connection.rawValue)
        Server address type: \(address.rawValue)
        AI data sharing allowed: \(yesNo(sharingAllowed))
        Conversation ready: \(yesNo(conversationReady))
        Connection issue present: \(yesNo(connectionIssuePresent))
        Unreadable local cache: \(yesNo(unreadableCache))
        Local cleanup needed: \(yesNo(cleanupNeeded))

        No server addresses, account or bot names, credentials, messages, drafts,
        attachments, device identifiers, or raw error logs are included.
        """ + "\n"
    }

    private func yesNo(_ value: Bool) -> String { value ? "Yes" : "No" }
}

extension AppModel {
    func supportReport(app: AppInformation = .current) -> SupportReport {
        let connection: SupportReport.Connection
        if demo { connection = .sample }
        else if connecting { connection = .connecting }
        else if connected { connection = .connected }
        else { connection = profile.url.isEmpty ? .notConfigured : .disconnected }

        let address: SupportReport.Address
        if profile.url.isEmpty { address = .notConfigured }
        else if let url = try? profile.validatedURL() { address = url.scheme == "https" ? .https : .httpException }
        else { address = .invalid }

        return SupportReport(app: app, connection: connection, address: address,
                             sharingAllowed: hasAISharingConsent, conversationReady: conversationReady,
                             connectionIssuePresent: connectionIssue != nil,
                             unreadableCache: hasUnreadableCache, cleanupNeeded: localCleanupNeeded)
    }
}

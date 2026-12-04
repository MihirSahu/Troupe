import Foundation
import Security
import BotsCore

struct SavedCredential: Codable { var username: String; var password: String }

/// Presentation overrides belong to this device, not the bot's configuration.
struct BotListPreference: Codable, Equatable {
    var pinned: Bool?
    var hidden: Bool?

    func applying(to bot: Bot) -> Bot {
        var result = bot
        if let pinned { result.metadata["pinned"] = .bool(pinned) }
        if let hidden { result.metadata["hidden"] = .bool(hidden) }
        return result
    }
}

struct PendingDecisionResponse: Codable, Hashable {
    let profile: String
    let sessionID: String
    let requestID: String
    let questionID: String?
    let executionGeneration: Int?
    init(_ decision: Decision) {
        profile = decision.profile; sessionID = decision.sessionID
        requestID = decision.kind.contains("approval") ? (decision.queueID ?? decision.id) : decision.id
        questionID = decision.questionID
        executionGeneration = decision.executionGeneration
    }
}

@MainActor struct CredentialAccess {
    var load: (String) -> SavedCredential?
    var save: (SavedCredential, String) throws -> Void
    var remove: (String) throws -> Void
    static let system = CredentialAccess(load: CredentialStore.load, save: { try CredentialStore.save($0, server: $1) }, remove: CredentialStore.remove)
}

enum CredentialStore {
    private static func query(_ server: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "PersonalBots.dashboard", kSecAttrAccount as String: server]
    }
    static func load(_ server: String) -> SavedCredential? {
        var q = query(server); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(SavedCredential.self, from: data)
    }
    static func save(_ credential: SavedCredential, server: String) throws {
        let data = try JSONEncoder().encode(credential)
        var q = query(server)
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw KeychainError(operation: .save, status: status) }
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let added = SecItemAdd(q as CFDictionary, nil)
        guard added == errSecSuccess else { throw KeychainError(operation: .save, status: added) }
    }
    static func remove(_ server: String) throws {
        let status = SecItemDelete(query(server) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(operation: .remove, status: status) }
    }
}

struct KeychainError: LocalizedError {
    enum Operation { case save, remove }
    let operation: Operation
    let status: OSStatus
    var errorDescription: String? {
        let summary = operation == .save ? StoreError.keychain.localizedDescription : StoreError.keychainRemoval.localizedDescription
        let detail = SecCopyErrorMessageString(status, nil) as String? ?? "Unknown Keychain error"
        return "\(summary) \(detail) (Keychain error \(status))."
    }
}

enum StoreError: LocalizedError {
    case keychain, keychainRemoval, cleanupRequired, unreadableCache
    var errorDescription: String? {
        switch self {
        case .keychain: return "Could not save the dashboard login in Keychain. You can connect without saving it."
        case .keychainRemoval: return "Could not remove the saved dashboard login from Keychain. Retry clearing local data."
        case .cleanupRequired: return "Finish clearing local data in Connection before signing in again."
        case .unreadableCache: return "The local drafts/cache could not be read. The original file has been preserved. Restore it or explicitly clear local data in Connection before saving again."
        }
    }
}

@MainActor
final class LocalStore {
    struct Content: Codable {
        var profile = ServerProfile()
        var aiSharingConsent: AISharingConsent?
        var cleanupRequested = false
        var pendingCredentialRemovals: Set<String> = []
        var bots: [Bot] = []
        var botListPreferences: [String: BotListPreference] = [:]
        var drafts: [String: String] = [:]
        var transcripts: [String: [ChatMessage]] = [:]
        var readThrough: [String: Double] = [:]
        var pendingSends: [String: PendingSubmission] = [:]
        var pendingDecisionResponses: Set<PendingDecisionResponse> = []
        init() { }
        enum CodingKeys: String, CodingKey {
            case profile, aiSharingConsent, cleanupRequested, pendingCredentialRemovals, bots, botListPreferences, drafts, transcripts, readThrough, pendingSends, pendingDecisionResponses
        }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            profile = try values.decodeIfPresent(ServerProfile.self, forKey: .profile) ?? ServerProfile()
            aiSharingConsent = try values.decodeIfPresent(AISharingConsent.self, forKey: .aiSharingConsent)
            cleanupRequested = try values.decodeIfPresent(Bool.self, forKey: .cleanupRequested) ?? false
            pendingCredentialRemovals = try values.decodeIfPresent(Set<String>.self, forKey: .pendingCredentialRemovals) ?? []
            bots = try values.decodeIfPresent([Bot].self, forKey: .bots) ?? []
            botListPreferences = try values.decodeIfPresent([String: BotListPreference].self, forKey: .botListPreferences) ?? [:]
            drafts = try values.decodeIfPresent([String: String].self, forKey: .drafts) ?? [:]
            transcripts = try values.decodeIfPresent([String: [ChatMessage]].self, forKey: .transcripts) ?? [:]
            readThrough = try values.decodeIfPresent([String: Double].self, forKey: .readThrough) ?? [:]
            pendingSends = try values.decodeIfPresent([String: PendingSubmission].self, forKey: .pendingSends) ?? [:]
            pendingDecisionResponses = try values.decodeIfPresent(Set<PendingDecisionResponse>.self, forKey: .pendingDecisionResponses) ?? []
        }
    }
    var content: Content
    private let url: URL
    private(set) var unreadable = false
    init(directory: URL? = nil) {
        let directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PersonalBots", isDirectory: true)
        url = directory.appendingPathComponent("presentation.json")
        do {
            content = try JSONDecoder().decode(Content.self, from: Data(contentsOf: url))
            content.transcripts = content.transcripts.mapValues { Array($0.filter(\.isConversationMessage).suffix(HistoryPage.cacheLimit)) }
        }
        catch {
            content = Content()
            unreadable = FileManager.default.fileExists(atPath: url.path)
        }
    }
    func key(_ bot: String) -> String { content.profile.url + "|" + bot }
    func save() throws {
        guard !unreadable else { throw StoreError.unreadableCache }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        #if os(iOS)
        try JSONEncoder().encode(content).write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try JSONEncoder().encode(content).write(to: url, options: [.atomic])
        #endif
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    func clear(pendingCredentialRemovals: Set<String> = []) throws {
        if !pendingCredentialRemovals.isEmpty {
            // Keep only the Keychain lookup keys needed for a retry after relaunch.
            // Replace the cache atomically so a failed write preserves the old
            // account's lookup key and the previously saved cleanup marker.
            let previous = content
            let wasUnreadable = unreadable
            content = Content()
            content.cleanupRequested = true
            content.pendingCredentialRemovals = pendingCredentialRemovals
            unreadable = false
            do { try save() }
            catch { content = previous; unreadable = wasUnreadable; throw error }
            return
        }
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        content = Content(); unreadable = false
    }
}

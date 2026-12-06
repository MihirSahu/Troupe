import Foundation
import Testing
import BotsCore
@testable import PersonalBots

private actor OnboardingConnection: HermesConnection {
    nonisolated let events: AsyncStream<JSONValue>
    private let emitter: AsyncStream<JSONValue>.Continuation
    private(set) var methods: [String] = []
    private var failure: BotsError?
    private var networkFailure = false
    private var roster: JSONValue = .object(["profiles": .array([])])
    private var holdConnect = false
    private var connectGate: CheckedContinuation<Void, Never>?
    private var observers: [CheckedContinuation<Void, Never>] = []

    init() {
        let pair = AsyncStream<JSONValue>.makeStream()
        events = pair.stream; emitter = pair.continuation
    }
    func setFailure(_ value: BotsError?) { failure = value }
    func setNetworkFailure() { networkFailure = true }
    func setRoster(_ value: JSONValue) { roster = value }
    func pauseConnect() { holdConnect = true }
    func waitForConnect() async {
        if methods.contains("connect") { return }
        await withCheckedContinuation { observers.append($0) }
    }
    func releaseConnect() { connectGate?.resume(); connectGate = nil }
    func connect(username: String, password: String) async throws {
        methods.append("connect")
        observers.forEach { $0.resume() }; observers = []
        if holdConnect { await withCheckedContinuation { connectGate = $0 } }
        if networkFailure { throw URLError(.cannotConnectToHost) }
        if let failure { throw failure }
    }
    func disconnect() { methods.append("disconnect") }
    func forget() { methods.append("forget"); emitter.finish() }
    func answerServerRequest(id: String, result: JSONValue) { methods.append("answer") }
    func declineServerRequest(id: String, method: String) { methods.append("decline") }
    func rpc(_ method: String, params: [String: JSONValue]) -> JSONValue {
        methods.append(method)
        return method == "profiles.list" ? roster : .object([:])
    }
    func request(_ path: String, method: String, body: JSONValue?) -> JSONValue {
        methods.append(method + " " + path)
        return .object([:])
    }
}

@MainActor private final class OnboardingFixture {
    static let profile = ServerProfile(url: "https://fixture.invalid/hermes", username: "fixture")
    let directory: URL
    let connection = OnboardingConnection()
    var saved: [String: SavedCredential] = [:]
    var failRemoval = false
    var beforeRemoval: (() -> Void)?
    var transportsCreated = 0
    lazy var model = makeModel()

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("troupe-onboarding-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    func makeModel() -> AppModel {
        AppModel(directory: directory, credentials: CredentialAccess(
            load: { [unowned self] in saved[$0] },
            save: { [unowned self] in saved[$1] = $0 },
            remove: { [unowned self] server in
                beforeRemoval?()
                if failRemoval { throw StoreError.keychainRemoval }
                saved.removeValue(forKey: server)
            }), makeTransport: { [unowned self] _ in transportsCreated += 1; return connection })
    }
    func allowAndConnect(remember: Bool = true) async throws {
        model.profile = Self.profile
        try model.allowAISharing()
        await model.connect(password: "fixture-only", remember: remember)
        #expect(model.connected)
    }
    func cleanup() async throws {
        failRemoval = false
        await model.signOut()
        try FileManager.default.removeItem(at: directory)
    }
}

@Suite @MainActor struct OnboardingTests {
    @Test func `manual and automatic login require explicit consent before creating a transport`() async throws {
        let f = try OnboardingFixture()
        f.model.profile = OnboardingFixture.profile
        f.saved[f.model.profile.url] = SavedCredential(username: "fixture", password: "fixture-only")
        await f.model.connect(password: "fixture-only", remember: true)
        await f.model.launch()
        #expect(f.transportsCreated == 0)
        #expect(!f.model.connected && !f.model.connecting)
        #expect(f.model.connectionIssue == AISharingConsent.requiredMessage)
        #expect(await f.connection.methods == [])
        try await f.cleanup()
    }

    @Test func `legacy caches remain readable but do not silently grant permission`() async throws {
        let f = try OnboardingFixture()
        let file = f.directory.appendingPathComponent("presentation.json")
        let data = Data(#"{"profile":{"name":"Fixture","url":"https://fixture.invalid/hermes","username":"fixture"},"drafts":{"saved":"Keep this draft"}}"#.utf8)
        try data.write(to: file)
        f.saved[OnboardingFixture.profile.url] = SavedCredential(username: "fixture", password: "fixture-only")
        let model = f.makeModel()
        await model.launch()
        #expect(!model.hasAISharingConsent)
        #expect(model.connectionIssue == AISharingConsent.requiredMessage)
        #expect(f.transportsCreated == 0)
        #expect(LocalStore(directory: f.directory).content.drafts["saved"] == "Keep this draft")
        #expect(try Data(contentsOf: file) == data)
        try await f.cleanup()
    }

    @Test(arguments: [
        ServerProfile(url: "https://other.invalid/hermes", username: "fixture"),
        ServerProfile(url: "https://fixture.invalid/other", username: "fixture"),
        ServerProfile(url: "https://fixture.invalid:8443/hermes", username: "fixture"),
        ServerProfile(url: "https://fixture.invalid/hermes", username: "another-account")
    ])
    func `consent cannot authorize another server path port or account`(_ changed: ServerProfile) async throws {
        let f = try OnboardingFixture()
        f.model.profile = OnboardingFixture.profile
        try f.model.allowAISharing()
        f.model.profile = changed
        #expect(!f.model.hasAISharingConsent)
        await f.model.connect(password: "must-not-be-sent", remember: true)
        #expect(f.transportsCreated == 0)
        #expect(f.model.connectionIssue == AISharingConsent.requiredMessage)
        try await f.cleanup()
    }

    @Test func `accepted consent survives restart and permits saved login for only that account`() async throws {
        let f = try OnboardingFixture()
        try await f.allowAndConnect()
        let restarted = f.makeModel()
        #expect(restarted.hasAISharingConsent)
        await restarted.launch()
        #expect(restarted.connected)
        #expect(f.transportsCreated == 2)
        await restarted.signOut()
        #expect(!restarted.hasAISharingConsent)
        try await f.cleanup()
    }

    @Test func `an obsolete disclosure requires fresh consent`() async throws {
        let f = try OnboardingFixture()
        f.model.profile = OnboardingFixture.profile
        try f.model.allowAISharing()
        let file = f.directory.appendingPathComponent("presentation.json")
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var consent = try #require(json["aiSharingConsent"] as? [String: Any])
        consent["version"] = 0
        json["aiSharingConsent"] = consent
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        let restarted = f.makeModel()
        restarted.profile = OnboardingFixture.profile
        await restarted.connect(password: "must-not-be-sent", remember: true)
        #expect(!restarted.hasAISharingConsent)
        #expect(f.transportsCreated == 0)
        try await f.cleanup()
    }

    @Test func `consent is not granted when its local persistence fails`() async throws {
        let f = try OnboardingFixture()
        let file = f.directory.appendingPathComponent("presentation.json")
        let original = Data("not a readable cache".utf8)
        try original.write(to: file)
        let model = f.makeModel()
        model.profile = OnboardingFixture.profile
        #expect(throws: StoreError.unreadableCache) { try model.allowAISharing() }
        #expect(!model.hasAISharingConsent)
        await model.connect(password: "must-not-be-sent", remember: true)
        #expect(f.transportsCreated == 0)
        #expect(try Data(contentsOf: file) == original)
        try await f.cleanup()
    }

    @Test func `sign out revokes permission and clears credentials cache and account without server mutations`() async throws {
        let f = try OnboardingFixture()
        try await f.allowAndConnect()
        let store = LocalStore(directory: f.directory)
        store.content.drafts["draft"] = "private draft"
        store.content.transcripts["chat"] = [ChatMessage(role: "assistant", text: "private reply")]
        try store.save()
        let methods = await f.connection.methods
        f.beforeRemoval = {
            let intent = LocalStore(directory: f.directory).content
            #expect(intent.cleanupRequested && intent.aiSharingConsent == nil)
            #expect(intent.pendingCredentialRemovals.contains(OnboardingFixture.profile.url))
        }
        await f.model.signOut()
        f.beforeRemoval = nil
        #expect(f.saved.isEmpty)
        #expect(!f.model.hasAISharingConsent && !f.model.connected)
        #expect(f.model.profile.url.isEmpty && f.model.bots.isEmpty && f.model.draft.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.directory.appendingPathComponent("presentation.json").path))
        #expect(LocalStore(directory: f.directory).content.aiSharingConsent == nil)
        #expect(await f.connection.methods == methods + ["forget"])
        await f.model.launch()
        await f.model.send()
        #expect(f.transportsCreated == 1)
        try await f.cleanup()
    }

    @Test func `revocation during login cannot be undone by a late successful response`() async throws {
        let f = try OnboardingFixture()
        f.model.profile = OnboardingFixture.profile
        try f.model.allowAISharing()
        await f.connection.pauseConnect()
        let login = Task { await f.model.connect(password: "fixture-only", remember: true) }
        await f.connection.waitForConnect()
        await f.model.signOut()
        await f.connection.releaseConnect()
        await login.value
        #expect(!f.model.connected && !f.model.hasAISharingConsent && !f.model.connecting)
        #expect(f.saved.isEmpty)
        #expect(LocalStore(directory: f.directory).content.aiSharingConsent == nil)
        #expect(!(await f.connection.methods).contains("profiles.list"))
        try await f.cleanup()
    }

    @Test func `a Keychain removal failure is visible and can be retried after sign out`() async throws {
        let f = try OnboardingFixture()
        try await f.allowAndConnect()
        f.failRemoval = true
        await f.model.signOut()
        #expect(!f.model.hasAISharingConsent && !f.model.connected)
        #expect(f.model.localCleanupNeeded)
        #expect(f.model.notice == StoreError.keychainRemoval.localizedDescription)
        #expect(!f.saved.isEmpty)
        f.model.profile = OnboardingFixture.profile
        #expect(throws: StoreError.cleanupRequired) { try f.model.allowAISharing() }
        await f.model.connect(password: "fixture-only", remember: true)
        #expect(f.transportsCreated == 1)
        f.failRemoval = false
        await f.model.signOut()
        #expect(!f.model.localCleanupNeeded && f.saved.isEmpty)
        try await f.cleanup()
    }

    @Test(arguments: [BotsError.signInRejected, .unsupportedAuthentication, .sessionRejected])
    func `failed login preserves consent but never saves the rejected credential`(_ error: BotsError) async throws {
        let f = try OnboardingFixture()
        f.model.profile = OnboardingFixture.profile
        try f.model.allowAISharing()
        await f.connection.setFailure(error)
        await f.model.connect(password: "fixture-only", remember: true)
        #expect(!f.model.connected && !f.model.connecting)
        #expect(f.model.hasAISharingConsent)
        #expect(f.model.connectionIssue == error.localizedDescription)
        #expect(f.saved.isEmpty)
        #expect(!(await f.connection.methods).contains("profiles.list"))
        try await f.cleanup()
    }

    @Test func `failed Keychain cleanup remains retryable after relaunch without retaining chats or consent`() async throws {
        let f = try OnboardingFixture()
        try await f.allowAndConnect()
        let store = LocalStore(directory: f.directory)
        store.content.bots = Bot.samples
        store.content.drafts["private"] = "private draft"
        store.content.transcripts["private"] = [ChatMessage(role: "user", text: "private message")]
        try store.save()
        let signingOut = f.makeModel()
        f.failRemoval = true
        await signingOut.signOut()
        let journal = LocalStore(directory: f.directory).content
        #expect(journal.pendingCredentialRemovals == [OnboardingFixture.profile.url])
        #expect(journal.aiSharingConsent == nil && journal.profile.url.isEmpty)
        #expect(journal.bots.isEmpty && journal.drafts.isEmpty && journal.transcripts.isEmpty)
        let restarted = f.makeModel()
        #expect(restarted.localCleanupNeeded)
        #expect(!restarted.hasAISharingConsent && restarted.profile.url.isEmpty)
        restarted.profile = OnboardingFixture.profile
        #expect(throws: StoreError.cleanupRequired) { try restarted.allowAISharing() }
        await restarted.launch()
        #expect(f.transportsCreated == 1)
        f.failRemoval = false
        await restarted.signOut()
        #expect(!restarted.localCleanupNeeded && f.saved.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.directory.appendingPathComponent("presentation.json").path))
        try await f.cleanup()
    }

    @Test func `an interrupted sign out cannot restore the account cache or automatic login`() async throws {
        let f = try OnboardingFixture()
        try await f.allowAndConnect()
        let store = LocalStore(directory: f.directory)
        store.content.cleanupRequested = true
        store.content.bots = Bot.samples
        store.content.drafts["private"] = "private draft"
        try store.save()
        let restarted = f.makeModel()
        #expect(restarted.localCleanupNeeded && !restarted.hasAISharingConsent)
        #expect(restarted.profile.url.isEmpty && restarted.bots.isEmpty)
        await restarted.launch()
        #expect(f.transportsCreated == 1)
        #expect(restarted.connectionIssue == StoreError.cleanupRequired.localizedDescription)
        await restarted.signOut()
        #expect(f.saved.isEmpty && !restarted.localCleanupNeeded)
        #expect(!FileManager.default.fileExists(atPath: f.directory.appendingPathComponent("presentation.json").path))
        try await f.cleanup()
    }

    @Test func `incomplete disk and Keychain cleanup warns about saved consent and remains retryable`() async throws {
        let f = try OnboardingFixture()
        try await f.allowAndConnect()
        f.failRemoval = true
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: f.directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.directory.path) }
        await f.model.signOut()
        #expect(!f.model.connected && !f.model.hasAISharingConsent && f.model.localCleanupNeeded)
        #expect(f.model.notice?.contains("before restarting Troupe") == true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.directory.path)
        #expect(LocalStore(directory: f.directory).content.aiSharingConsent != nil)
        f.failRemoval = false
        await f.model.signOut()
        #expect(!f.model.localCleanupNeeded && f.saved.isEmpty)
        #expect(LocalStore(directory: f.directory).content.aiSharingConsent == nil)
        try await f.cleanup()
    }

    @Test func `failed previous credential removal during a server switch exposes cleanup and blocks retry`() async throws {
        let f = try OnboardingFixture()
        try await f.allowAndConnect()
        f.model.preview()
        f.model.profile = ServerProfile(url: "https://another.invalid", username: "another")
        try f.model.allowAISharing()
        f.failRemoval = true
        await f.model.connect(password: "new-fixture", remember: true)
        #expect(!f.model.connected && f.model.localCleanupNeeded)
        #expect(f.model.connectionIssue == StoreError.keychainRemoval.localizedDescription)
        #expect(LocalStore(directory: f.directory).content.profile == OnboardingFixture.profile)
        let count = f.transportsCreated
        await f.model.connect(password: "new-fixture", remember: true)
        #expect(f.transportsCreated == count)
        f.failRemoval = false
        await f.model.signOut()
        #expect(!f.model.localCleanupNeeded && f.saved.isEmpty)
        try await f.cleanup()
    }

    @Test func `an unreachable server gives an actionable network error`() async throws {
        let f = try OnboardingFixture()
        f.model.profile = OnboardingFixture.profile
        try f.model.allowAISharing()
        await f.connection.setNetworkFailure()
        await f.model.connect(password: "fixture-only", remember: true)
        #expect(f.model.connectionIssue?.contains("server address and your network connection") == true)
        #expect(!f.model.connected && f.saved.isEmpty)
        f.model.profile.name = "Renamed"
        #expect(f.model.connectionIssue?.contains("server address and your network connection") == true)
        f.model.profile.url = "https://other.invalid"
        #expect(f.model.connectionIssue == AISharingConsent.requiredMessage)
        f.model.profile.url = OnboardingFixture.profile.url
        #expect(f.model.connectionIssue == nil)
        f.model.profile.username = "another-account"
        #expect(f.model.connectionIssue == AISharingConsent.requiredMessage)
        f.model.profile.url = ""
        #expect(f.model.connectionIssue == nil)
        try await f.cleanup()
    }

    @Test func `an HTTP address that redirects suggests HTTPS`() async throws {
        let f = try OnboardingFixture()
        f.model.profile = ServerProfile(url: "http://fixture.invalid", username: "fixture")
        try f.model.allowAISharing()
        await f.connection.setFailure(.http(301))
        await f.model.connect(password: "fixture-only", remember: false)
        #expect(f.model.connectionIssue?.contains("try its https:// address") == true)
        try await f.cleanup()
    }

    @Test func `an unreachable server mentions Local Network access`() async throws {
        let f = try OnboardingFixture()
        f.model.profile = ServerProfile(url: "http://192.168.1.10:9120", username: "fixture")
        try f.model.allowAISharing()
        await f.connection.setNetworkFailure()
        await f.model.connect(password: "fixture-only", remember: false)
        // macOS 14 has no Local Network setting to point to.
        let setting = ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0))
        #expect(f.model.connectionIssue?.contains("If the server is on your local network") == setting)
        try await f.cleanup()
    }

    @Test func `an empty bot roster is a valid connected state and can be refreshed`() async throws {
        let f = try OnboardingFixture()
        try await f.allowAndConnect()
        #expect(f.model.bots.isEmpty && !f.model.conversationReady && f.model.connectionIssue == nil)
        await f.connection.setRoster(.object(["profiles": .array([.object(["name": .string("helper")])])]))
        await f.model.refresh()
        #expect(f.model.bots.map(\.id) == ["helper"])
        #expect((await f.connection.methods).filter { $0 == "profiles.list" }.count == 2)
        try await f.cleanup()
    }

    @Test func `successfully switching servers removes the previous saved login`() async throws {
        let f = try OnboardingFixture()
        try await f.allowAndConnect()
        f.model.preview()
        let next = ServerProfile(url: "https://another.invalid", username: "another")
        f.model.profile = next
        try f.model.allowAISharing()
        await f.model.connect(password: "new-fixture", remember: true)
        #expect(f.model.connected && f.model.hasAISharingConsent)
        #expect(f.saved[OnboardingFixture.profile.url] == nil)
        #expect(f.saved[next.url]?.username == "another")
        try await f.cleanup()
    }
}

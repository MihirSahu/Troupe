import Foundation
import Testing
import BotsCore
import ImageIO
@testable import PersonalBots

private actor ReplyGate {
    private var continuation: CheckedContinuation<JSONValue, Error>?
    private var observers: [CheckedContinuation<Void, Never>] = []
    private var entered = false
    func wait() async throws -> JSONValue {
        entered = true
        observers.forEach { $0.resume() }; observers = []
        return try await withCheckedThrowingContinuation { continuation = $0 }
    }
    func started() async {
        if entered { return }
        await withCheckedContinuation { observers.append($0) }
    }
    func finish(_ result: Result<JSONValue, BotsError>) {
        continuation?.resume(with: result.mapError { $0 as Error }); continuation = nil
    }
}

private actor FakeConnection: HermesConnection {
    enum Reply: Sendable { case value(JSONValue), failure(BotsError), gate(ReplyGate) }
    nonisolated let events: AsyncStream<JSONValue>
    private let emitter: AsyncStream<JSONValue>.Continuation
    private var replies: [String: [Reply]] = [:]
    private var methods: [String] = []
    private var parameters: [String: [String: JSONValue]] = [:]
    private var forgetGate: ReplyGate?
    private var modelRoutes: [String: ModelRoute]?
    private var modelRevision = 1
    func enableModels(_ routes: [String: ModelRoute] = [:]) { modelRoutes = routes }
    private let defaultRoute = ModelRoute(model: "default", provider: "subscription")
    init() {
        let pair = AsyncStream<JSONValue>.makeStream()
        events = pair.stream; emitter = pair.continuation
    }
    func queue(_ method: String, _ reply: Reply) { replies[method, default: []].append(reply) }
    func holdForget(_ gate: ReplyGate) { forgetGate = gate }
    func count(_ method: String) -> Int { methods.filter { $0 == method }.count }
    func lastParameters(_ method: String) -> [String: JSONValue]? { parameters[method] }
    func emit(_ type: String, payload: [String: JSONValue] = [:], profile: String = "mail", session: String = "mail-root", admissionID: String? = nil) {
        var params: [String: JSONValue] = ["type": .string(type), "profile": .string(profile), "session_id": .string(session), "payload": .object(payload)]
        if let admissionID { params["admission_id"] = .string(admissionID) }
        emitter.yield(.object(["method": .string("event"), "params": .object(params)]))
    }
    func emitRequest(_ method: String, id: String = "server-request", profile: String = "mail", session: String = "mail-root") {
        emitter.yield(.object(["id": .string(id), "method": .string(method), "params": .object([
            "profile": .string(profile), "session_id": .string(session), "request_id": .string("request"), "question": .string("Which day?"), "command": .string("Review this action")
        ])]))
    }
    func emitCancellation(id: String) {
        emitter.yield(.object(["method": .string("event"), "params": .object(["type": .string("request.cancel"), "payload": .object(["id": .string(id)])])]))
    }
    func emitClosed() { emitter.yield(.object(["method": .string("connection.closed")])) }
    func connect(username: String, password: String) { methods.append("connect") }
    func disconnect() { }
    func forget() async { if let gate = forgetGate { _ = try? await gate.wait() }; emitter.finish() }
    func answerServerRequest(id: String, result: JSONValue) async throws {
        methods.append("server.answer")
        parameters["server.answer"] = ["id": .string(id), "result": result]
        if let reply = next("server.answer") { _ = try await resolve(reply) }
    }
    func declineServerRequest(id: String, method: String) { methods.append("decline:" + method) }
    func rpc(_ method: String, params: [String: JSONValue]) async throws -> JSONValue {
        methods.append(method)
        parameters[method] = params
        if let reply = next(method) { return try await resolve(reply) }
        switch method {
        case "profiles.list": return Self.roster
        case "session.list":
            let id = (params["profile"]?.string ?? "mail") + "-root"
            return .object(["sessions": .array([.object(["id": .string(id), "title": .string("Bot Chat")])])])
        case "runtime.describe" where modelRoutes != nil:
            return .object(["capabilities": .array([.string("durable-admission-v1")])])
        case "model.options" where modelRoutes != nil:
            return .object(["providers": .array([.object(["slug": .string("subscription"), "authenticated": .bool(true), "models": .array([.string("alternate"), .string("default")])])])])
        case "profiles.describe" where modelRoutes != nil:
            return .object(["model": .object(["default": .string("default"), "provider": .string("subscription")])])
        case "session.mutate" where modelRoutes != nil:
            guard params["operation"] == .string("model"), params["expected_revision"] == .number(Double(modelRevision)),
                  let sid = params["session_id"]?.string, let model = params["payload"]?["model"].string,
                  let provider = params["payload"]?["provider"].string else { throw BotsError.invalidResponse }
            modelRoutes?[sid] = ModelRoute(model: model, provider: provider); modelRevision += 1
            return .object(["session_id": .string(sid), "operation": .string("model"), "revision": .number(Double(modelRevision))])
        case "session.resume":
            let sid = params["session_id"]?.string ?? "mail-root"
            var state = Self.snapshot(session: sid).object ?? [:]
            if let modelRoutes {
                let route = modelRoutes[sid] ?? defaultRoute
                state["info"] = .object(["model": .string(route.model), "provider": .string(route.provider)])
                state["running"] = .bool(false); state["revision"] = .number(Double(modelRevision)); state["execution_generation"] = .number(0)
            }
            return .object(state)
        case "approval.respond": return .object(["resolved": .number(1)])
        default: return .object([:])
        }
    }
    func request(_ path: String, method: String, body: JSONValue?) async throws -> JSONValue {
        let key = method + " " + path; methods.append(key)
        if let reply = next(key) { return try await resolve(reply) }
        return .array([])
    }
    private func next(_ method: String) -> Reply? {
        guard replies[method]?.isEmpty == false else { return nil }
        return replies[method]?.removeFirst()
    }
    private func resolve(_ reply: Reply) async throws -> JSONValue {
        switch reply { case .value(let value): return value; case .failure(let error): throw error; case .gate(let gate): return try await gate.wait() }
    }
    static var roster: JSONValue {
        .object(["profiles": .array(["mail", "health"].map { .object(["name": .string($0), "canonical_session": .object(["id": .string($0 + "-root")])]) })])
    }
    static func snapshot(session: String = "mail-root", messages: [JSONValue] = [], pending: Bool = false) -> JSONValue {
        var value: [String: JSONValue] = ["session_id": .string(session), "session_key": .string(session), "messages": .array(messages)]
        if pending { value["pending_approval"] = .object(["request_id": .string("request"), "command": .string("Review this action")]) }
        return .object(value)
    }
    static func clarification(batch: Bool = false, answers: [String: JSONValue] = [:]) -> JSONValue {
        var params: [String: JSONValue] = ["session_id": .string("mail-root"), "question": .string("Which day?")]
        if batch {
            params["questions"] = .array([
                .object(["qid": .string("day"), "question": .string("Which day?")]),
                .object(["qid": .string("time"), "question": .string("What time?")])
            ])
            params["answers"] = .object(answers)
        }
        return .object(["session_id": .string("mail-root"), "session_key": .string("mail-root"), "messages": .array([]), "open_requests": .array([
            .object(["id": .string("srq-clarify"), "method": .string("clarify"), "params": .object(params)])
        ])])
    }
    static func choice(multi: Bool, batch: Bool = true, choices: [String] = ["A (Recommended)", "B"]) -> JSONValue {
        var question: [String: JSONValue] = ["question": .string("Choose an area"), "choices": .array(choices.map(JSONValue.string)), "multi_select": .bool(multi)]
        var params: [String: JSONValue] = ["session_id": .string("mail-root"), "profile": .string("mail")]
        if batch {
            question["qid"] = .string("area")
            params["questions"] = .array([.object(question)])
        } else { params.merge(question) { _, new in new } }
        return .object(["session_id": .string("mail-root"), "session_key": .string("mail-root"), "messages": .array([]),
            "open_requests": .array([.object(["id": .string("srq-choice"), "method": .string("clarify"), "params": .object(params)])])])
    }
    static func credential(_ method: String = "secret", session: String = "mail-root", profile: String = "mail") -> JSONValue {
        .object(["session_id": .string(session), "session_key": .string(session), "messages": .array([]), "open_requests": .array([
            .object(["id": .string("srq-credential"), "method": .string(method), "params": .object([
                "session_id": .string(session), "profile": .string(profile), "env_var": .string("FIXTURE_TOKEN"),
                "prompt": .string("Enter the fixture token"), "command": .string("sudo fixture-command")
            ])])
        ])])
    }
}

@MainActor private final class Harness {
    let directory: URL
    let connection = FakeConnection()
    var saved: SavedCredential?
    var credentialLoads = 0
    lazy var model = AppModel(directory: directory, credentials: CredentialAccess(load: { [unowned self] _ in credentialLoads += 1; return saved }, save: { [unowned self] value, _ in saved = value }, remove: { [unowned self] _ in saved = nil }), makeTransport: { [connection] _ in connection })
    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("bots-review-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    func connect() async {
        model.profile = ServerProfile(url: "https://fixture.invalid", username: "fixture")
        if !model.hasAISharingConsent {
            do { try model.allowAISharing() }
            catch { Issue.record(error); return }
        }
        await model.connect(password: "fixture", remember: false)
    }
    func open(_ id: String = "mail") async throws {
        let bot = try #require(model.bots.first { $0.id == id })
        await model.open(bot)
    }
    func cleanup() async throws {
        await model.signOut()
        try FileManager.default.removeItem(at: directory)
    }
}

@Suite @MainActor struct AppModelReviewTests {
    private static func waitForConnectionState(_ predicate: () -> Bool) async -> Bool {
        for _ in 0..<250 {
            if predicate() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return predicate()
    }

    @Test func `saved login reconnects without reading Keychain again`() async throws {
        let h = try Harness()
        h.model.profile = ServerProfile(url: "https://fixture.invalid", username: "fixture")
        try h.model.allowAISharing()
        await h.model.connect(password: "fixture", remember: true)
        #expect(h.model.connected && h.saved != nil)
        await h.connection.emitClosed()
        #expect(await Self.waitUntil { !h.model.connected })
        #expect(await Self.waitForConnectionState { h.model.connected })
        #expect(await h.connection.count("connect") == 2)
        #expect(h.credentialLoads == 0)
        try await h.cleanup()
    }

    // HTTP signs in and reconnects the same way as HTTPS.
    @Test(arguments: [false, true], ["https://fixture.invalid", "http://fixture.invalid:9120"])
    func `relaunch reads saved login once and reconnects using only session memory`(_ activateScene: Bool, _ address: String) async throws {
        let h = try Harness()
        let store = LocalStore(directory: h.directory)
        store.content.profile = ServerProfile(url: address, username: "fixture")
        store.content.aiSharingConsent = try AISharingConsent(profile: store.content.profile)
        try store.save()
        h.saved = SavedCredential(username: "fixture", password: "fixture")
        await h.model.launch()
        #expect(h.model.connected && h.credentialLoads == 1)
        await h.connection.emitClosed()
        #expect(await Self.waitUntil { !h.model.connected })
        if activateScene { await h.model.launch() }
        #expect(await Self.waitForConnectionState { h.model.connected })
        #expect(h.credentialLoads == 1)
        #expect(await h.connection.count("connect") == 2)
        try await h.cleanup()
    }

    @Test func `opening a bot tells the bot list it is read`() async throws {
        let h = try Harness()
        let roster = JSONValue.object(["profiles": .array([.object([
            "name": .string("mail"),
            "canonical_session": .object(["id": .string("mail-root"), "last_active": .number(200)])
        ])])])
        await h.connection.queue("profiles.list", .value(roster))
        await h.connect()
        let bot = try #require(h.model.bots.first { $0.id == "mail" })
        #expect(h.model.unread(bot))
        var redraw = false
        withObservationTracking { _ = h.model.unread(bot) } onChange: { redraw = true }
        h.model.showCached(bot); h.model.conversationAppeared(bot)
        await h.model.open(bot)
        #expect(redraw && !h.model.unread(bot))
        try await h.cleanup()
    }

    @Test func `reconnecting from the bot list doesn't mark an unseen reply read`() async throws {
        let h = try Harness()
        func roster(_ active: Double) -> JSONValue { .object(["profiles": .array([.object([
            "name": .string("mail"), "canonical_session": .object(["id": .string("mail-root"), "last_active": .number(active)])])])]) }
        func mail() throws -> Bot { try #require(h.model.bots.first { $0.id == "mail" }) }
        await h.connection.queue("profiles.list", .value(roster(200)))
        await h.connect()
        h.model.showCached(try mail()); h.model.conversationAppeared(try mail())
        await h.model.open(try mail())
        #expect(!h.model.unread(try mail()))
        // Back on the bot list, a reply finishes, then the connection drops and comes back.
        h.model.conversationDisappeared(try mail())
        for _ in 0..<8 { await h.connection.queue("profiles.list", .value(roster(250))) }
        await h.connection.emit("message.complete", payload: ["text": .string("Finished while away")])
        #expect(await Self.waitUntil { h.model.unread(try! mail()) })
        await h.model.connect(password: "fixture", remember: false, automatic: true)
        #expect(h.model.connected && h.model.selected?.id == "mail")
        #expect(h.model.unread(try mail()))
        try await h.cleanup()
    }

    @Test func `a replayed reply that's already saved doesn't mark the bot unread`() async throws {
        let h = try Harness()
        func roster(_ active: Double) -> JSONValue { .object(["profiles": .array([.object([
            "name": .string("mail"), "canonical_session": .object(["id": .string("mail-root"), "last_active": .number(active)])])])]) }
        func mail() throws -> Bot { try #require(h.model.bots.first { $0.id == "mail" }) }
        await h.connection.queue("profiles.list", .value(roster(200)))
        await h.connect()
        h.model.showCached(try mail()); h.model.conversationAppeared(try mail())
        await h.model.open(try mail())
        for _ in 0..<8 { await h.connection.queue("profiles.list", .value(roster(200))) }
        let saved: JSONValue = .object(["final_assistant_row_id": .number(41)])
        await h.connection.emit("message.complete", payload: ["text": .string("Already read"), "persisted_turn": saved])
        #expect(await Self.waitUntil { h.model.messages.contains { $0.id == "41" } })
        h.model.conversationDisappeared(try mail())
        await h.connection.emit("message.complete", payload: ["text": .string("Already read"), "persisted_turn": saved])
        try await Task.sleep(for: .milliseconds(200))
        #expect(!h.model.unread(try mail()))
        await h.connection.emit("message.complete", payload: ["text": .string("New reply"),
                                                             "persisted_turn": .object(["final_assistant_row_id": .number(42)])])
        #expect(await Self.waitUntil { h.model.unread(try! mail()) })
        try await h.cleanup()
    }

    @Test func `replies that arrive while a conversation is showing count as read`() async throws {
        let h = try Harness()
        func roster(_ active: Double) -> JSONValue { .object(["profiles": .array([.object([
            "name": .string("mail"), "canonical_session": .object(["id": .string("mail-root"), "last_active": .number(active)])])])]) }
        func mail() throws -> Bot { try #require(h.model.bots.first { $0.id == "mail" }) }
        await h.connection.queue("profiles.list", .value(roster(200)))
        await h.connect()
        h.model.showCached(try mail())
        h.model.conversationAppeared(try mail())
        await h.model.open(try mail())
        await h.connection.queue("profiles.list", .value(roster(300)))
        await h.model.refresh()
        #expect(!h.model.unread(try mail()))
        // After leaving, new activity shows as unread until the person returns.
        h.model.conversationDisappeared(try mail())
        await h.connection.queue("profiles.list", .value(roster(400)))
        await h.model.refresh()
        #expect(h.model.unread(try mail()))
        h.model.conversationAppeared(try mail())
        #expect(!h.model.unread(try mail()))
        try await h.cleanup()
    }

    @Test func `a slow conversation load doesn't undo a newer read mark`() async throws {
        let h = try Harness()
        func roster(_ active: Double) -> JSONValue { .object(["profiles": .array([.object([
            "name": .string("mail"), "canonical_session": .object(["id": .string("mail-root"), "last_active": .number(active)])])])]) }
        await h.connection.queue("profiles.list", .value(roster(200)))
        await h.connect()
        let tapped = try #require(h.model.bots.first { $0.id == "mail" })
        h.model.showCached(tapped)
        h.model.conversationAppeared(tapped)
        let gate = ReplyGate(); await h.connection.queue("session.resume", .gate(gate))
        let opening = Task { await h.model.open(tapped) }
        await gate.started()
        await h.connection.queue("profiles.list", .value(roster(300)))
        await h.model.refresh()
        await gate.finish(.success(FakeConnection.snapshot())); await opening.value
        #expect(!h.model.unread(try #require(h.model.bots.first { $0.id == "mail" })))
        try await h.cleanup()
    }

    @Test func `a conversation that failed to load isn't marked read`() async throws {
        let h = try Harness()
        func roster(_ active: Double) -> JSONValue { .object(["profiles": .array([.object([
            "name": .string("mail"), "canonical_session": .object(["id": .string("mail-root"), "last_active": .number(active)])])])]) }
        func mail() throws -> Bot { try #require(h.model.bots.first { $0.id == "mail" }) }
        await h.connection.queue("profiles.list", .value(roster(200)))
        await h.connect()
        h.model.showCached(try mail())
        h.model.conversationAppeared(try mail())
        await h.connection.queue("session.resume", .failure(.disconnected))
        await h.model.open(try mail())
        #expect(h.model.conversationIssue != nil)
        await h.connection.queue("profiles.list", .value(roster(300)))
        await h.model.refresh()
        #expect(h.model.unread(try mail()))
        try await h.cleanup()
    }

    @Test func `a reply that finishes after leaving the chat shows as unread`() async throws {
        let h = try Harness()
        func roster(_ active: Double) -> JSONValue { .object(["profiles": .array([.object([
            "name": .string("mail"), "canonical_session": .object(["id": .string("mail-root"), "last_active": .number(active)])])])]) }
        func mail() throws -> Bot { try #require(h.model.bots.first { $0.id == "mail" }) }
        await h.connection.queue("profiles.list", .value(roster(200)))
        await h.connect()
        h.model.showCached(try mail()); h.model.conversationAppeared(try mail())
        await h.model.open(try mail())
        // The roster's time comes from a heartbeat taken when the turn started, and finished
        // replies don't move it. Every refresh below returns that same time.
        for _ in 0..<8 { await h.connection.queue("profiles.list", .value(roster(250))) }
        await h.model.refresh()
        // A reply that arrives while the chat is showing stays read.
        await h.connection.emit("message.complete", payload: ["text": .string("Seen here")])
        #expect(await Self.waitUntil { h.model.messages.contains { $0.text == "Seen here" } })
        #expect(!h.model.unread(try mail()))
        h.model.conversationDisappeared(try mail())
        await h.connection.emit("message.complete", payload: ["text": .string("Finished while away")])
        #expect(await Self.waitUntil { h.model.unread(try! mail()) })
        await h.model.refresh()
        #expect(h.model.unread(try mail()))
        let saved = LocalStore(directory: h.directory)
        #expect(saved.content.readThrough[saved.key("mail")] == nil)
        // Opening the chat clears it.
        h.model.showCached(try mail()); h.model.conversationAppeared(try mail())
        await h.model.open(try mail())
        #expect(!h.model.unread(try mail()))
        try await h.cleanup()
    }

    @Test func `session reconnect credentials never follow a changed account`() async throws {
        let h = try Harness()
        h.model.profile = ServerProfile(url: "https://fixture.invalid", username: "fixture")
        try h.model.allowAISharing()
        await h.model.connect(password: "fixture", remember: true)
        h.model.profile.username = "another-account"
        await h.connection.emitClosed()
        #expect(await Self.waitUntil { !h.model.connected })
        #expect(await Self.waitForConnectionState { !h.model.connectionSettingsLocked })
        #expect(!h.model.connected && h.credentialLoads == 0)
        #expect(await h.connection.count("connect") == 1)
        try await h.cleanup()
    }

    @Test func `authorized saved login stays in memory while the server is unavailable`() async throws {
        let h = try Harness()
        let store = LocalStore(directory: h.directory)
        store.content.profile = ServerProfile(url: "https://fixture.invalid", username: "fixture")
        store.content.aiSharingConsent = try AISharingConsent(profile: store.content.profile)
        try store.save()
        h.saved = SavedCredential(username: "fixture", password: "fixture")
        await h.connection.queue("profiles.list", .failure(.disconnected))
        await h.connection.queue("profiles.list", .failure(.disconnected))
        await h.model.launch()
        #expect(!h.model.connected && h.credentialLoads == 1)
        await h.model.launch()
        #expect(!h.model.connected && h.credentialLoads == 1)
        #expect(await h.connection.count("connect") == 2)
        // A manual reset must also discard the in-memory login.
        await h.model.signOut()
        h.model.profile = store.content.profile
        try h.model.allowAISharing()
        await h.model.launch()
        #expect(!h.model.connected && h.credentialLoads == 2)
        #expect(await h.connection.count("connect") == 2)
        try await h.cleanup()
    }

    @Test func `queued reconnect keeps editing explicit and can be canceled before its retry`() async throws {
        let h = try Harness(); await h.connect()
        h.saved = SavedCredential(username: "fixture", password: "fixture")
        await h.connection.emitClosed()
        #expect(await Self.waitUntil { !h.model.connected })
        #expect(!h.model.connecting && h.model.connectionSettingsLocked)
        let attempts = await h.connection.count("connect")
        await h.model.editConnection()
        #expect(!h.model.connectionSettingsLocked)
        try await Task.sleep(nanoseconds: 1_200_000_000)
        #expect(await h.connection.count("connect") == attempts)
        #expect(!h.model.connected && !h.model.connecting && h.model.hasAISharingConsent)
        try await h.cleanup()
    }

    @Test func `editing a connected account preserves its data and waits for explicit reconnect`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        h.saved = SavedCredential(username: "fixture", password: "fixture")
        let profile = h.model.profile
        let bots = h.model.bots
        h.model.draft = "Keep this draft while editing"
        let bot = try #require(h.model.selected)
        let gate = ReplyGate(); await h.connection.queue("GET /api/cron/jobs?profile=mail", .gate(gate))
        let read = Task { await h.model.loadRoutines(bot) }; await gate.started()
        let oldConnection = h.model.connectionID
        await h.model.editConnection()
        await gate.finish(.success(.array([]))); await read.value
        #expect(!h.model.connected && !h.model.connecting && h.model.connectionID != oldConnection)
        #expect(h.model.routineLoadState == .notLoaded)
        #expect(h.model.profile == profile && h.model.bots == bots && h.model.hasAISharingConsent)
        #expect(h.model.draft == "Keep this draft while editing" && h.saved?.password == "fixture")
        let stored = LocalStore(directory: h.directory)
        #expect(stored.content.drafts[stored.key("mail")] == "Keep this draft while editing")
        #expect(stored.content.profile == profile && stored.content.aiSharingConsent != nil)
        let connections = await h.connection.count("connect")
        await h.model.launch()
        await h.model.connect(password: "fixture", remember: false, automatic: true)
        #expect(await h.connection.count("connect") == connections)
        await h.model.connect(password: "fixture", remember: true)
        #expect(h.model.connected && h.model.draft == "Keep this draft while editing")
        try await h.cleanup()
    }

    @Test func `editing cancels an in flight connection and ignores its late roster`() async throws {
        let h = try Harness()
        let gate = ReplyGate(); await h.connection.queue("profiles.list", .gate(gate))
        let connecting = Task { await h.connect() }
        await gate.started(); #expect(h.model.connecting)
        await h.model.editConnection()
        h.model.profile.url = "https://replacement.invalid"
        h.model.profile.username = "replacement"
        await gate.finish(.success(FakeConnection.roster)); await connecting.value
        #expect(!h.model.connected && !h.model.connecting && !h.model.hasAISharingConsent)
        #expect(h.model.profile.url == "https://replacement.invalid" && h.model.bots.isEmpty)
        #expect(LocalStore(directory: h.directory).content.profile.url.isEmpty)
        try await h.cleanup()
    }

    @Test func `editing keeps uncertain deliveries recoverable without resending`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        await h.connection.queue("prompt.submit", .failure(.uncertain))
        h.model.draft = "Keep the uncertain delivery"; await h.model.send()
        let before = LocalStore(directory: h.directory).content.pendingSends
        #expect(!before.isEmpty)
        await h.model.editConnection()
        #expect(LocalStore(directory: h.directory).content.pendingSends == before)
        #expect(h.model.uncertainBots.contains("mail"))
        #expect(await h.connection.count("prompt.submit") == 1)
        try await h.cleanup()
    }

    private func nativeQuestion(kind: String = "clarify", generation: Int = 7) -> JSONValue {
        var fields = FakeConnection.snapshot().object ?? [:]
        fields["execution_generation"] = .number(Double(generation))
        fields["prompts"] = .array([.object(["kind": .string(kind), "prompt_id": .string("native-question"),
            "execution_generation": .number(Double(generation)), "question": .string("Which target?"),
            "command": .string("Review this action"), "choices": .array((kind == "approval" ? ["once", "deny"] : ["staging", "production"]).map(JSONValue.string)),
            "multi_select": .bool(false)])])
        return .object(fields)
    }

    @Test(arguments: ["clarify", "approval"])
    func `native decisions survive refresh and use generation fenced responses`(_ kind: String) async throws {
        let h = try Harness(); await h.connect()
        let snapshot = nativeQuestion(kind: kind)
        await h.connection.queue("session.resume", .value(snapshot)); try await h.open()
        let decision = try #require(h.model.decisions.first)
        await h.connection.queue("session.resume", .value(snapshot))
        await h.connection.queue(kind + ".respond", .value(.object(["status": .string("resolved"), "prompt_id": .string(decision.id)])))
        await h.model.decide(decision, answer: kind == "approval" ? "deny" : "staging")
        let sent = try #require(await h.connection.lastParameters(kind + ".respond"))
        #expect(sent["prompt_id"] == .string(decision.id) && sent["execution_generation"] == .integer(7))
        #expect(sent["request_id"] == nil && sent["session_id"] == .string("mail-root"))
        #expect(await h.connection.count("server.answer") == 0 && h.model.decisions.isEmpty)
        try await h.cleanup()
    }

    @Test func `existing decision journals decode without a native generation`() throws {
        let data = Data(#"{"profile":"mail","sessionID":"mail-root","requestID":"old-request"}"#.utf8)
        let record = try JSONDecoder().decode(PendingDecisionResponse.self, from: data)
        #expect(record.executionGeneration == nil && record.requestID == "old-request")
    }

    @Test func `a newer native generation invalidates a visible answer and its old journal identity`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(nativeQuestion())); try await h.open()
        let stale = try #require(h.model.decisions.first)
        await h.connection.queue("session.resume", .value(nativeQuestion(generation: 8)))
        await h.model.decide(stale, answer: "staging")
        #expect(await h.connection.count("clarify.respond") == 0)
        let fresh = try #require(h.model.decisions.first)
        #expect(fresh.executionGeneration == 8 && PendingDecisionResponse(stale) != PendingDecisionResponse(fresh))
        try await h.cleanup()
    }

    @Test func `native request and settled events reread the authoritative queue`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        await h.connection.queue("session.resume", .value(nativeQuestion()))
        await h.connection.emit("clarify.request", payload: ["prompt_id": .string("native-question"), "execution_generation": .number(7)])
        for _ in 0..<200 where h.model.decisions.isEmpty { try await Task.sleep(nanoseconds: 1_000_000) }
        #expect(h.model.decisions.first?.executionGeneration == 7)
        await h.connection.emit("clarify.settled", payload: ["prompt_id": .string("native-question"), "execution_generation": .number(7)])
        for _ in 0..<200 where !h.model.decisions.isEmpty { try await Task.sleep(nanoseconds: 1_000_000) }
        #expect(h.model.decisions.isEmpty)
        try await h.cleanup()
    }

    @Test(arguments: [false, true], [false, true])
    func `choice answers use the existing clarification channel with the exact question identity`(multi: Bool, batch: Bool) async throws {
        let h = try Harness(); await h.connect()
        let snapshot = FakeConnection.choice(multi: multi, batch: batch)
        await h.connection.queue("session.resume", .value(snapshot)); try await h.open()
        let decision = try #require(h.model.decisions.first)
        var answer = ClarificationAnswer()
        answer.toggleChoice(1, for: decision)
        if multi {
            answer.toggleChoice(0, for: decision)
            answer.toggleOther(for: decision); answer.otherText = " fixture-custom-value "
        }
        await h.connection.queue("session.resume", .value(snapshot))
        await h.model.answerChoices(decision, answer: answer, target: try #require(h.model.attachmentTarget(for: "mail")))
        let sent = try #require(await h.connection.lastParameters(batch ? "clarify.lock" : "server.answer"))
        let wire = try #require(batch ? sent["answer"]?.string : sent["result"]?["answer"].string)
        if multi { #expect(try JSONValue.decode(Data(wire.utf8)) == .array([.string("A (Recommended)"), .string("B"), .string("fixture-custom-value")])) }
        else { #expect(wire == "B") }
        if batch {
            #expect(sent["profile"] == .string("mail") && sent["question_id"] == .string("area"))
            #expect(sent["request_id"] == .string("srq-choice") && sent["session_id"] == nil)
            #expect(await h.connection.count("server.answer") == 0)
        } else { #expect(sent["id"] == .string("srq-choice")) }
        #expect(await h.connection.count("prompt.submit") == 0)
        #expect(h.model.decisions.isEmpty && h.model.messages.isEmpty)
        try await h.cleanup()
    }

    @Test func `changed choice metadata prevents a stale pick from being sent`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(FakeConnection.choice(multi: false))); try await h.open()
        let decision = try #require(h.model.decisions.first)
        var answer = ClarificationAnswer(); answer.toggleChoice(0, for: decision)
        await h.connection.queue("session.resume", .value(FakeConnection.choice(multi: false, choices: ["Different", "Options"])))
        await h.model.answerChoices(decision, answer: answer, target: try #require(h.model.attachmentTarget(for: "mail")))
        #expect(await h.connection.count("clarify.lock") == 0)
        #expect(h.model.decisions.first?.choices == ["Different", "Options"])
        #expect(LocalStore(directory: h.directory).content.pendingDecisionResponses.isEmpty)
        try await h.cleanup()
    }

    @Test func `uncertain multi choice answers keep identity only and are not replayed`() async throws {
        let h = try Harness(); await h.connect()
        let snapshot = FakeConnection.choice(multi: true)
        await h.connection.queue("session.resume", .value(snapshot)); try await h.open()
        let decision = try #require(h.model.decisions.first)
        var answer = ClarificationAnswer(); answer.toggleOther(for: decision); answer.otherText = "fixture-custom-value"
        let target = try #require(h.model.attachmentTarget(for: "mail"))
        await h.connection.queue("session.resume", .value(snapshot))
        await h.connection.queue("clarify.lock", .failure(.uncertain))
        await h.model.answerChoices(decision, answer: answer, target: target)
        #expect(h.model.uncertainDecisions.contains(decision.id))
        await h.model.answerChoices(decision, answer: answer, target: target)
        #expect(await h.connection.count("clarify.lock") == 1)
        let saved = try String(contentsOf: h.directory.appendingPathComponent("presentation.json"), encoding: .utf8)
        #expect(!saved.contains("fixture-custom-value"))
        #expect(LocalStore(directory: h.directory).content.pendingDecisionResponses == [PendingDecisionResponse(decision)])
        try await h.cleanup()
    }

    @Test(arguments: ["secret", "sudo"], [" fixture-only 'token' $value\n", ""])
    func `credential responses preserve bytes and bypass chat and clarification`(_ method: String, _ secret: String) async throws {
        let h = try Harness(); await h.connect()
        let snapshot = FakeConnection.credential(method)
        await h.connection.queue("session.resume", .value(snapshot)); try await h.open()
        h.model.draft = "An unrelated draft"; h.model.saveDraft()
        let decision = try #require(h.model.decisions.first)
        let target = try #require(h.model.attachmentTarget(for: "mail"))
        await h.connection.queue("session.resume", .value(snapshot))
        await h.model.answerCredential(decision, value: secret, target: target)
        let sent = try #require(await h.connection.lastParameters("server.answer"))
        #expect(sent == ["id": .string("srq-credential"), "result": .object(["value": .string(secret)])])
        #expect(h.model.draft == "An unrelated draft" && h.model.messages.isEmpty)
        #expect(await h.connection.count("prompt.submit") == 0)
        #expect(await h.connection.count("clarify.lock") == 0)
        #expect(await h.connection.count("clarify.respond") == 0)
        if !secret.isEmpty {
            let saved = try String(contentsOf: h.directory.appendingPathComponent("presentation.json"), encoding: .utf8)
            #expect(!saved.contains("fixture-only"))
        }
        #expect(h.model.decisions.isEmpty)
        try await h.cleanup()
    }

    @Test(arguments: ["secret", "sudo"])
    func `credential delivery failure journals identity only and survives restart without replay`(_ method: String) async throws {
        let h = try Harness(); await h.connect()
        let snapshot = FakeConnection.credential(method)
        await h.connection.queue("session.resume", .value(snapshot)); try await h.open()
        let decision = try #require(h.model.decisions.first)
        await h.connection.queue("session.resume", .value(snapshot))
        await h.connection.queue("server.answer", .failure(.rpc(500, "fixture-private-value")))
        await h.model.answerCredential(decision, value: "fixture-private-value", target: try #require(h.model.attachmentTarget(for: "mail")))
        #expect(h.model.uncertainDecisions.contains(decision.id))
        #expect(h.model.notice?.contains("fixture-private-value") == false)
        let stored = LocalStore(directory: h.directory)
        #expect(stored.content.pendingDecisionResponses == [PendingDecisionResponse(decision)])
        let bytes = try Data(contentsOf: h.directory.appendingPathComponent("presentation.json"))
        #expect(!String(decoding: bytes, as: UTF8.self).contains("fixture-private-value"))
        let restartedConnection = FakeConnection()
        let restarted = AppModel(directory: h.directory, credentials: CredentialAccess(load: { _ in nil }, save: { _, _ in }, remove: { _ in }), makeTransport: { _ in restartedConnection })
        await restarted.connect(password: "fixture", remember: false)
        await restartedConnection.queue("session.resume", .value(snapshot))
        await restarted.open(try #require(restarted.bots.first { $0.id == "mail" }))
        #expect(restarted.uncertainDecisions.contains(decision.id))
        await restarted.answerCredential(decision, value: "fixture-private-value", target: try #require(restarted.attachmentTarget(for: "mail")))
        #expect(await restartedConnection.count("server.answer") == 0)
        await restartedConnection.emitCancellation(id: decision.id)
        #expect(await Self.waitUntil { restarted.decisions.isEmpty })
        #expect(LocalStore(directory: h.directory).content.pendingDecisionResponses.isEmpty)
        await restarted.signOut(); try await h.cleanup()
    }

    @Test(arguments: ["secret", "sudo"])
    func `credential response is fenced by cancellation and conversation changes during refresh`(_ method: String) async throws {
        let h = try Harness(); await h.connect()
        let snapshot = FakeConnection.credential(method)
        await h.connection.queue("session.resume", .value(snapshot)); try await h.open()
        let decision = try #require(h.model.decisions.first)
        let target = try #require(h.model.attachmentTarget(for: "mail"))
        let gate = ReplyGate(); await h.connection.queue("session.resume", .gate(gate))
        let response = Task { await h.model.answerCredential(decision, value: "fixture-secret", target: target) }
        await gate.started()
        await h.connection.emitCancellation(id: decision.id)
        #expect(await Self.waitUntil { h.model.decisions.isEmpty })
        await gate.finish(.success(snapshot)); await response.value
        #expect(await h.connection.count("server.answer") == 0)
        await h.connection.queue("session.resume", .value(snapshot)); try await h.open()
        await h.model.answerCredential(decision, value: "fixture-secret", target: target)
        #expect(await h.connection.count("server.answer") == 0)
        let freshTarget = try #require(h.model.attachmentTarget(for: "mail"))
        let switchGate = ReplyGate(); await h.connection.queue("session.resume", .gate(switchGate))
        let switching = Task { await h.model.answerCredential(decision, value: "fixture-secret", target: freshTarget) }
        await switchGate.started(); try await h.open("health")
        await switchGate.finish(.success(snapshot)); await switching.value
        #expect(await h.connection.count("server.answer") == 0)
        try await h.cleanup()
    }

    @Test(arguments: ["secret", "sudo"])
    func `credential requests arrive live and remain recoverable for other bots`(_ method: String) async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        await h.connection.emitRequest(method, id: "health-credential", profile: "health", session: "health-root")
        await h.connection.emitRequest(method, id: "visible-credential")
        #expect(await Self.waitUntil { h.model.decisions.contains { $0.id == "visible-credential" } })
        #expect(h.model.decisions.allSatisfy { $0.profile == "mail" && $0.isSensitive })
        #expect(await h.connection.count("decline:" + method) == 0)
        await h.connection.queue("session.resume", .value(FakeConnection.credential(method, session: "health-root", profile: "health")))
        try await h.open("health")
        #expect(h.model.decisions.first?.isSensitive == true)
        #expect(h.model.decisions.first?.profile == "health")
        try await h.cleanup()
    }

    @Test(arguments: ["secret", "sudo"])
    func `credential requests received before opening identity trigger a fresh snapshot`(_ method: String) async throws {
        let h = try Harness(); await h.connect()
        let gate = ReplyGate(); await h.connection.queue("session.resume", .gate(gate))
        let opening = Task { try await h.open() }; await gate.started()
        await h.connection.emitRequest(method, id: "opening-credential")
        await h.connection.emitRequest("fixture.barrier")
        #expect(await Self.waitUntil { await h.connection.count("decline:fixture.barrier") == 1 })
        await h.connection.queue("session.resume", .value(FakeConnection.credential(method)))
        await gate.finish(.success(FakeConnection.snapshot())); try await opening.value
        #expect(h.model.decisions.first?.id == "srq-credential")
        #expect(h.model.decisions.first?.isSensitive == true)
        #expect(await h.connection.count("server.answer") == 0)
        try await h.cleanup()
    }

    @Test func `the next credential request survives a stale response snapshot without reopening`() async throws {
        let h = try Harness(); await h.connect()
        let username = FakeConnection.credential()
        await h.connection.queue("session.resume", .value(username)); try await h.open()
        let first = try #require(h.model.decisions.first)
        let target = try #require(h.model.attachmentTarget(for: "mail"))
        await h.connection.queue("session.resume", .value(username))
        let snapshot = ReplyGate()
        await h.connection.queue("session.resume", .gate(snapshot))
        let answering = Task { await h.model.answerCredential(first, value: "fixture-user", target: target) }
        await snapshot.started()
        await h.connection.emitCancellation(id: first.id)
        await h.connection.emitRequest("secret", id: "password-request")
        #expect(await Self.waitUntil { h.model.decisions.map(\.id) == ["password-request"] })
        await snapshot.finish(.success(username)); await answering.value
        #expect(h.model.decisions.map(\.id) == ["password-request"])
        #expect(h.model.attachmentTarget(for: "mail") == target)
        #expect(await h.connection.count("server.answer") == 1)
        #expect(!h.model.deciding.contains("password-request"))
        #expect(!h.model.uncertainDecisions.contains("password-request"))
        try await h.cleanup()
    }

    private func avatarRoster(revision: Int, color: String = Bot.palette[0], title: String? = "Mail") -> JSONValue {
        var metadata: [String: JSONValue] = ["color": .string(color), "personal_bots_shape": .number(0)]
        if let title { metadata["title"] = .string(title) }
        return .object(["profiles": .array([.object([
            "name": .string("mail"),
            "ui_meta_revisions": .object(["hermes-bots": .number(Double(revision))]),
            "ui_meta": .object(["hermes-bots": .object(metadata)])
        ])])])
    }

    private func avatarSaved(revision: Int) -> JSONValue {
        .object(["applied": .object(["ui_meta": .bool(true), "ui_meta_revisions": .object(["hermes-bots": .number(Double(revision))])])])
    }

    @Test(arguments: [JSONValue.array([.object(["keep": .bool(true)])]), .string("keep existing value")])
    func avatarMalformedNamespaceCannotBeSilentlyReplaced(_ namespace: JSONValue) async throws {
        let h = try Harness(); await h.connect()
        let roster = JSONValue.object(["profiles": .array([.object([
            "name": .string("mail"), "ui_meta": .object(["hermes-bots": namespace]),
            "ui_meta_revisions": .object(["hermes-bots": .number(1)])
        ])])])
        await h.connection.queue("profiles.list", .value(roster))
        await h.connection.queue("profiles.configure", .value(avatarSaved(revision: 2)))
        await #expect(throws: BotsError.invalidResponse) {
            try await h.model.saveAppearance(.presets(color: nil, shape: 3), botID: "mail", connection: h.model.connectionID)
        }
        #expect(await h.connection.count("profiles.configure") == 0)
        try await h.cleanup()
    }

    @Test func avatarPreviewDoesNotApplyLiveAccountListPreferences() async throws {
        let h = try Harness(); await h.connect()
        let live = try #require(h.model.bots.first { $0.id == "mail" })
        h.model.setLocalFlag(live, key: "hidden", value: true)
        let saved = LocalStore(directory: h.directory).content.bots
        h.model.preview()
        let sample = try #require(h.model.bots.first { $0.id == "mail" })
        #expect(!sample.isHidden)
        try await h.model.saveAppearance(.presets(color: nil, shape: 5), botID: "mail", connection: h.model.connectionID)
        #expect(h.model.bots.first { $0.id == "mail" }?.isHidden == false)
        #expect(h.model.bots.first { $0.id == "mail" }?.shape == 5)
        #expect(LocalStore(directory: h.directory).content.bots == saved)
        #expect(await h.connection.count("profiles.configure") == 0)
        try await h.cleanup()
    }

    @Test(arguments: [false, true], [false, true])
    func avatarAcknowledgementPreservesRefreshedActivityAndNewerMetadata(newerMetadata: Bool, displayNameChanged: Bool) async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        let gate = ReplyGate(), connection = h.model.connectionID
        await h.connection.queue("profiles.list", .value(avatarRoster(revision: 1, title: displayNameChanged ? nil : "Mail")))
        await h.connection.queue("profiles.configure", .gate(gate))
        let save = Task { try await h.model.saveAppearance(.presets(color: nil, shape: 3), botID: "mail", connection: connection) }
        await gate.started()
        var metadata: [String: JSONValue] = [
            "color": .string(newerMetadata ? Bot.palette[4] : Bot.palette[0]),
            "personal_bots_shape": .number(newerMetadata ? 4 : 3)
        ]
        if !displayNameChanged { metadata["title"] = .string(newerMetadata ? "Renamed elsewhere" : "Mail") }
        let latest = JSONValue.object(["profiles": .array([.object([
            "name": .string("mail"), "description": .string("Updated description"),
            "display_name": .string("Updated display name"),
            "canonical_session": .object(["id": .string("new-root"), "resolved_id": .string("new-tip"),
                                           "last_active": .number(200), "preview": .string("Latest reply")]),
            "ui_meta_revisions": .object(["hermes-bots": .number(newerMetadata ? 3 : 2)]),
            "ui_meta": .object(["hermes-bots": .object(metadata)])
        ])])])
        await h.connection.queue("profiles.list", .value(latest))
        await h.model.refresh()
        let refreshed = try #require(h.model.selected)
        await gate.finish(.success(avatarSaved(revision: 2)))
        try await save.value
        #expect(h.model.selected == refreshed)
        #expect(h.model.bots.first { $0.id == "mail" } == refreshed)
        #expect(LocalStore(directory: h.directory).content.bots.first { $0.id == "mail" } == refreshed)
        try await h.cleanup()
    }

    @Test func avatarConflictRereadsAndPreservesOtherDeviceChangesAndLocalFlags() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        let bot = try #require(h.model.selected)
        h.model.setLocalFlag(bot, key: "hidden", value: true)
        await h.connection.queue("profiles.list", .value(avatarRoster(revision: 1)))
        await h.connection.queue("profiles.list", .value(avatarRoster(revision: 2, color: Bot.palette[4], title: "Renamed elsewhere")))
        await h.connection.queue("profiles.configure", .value(.object(["applied": .object([
            "ui_meta": .bool(false), "ui_meta_conflicts": .object(["hermes-bots": .object(["expected": .number(1), "actual": .number(2)])])
        ])])))
        await h.connection.queue("profiles.configure", .value(avatarSaved(revision: 3)))
        try await h.model.saveAppearance(.presets(color: nil, shape: 3), botID: "mail", connection: h.model.connectionID)
        #expect(h.model.selected?.shape == 3)
        #expect(h.model.selected?.color == Bot.palette[4])
        #expect(h.model.selected?.name == "Renamed elsewhere")
        #expect(h.model.selected?.isHidden == true)
        let params = try #require(await h.connection.lastParameters("profiles.configure"))
        #expect(params["ui_meta"]?["hermes-bots"]["hidden"] == .null)
        #expect(params["ui_meta_expected_revisions"] == .object(["hermes-bots": .integer(2)]))
        let stored = LocalStore(directory: h.directory)
        #expect(stored.content.bots.first { $0.id == "mail" }?.shape == 3)
        try await h.cleanup()
    }

    @Test func avatarSaveNeverReplaysAnUnacknowledgedWriteOrChangesTheCache() async throws {
        let h = try Harness(); await h.connect()
        let before = h.model.bots
        await h.connection.queue("profiles.list", .value(avatarRoster(revision: 1)))
        await h.connection.queue("profiles.configure", .failure(.disconnected))
        await #expect(throws: BotAppearanceError.unconfirmed) {
            try await h.model.saveAppearance(.presets(color: nil, shape: 3), botID: "mail", connection: h.model.connectionID)
        }
        #expect(await h.connection.count("profiles.configure") == 1)
        #expect(h.model.bots == before)
        try await h.cleanup()
    }

    @Test func signingOutDuringAvatarReadPreventsTheWrite() async throws {
        let h = try Harness(); await h.connect()
        let gate = ReplyGate(), connection = h.model.connectionID
        await h.connection.queue("profiles.list", .gate(gate))
        let save = Task { try await h.model.saveAppearance(.presets(color: nil, shape: 3), botID: "mail", connection: connection) }
        await gate.started()
        await h.model.signOut()
        await gate.finish(.success(avatarRoster(revision: 1)))
        await #expect(throws: BotsError.disconnected) { try await save.value }
        #expect(await h.connection.count("profiles.configure") == 0)
        #expect(h.model.bots.isEmpty)
        try await h.cleanup()
    }

    @Test func signingOutDuringAvatarWriteCannotRestoreTheOldAccountCache() async throws {
        let h = try Harness(); await h.connect()
        let gate = ReplyGate(), connection = h.model.connectionID
        await h.connection.queue("profiles.list", .value(avatarRoster(revision: 1)))
        await h.connection.queue("profiles.configure", .gate(gate))
        let save = Task { try await h.model.saveAppearance(.presets(color: nil, shape: 3), botID: "mail", connection: connection) }
        await gate.started()
        await h.model.signOut()
        await gate.finish(.success(avatarSaved(revision: 2)))
        await #expect(throws: BotsError.disconnected) { try await save.value }
        #expect(h.model.bots.isEmpty)
        #expect(LocalStore(directory: h.directory).content.bots.isEmpty)
        try await h.cleanup()
    }

    @Test(arguments: ["", " \n\t"])
    func `attachment only delivery recovery has a readable preview`(draft: String) {
        let submission = PendingSubmission(text: "@file:/fixture/attachments/photo.png", previousMessageIDs: [],
                                           draft: draft, attachmentIDs: [UUID()])
        let receipt = UnconfirmedSend(botID: "mail", connection: UUID(), selection: UUID(), revision: UUID(), submission: submission)
        #expect(receipt.previewText == "Message with attachments")
    }

    @Test func `delivery previews preserve typed text and legacy journal content`() {
        let draft = "  Inspect this photo.\n"
        let typed = PendingSubmission(text: "Inspect this photo.\n@file:/fixture/attachments/photo.png", previousMessageIDs: [],
                                      draft: draft, attachmentIDs: [UUID()])
        let legacy = PendingSubmission(text: "Earlier message", previousMessageIDs: [])
        for submission in [typed, legacy] {
            let receipt = UnconfirmedSend(botID: "mail", connection: UUID(), selection: UUID(), revision: UUID(), submission: submission)
            #expect(receipt.previewText == (submission.draft ?? submission.text))
        }
    }

    @Test(arguments: [false, true])
    func `restart restores saved drafts and recovers text from a journal without a draft`(journalOnly: Bool) async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        h.model.draft = "Saved before restart"; h.model.saveDraft()
        if journalOnly {
            await h.connection.queue("prompt.submit", .failure(.uncertain)); await h.model.send()
            let store = LocalStore(directory: h.directory)
            store.content.drafts.removeValue(forKey: store.key("mail")); try store.save()
        }
        let transport = FakeConnection()
        let restarted = AppModel(directory: h.directory, credentials: CredentialAccess(load: { _ in nil }, save: { _, _ in }, remove: { _ in }), makeTransport: { _ in transport })
        await restarted.connect(password: "fixture", remember: false)
        await restarted.open(try #require(restarted.bots.first { $0.id == "mail" }))
        #expect(restarted.draft == "Saved before restart")
        #expect(restarted.conversationReady)
        #expect((restarted.unconfirmedSend != nil) == journalOnly)
        restarted.draft = "Newer edit"
        if let receipt = restarted.unconfirmedSend { restarted.allowNewMessages(after: receipt) }
        #expect(restarted.draft == "Newer edit")
        if journalOnly { #expect(LocalStore(directory: h.directory).content.drafts.values.contains("Newer edit")) }
        #expect(LocalStore(directory: h.directory).content.pendingSends.isEmpty)
        #expect(await transport.count("prompt.submit") == 0)
        await restarted.send()
        #expect(await transport.lastParameters("prompt.submit")?["text"] == .string("Newer edit"))
        await restarted.signOut(); try await h.cleanup()
    }

    @Test func `delivery recovery fences a late snapshot and stale confirmations`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        h.model.draft = "Earlier prompt"
        await h.connection.queue("prompt.submit", .failure(.uncertain)); await h.model.send()
        let receipt = try #require(h.model.unconfirmedSend)
        let gate = ReplyGate(); await h.connection.queue("session.resume", .gate(gate))
        let oldRead = Task { await h.model.reconcile() }; await gate.started()
        h.model.draft = "Newer edit"; h.model.saveDraft()
        h.model.allowNewMessages(after: receipt)
        #expect(h.model.unconfirmedSend == nil)
        #expect(h.model.draft == "Newer edit")
        #expect(await h.connection.count("prompt.submit") == 1)
        await h.connection.queue("prompt.submit", .failure(.uncertain)); await h.model.send()
        let newer = try #require(h.model.unconfirmedSend)
        h.model.allowNewMessages(after: receipt)
        #expect(h.model.unconfirmedSend == newer)
        await gate.finish(.success(FakeConnection.snapshot(messages: [
            .object(["id": .string("late-row"), "role": .string("user"), "text": .string("Newer edit")])
        ])))
        #expect(await oldRead.value == false)
        #expect(h.model.unconfirmedSend == newer)
        #expect(h.model.draft == "Newer edit")
        try await h.open("health")
        h.model.allowNewMessages(after: newer)
        #expect(LocalStore(directory: h.directory).content.pendingSends.count == 1)
        try await h.open()
        h.model.allowNewMessages(after: newer)
        #expect(h.model.unconfirmedSend != nil)
        try await h.cleanup()
    }

    @Test func `failed recovery persistence keeps the journal and sending block`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        h.model.draft = "Keep this prompt"
        await h.connection.queue("prompt.submit", .failure(.uncertain)); await h.model.send()
        let receipt = try #require(h.model.unconfirmedSend)
        let backup = h.directory.appendingPathExtension("backup")
        try FileManager.default.moveItem(at: h.directory, to: backup)
        try Data().write(to: h.directory)
        h.model.allowNewMessages(after: receipt)
        #expect(h.model.unconfirmedSend == receipt)
        #expect(h.model.notice?.contains("Could not save delivery recovery") == true)
        #expect(h.model.draft == "Keep this prompt")
        await h.model.send()
        #expect(await h.connection.count("prompt.submit") == 1)
        try FileManager.default.removeItem(at: h.directory)
        try FileManager.default.moveItem(at: backup, to: h.directory)
        #expect(LocalStore(directory: h.directory).content.pendingSends.count == 1)
        try await h.cleanup()
    }

    @Test func `a released confirmation cannot release an identical later submission`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        h.model.draft = "Same text"
        await h.connection.queue("prompt.submit", .failure(.uncertain)); await h.model.send()
        let first = try #require(h.model.unconfirmedSend)
        h.model.allowNewMessages(after: first)
        #expect(await h.model.reconcile())
        await h.connection.queue("prompt.submit", .failure(.uncertain)); await h.model.send()
        let second = try #require(h.model.unconfirmedSend)
        #expect(first.submission.text == second.submission.text)
        #expect(first.submission.submissionID != second.submission.submissionID)
        #expect(first != second)
        h.model.allowNewMessages(after: first)
        #expect(h.model.unconfirmedSend == second)
        try await h.cleanup()
    }

    @Test func `sample conversations cannot release a real delivery journal`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        h.model.draft = "Real pending message"
        await h.connection.queue("prompt.submit", .failure(.uncertain)); await h.model.send()
        let receipt = try #require(h.model.unconfirmedSend)
        h.model.preview()
        h.model.showCached(try #require(h.model.bots.first { $0.id == "mail" }))
        #expect(h.model.unconfirmedSend == nil)
        h.model.allowNewMessages(after: receipt)
        #expect(LocalStore(directory: h.directory).content.pendingSends.count == 1)
        try await h.cleanup()
    }

    @Test func `returning to a bot does not let its old routine read overwrite the new list`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        let bot = try #require(h.model.selected)
        let gate = ReplyGate(); await h.connection.queue("GET /api/cron/jobs?profile=mail", .gate(gate))
        let old = Task { await h.model.loadRoutines(bot) }; await gate.started()
        try await h.open("health"); try await h.open()
        await h.connection.queue("GET /api/cron/jobs?profile=mail", .value(.array([.object(["id": .string("fresh")])])))
        await h.model.loadRoutines(bot)
        await gate.finish(.success(.array([.object(["id": .string("old")])]))); await old.value
        #expect(h.model.routines.map(\.id) == ["fresh"])
        #expect(h.model.routineLoadState == .loaded)
        try await h.cleanup()
    }

    @Test func `chat recovery preserves the selected bots loaded routines`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .failure(.disconnected)); try await h.open()
        let bot = try #require(h.model.selected)
        let response: JSONValue = .array([.object(["id": .string("weekly"), "name": .string("Review")])])
        await h.connection.queue("GET /api/cron/jobs?profile=mail", .value(response))
        await h.model.loadRoutines(bot)
        let routines = h.model.routines
        #expect(h.model.routineLoadState == .loaded)
        await h.model.refreshConversation(createIfMissing: false)
        #expect(h.model.conversationReady)
        #expect(h.model.routines == routines)
        #expect(h.model.routineLoadState == .loaded)
        try await h.cleanup()
    }

    @Test func `chat recovery does not invalidate a routine read for the same bot`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .failure(.disconnected)); try await h.open()
        let bot = try #require(h.model.selected)
        let gate = ReplyGate(); await h.connection.queue("GET /api/cron/jobs?profile=mail", .gate(gate))
        let read = Task { await h.model.loadRoutines(bot) }; await gate.started()
        await h.model.refreshConversation(createIfMissing: false)
        #expect(h.model.routineLoadState == .loading)
        await gate.finish(.success(.array([.object(["id": .string("weekly")])]))); await read.value
        #expect(h.model.routines.map(\.id) == ["weekly"])
        #expect(h.model.routineLoadState == .loaded)
        try await h.cleanup()
    }

    @Test func `routine reads distinguish loading failure and an empty result without modal notices`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        let bot = try #require(h.model.selected)
        #expect(h.model.routineLoadState == .notLoaded)
        let gate = ReplyGate(); await h.connection.queue("GET /api/cron/jobs?profile=mail", .gate(gate))
        let read = Task { await h.model.loadRoutines(bot) }; await gate.started()
        #expect(h.model.routineLoadState == .loading)
        await gate.finish(.failure(.http(503))); await read.value
        guard case .failed = h.model.routineLoadState else { Issue.record("Expected inline routine failure"); try await h.cleanup(); return }
        #expect(h.model.notice == nil)
        await h.model.loadRoutines(bot)
        #expect(h.model.routineLoadState == .loaded)
        #expect(h.model.routines.isEmpty)
        try await h.cleanup()
    }

    @Test func `cancelled routine refreshes preserve the last list without stale loading or alerts`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        let bot = try #require(h.model.selected)
        let routines = try Routine.decode(.array([.object(["id": .string("saved-job")])]))
        h.model.routines = routines
        let gate = ReplyGate(); await h.connection.queue("GET /api/cron/jobs?profile=mail", .gate(gate))
        let read = Task { await h.model.loadRoutines(bot) }; await gate.started()
        #expect(h.model.routines == routines)
        read.cancel()
        await gate.finish(.success(.array([]))); await read.value
        #expect(h.model.routines == routines)
        #expect(h.model.routineLoadState == .notLoaded)
        #expect(h.model.notice == nil)
        try await h.cleanup()
    }

    @Test func `cached tool results stay hidden when opening a bot offline`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        let store = LocalStore(directory: h.directory)
        store.content.transcripts[store.key("mail")] = [
            ChatMessage(id: "tool", role: "tool", text: #"{"bytes_written":749,"verified":true}"#),
            ChatMessage(id: "reply", role: "assistant", text: "Lunch saved.")
        ]
        try store.save()
        let offline = AppModel(directory: h.directory)
        let bot = try #require(offline.bots.first { $0.id == "mail" })
        await offline.open(bot)
        #expect(offline.messages.map(\.id) == ["reply"])
        try await h.cleanup()
    }

    @Test func `tool role message events cannot replace a streamed bot reply`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        await h.connection.emit("message.delta", payload: ["text": .string("Saved")])
        #expect(await Self.waitUntil { h.model.messages.last?.text == "Saved" })
        await h.connection.emit("message.start", payload: ["role": .string("tool")])
        await h.connection.emit("message.delta", payload: ["role": .string("tool"), "text": .string("internal arguments")])
        await h.connection.emit("message.complete", payload: ["role": .string("tool"), "content": .string("internal result")])
        await h.connection.emit("message.delta", payload: ["text": .string(" lunch.")])
        await h.connection.emitRequest("preview.open")
        #expect(await Self.waitUntil { h.model.messages.last?.text == "Saved lunch." })
        #expect(h.model.messages.count == 1)
        #expect(await h.connection.count("session.resume") == 1)
        try await h.cleanup()
    }

    @Test(arguments: [false, true])
    func `scheduler handoffs stay hidden after history refresh and reopening offline`(paged: Bool) async throws {
        let h = try Harness(); await h.connect()
        let reminder = "Sam, a reminder to water the plants this evening, if you haven’t already."
        let raw = "[Cronjob \"evening-plants\" output — scheduled job, not the user. Review it, act on anything that needs action, and summarize for the chat.]\n\n" + reminder
        let rows: JSONValue = .array([
            .object(["id": .number(7843), "role": .string("user"), "content": .string(raw), "display_kind": .string("internal_notification")]),
            .object(["id": .number(7844), "role": .string("assistant"), "content": .string(reminder + " 🌙")])
        ])
        var state = FakeConnection.snapshot().object!
        if paged {
            state["messages_omitted"] = .bool(true)
            let page: JSONValue = .object(["profile": .string("mail"), "messages": rows,
                "pagination": .object(["limit": .number(100), "offset": .number(0)])])
            for _ in 0..<2 { await h.connection.queue(historyPath(), .value(page)) }
        } else { state["messages"] = rows }
        for _ in 0..<2 { await h.connection.queue("session.resume", .value(.object(state))) }
        try await h.open()
        #expect(h.model.messages.compactMap { $0.displayMessage() }.map(\.text) == [reminder + " 🌙"])
        #expect(await h.model.reconcile())
        #expect(h.model.messages.compactMap { $0.displayMessage() }.map(\.text) == [reminder + " 🌙"])
        let store = LocalStore(directory: h.directory)
        #expect(store.content.transcripts[store.key("mail")]?.first?.displayKind == "internal_notification")
        let offline = AppModel(directory: h.directory)
        let bot = try #require(offline.bots.first { $0.id == "mail" })
        await offline.open(bot)
        #expect(offline.messages.compactMap { $0.displayMessage() }.map(\.text) == [reminder + " 🌙"])
        try await h.cleanup()
    }

    @Test func `inflight and queued internal inputs do not hide the actual streamed reply`() async throws {
        let h = try Harness(); await h.connect()
        var state = FakeConnection.snapshot().object!
        state["running"] = .bool(true)
        state["inflight"] = .object(["user": .string("A checkpoint completed."), "display_kind": .string("internal_notification"), "assistant": .string("Water the plants this evening. 🌙")])
        state["queued"] = .object(["user": .string("Another checkpoint completed."), "display_kind": .string("internal_notification")])
        await h.connection.queue("session.resume", .value(.object(state)))
        try await h.open()
        #expect(h.model.messages.compactMap { $0.displayMessage(streaming: $0.id == h.model.streamMessageID) }.map(\.text) == ["Water the plants this evening. 🌙"])
        try await h.cleanup()
    }

    @Test(arguments: [false, true])
    func `hidden notifications cannot deduplicate a current human input or an identical bot reply`(internalInput: Bool) async throws {
        let h = try Harness(); await h.connect()
        let text = "Water the plants this evening."
        var state = FakeConnection.snapshot(messages: [.object([
            "id": .number(101), "role": .string("user"), "content": .string(text), "display_kind": .string("internal_notification")
        ])]).object!
        state["running"] = .bool(true)
        var inflight: [String: JSONValue] = ["user": .string(text), "assistant": .string(text)]
        if internalInput { inflight["display_kind"] = .string("internal_notification") }
        state["inflight"] = .object(inflight)
        await h.connection.queue("session.resume", .value(.object(state)))
        try await h.open()
        let visible = h.model.messages.compactMap { $0.displayMessage() }
        #expect(visible.map(\.role) == (internalInput ? ["assistant"] : ["user", "assistant"]))
        #expect(visible.map(\.text) == (internalInput ? [text] : [text, text]))
        try await h.cleanup()
    }

    @Test func `internal stream typing is retained until completion and resets for the actual reply`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        await h.connection.emit("message.start", payload: ["role": .string("user"), "display_kind": .string("internal_notification")])
        await h.connection.emit("message.delta", payload: ["role": .string("user"), "text": .string("A checkpoint completed.")])
        #expect(await Self.waitUntil { h.model.messages.last?.text == "A checkpoint completed." })
        #expect(h.model.messages.last?.displayKind == "internal_notification")
        #expect(h.model.messages.compactMap { $0.displayMessage() }.isEmpty)
        let gate = ReplyGate(); await h.connection.queue("session.resume", .gate(gate))
        await h.connection.emit("message.complete", payload: ["role": .string("user"), "text": .string("A checkpoint completed.")])
        await gate.started()
        #expect(h.model.messages.last?.displayKind == "internal_notification")
        #expect(h.model.messages.compactMap { $0.displayMessage() }.isEmpty)
        await h.connection.emit("message.start")
        await h.connection.emit("message.delta", payload: ["text": .string("Water the plants this evening. 🌙")])
        #expect(await Self.waitUntil { h.model.messages.last?.text == "Water the plants this evening. 🌙" })
        #expect(h.model.messages.compactMap { $0.displayMessage() }.map(\.text) == ["Water the plants this evening. 🌙"])
        await gate.finish(.success(FakeConnection.snapshot()))
        try await h.cleanup()
    }

    @Test func `an older completion cannot borrow or clear a newer internal stream marker`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        await h.connection.emit("message.start", payload: ["display_kind": .string("internal_notification")], admissionID: "new-input")
        let gate = ReplyGate(); await h.connection.queue("session.resume", .gate(gate))
        await h.connection.emit("message.complete", payload: ["text": .string("Earlier reply"),
            "persisted_turn": .object(["final_assistant_row_id": .number(12)])], admissionID: "old-reply")
        await gate.started()
        #expect(h.model.messages.compactMap { $0.displayMessage() }.map(\.text) == ["Earlier reply"])
        await h.connection.emit("message.delta", payload: ["text": .string("A checkpoint completed.")], admissionID: "new-input")
        #expect(await Self.waitUntil { h.model.messages.last?.text == "A checkpoint completed." })
        #expect(h.model.messages.last?.displayKind == "internal_notification")
        #expect(h.model.messages.compactMap { $0.displayMessage() }.map(\.text) == ["Earlier reply"])
        await gate.finish(.success(FakeConnection.snapshot()))
        try await h.cleanup()
    }

    @Test func `chat recovery stays requested while its own retry is loading`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .failure(.disconnected))
        try await h.open()
        #expect(h.model.conversationRecoveryNeeded)
        h.model.draft = "Keep this draft"
        let gate = ReplyGate(); await h.connection.queue("session.resume", .gate(gate))
        let retry = Task { await h.model.refreshConversation(createIfMissing: false) }
        await gate.started()
        #expect(h.model.loadingChat)
        // SwiftUI keys the recovery task by this value. A false transition
        // here cancels the very request that could restore the conversation.
        #expect(h.model.conversationRecoveryNeeded)
        h.model.draft = "Edited during recovery"
        await gate.finish(.success(FakeConnection.snapshot())); await retry.value
        #expect(h.model.conversationReady)
        #expect(!h.model.conversationRecoveryNeeded)
        #expect(h.model.draft == "Edited during recovery")
        #expect(await h.connection.count("session.create") == 0)
        #expect(await h.connection.count("prompt.submit") == 0)
        try await h.cleanup()
    }

    @Test func `disconnect keeps cached chats and navigation usable without an alert`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(messages: [
            .object(["id": .string("cached"), "role": .string("assistant"), "text": .string("Saved reply")])
        ])))
        try await h.open()
        h.model.draft = "Unsent draft"; h.model.saveDraft()
        await h.connection.emitClosed()
        #expect(await Self.waitUntil { !h.model.connected })
        #expect(h.model.notice == nil)
        #expect(h.model.messages.last?.text == "Saved reply")
        #expect(h.model.draft == "Unsent draft")
        #expect(h.model.connectionStatus == "Offline · saved chats available")
        try await h.open("health")
        #expect(h.model.selected?.id == "health")
        #expect(h.model.notice == nil)
        #expect(await h.connection.count("session.resume") == 1)
        try await h.open()
        #expect(h.model.draft == "Unsent draft")
        try await h.cleanup()
    }

    @Test func `automatic and manual connection failures stay out of the root alert`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        h.model.draft = "Keep this"
        await h.connection.queue("profiles.list", .failure(.disconnected))
        await h.model.connect(password: "fixture", remember: false, automatic: true)
        #expect(h.model.notice == nil)
        #expect(h.model.connectionIssue != nil)
        #expect(h.model.bots.count == 2)
        #expect(h.model.draft == "Keep this")
        await h.connection.queue("profiles.list", .failure(.disconnected))
        await h.model.connect(password: "fixture", remember: false)
        #expect(h.model.notice == nil)
        #expect(h.model.connectionIssue == BotsError.disconnected.localizedDescription)
        try await h.cleanup()
    }

    @Test func `retrying a failed connection clears its error before waiting for the server`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("profiles.list", .failure(.authentication))
        await h.model.connect(password: "fixture", remember: false)
        #expect(!h.model.connected && !h.model.connecting)
        #expect(h.model.connectionIssue == BotsError.authentication.localizedDescription)
        #expect(h.model.notice == nil)
        let gate = ReplyGate(); await h.connection.queue("profiles.list", .gate(gate))
        let retry = Task { await h.model.connect(password: "fixture", remember: false) }
        await gate.started()
        #expect(h.model.connecting && h.model.connectionIssue == nil)
        await gate.finish(.success(FakeConnection.roster)); await retry.value
        #expect(h.model.connected && !h.model.connecting)
        #expect(h.model.connectionIssue == nil && h.model.notice == nil)
        try await h.cleanup()
    }

    @Test func `roster and conversation refresh failures never present modal notices`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        h.model.draft = "Keep editing"
        await h.connection.queue("profiles.list", .failure(.disconnected))
        await h.model.refresh()
        #expect(h.model.notice == nil && h.model.connectionIssue != nil)
        #expect(h.model.bots.count == 2)
        await h.connection.queue("session.resume", .failure(.disconnected))
        #expect(await h.model.reconcile() == false)
        #expect(h.model.notice == nil && h.model.conversationIssue != nil)
        #expect(h.model.draft == "Keep editing")
        h.model.notice = "Keep this local save warning"
        await h.model.refresh(); await h.model.refreshConversation(createIfMissing: false)
        #expect(h.model.connectionIssue == nil && h.model.conversationIssue == nil)
        #expect(h.model.notice == "Keep this local save warning")
        #expect(h.model.conversationReady)
        try await h.cleanup()
    }

    @Test func `a bot selected during reconnect owns the restored conversation`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        let gate = ReplyGate(); await h.connection.queue("profiles.list", .gate(gate))
        let reconnect = Task { await h.model.connect(password: "fixture", remember: false, automatic: true) }
        await gate.started()
        try await h.open("health")
        #expect(h.model.notice == nil && h.model.selected?.id == "health")
        await gate.finish(.success(FakeConnection.roster)); await reconnect.value
        #expect(h.model.selected?.id == "health" && h.model.conversationReady)
        #expect(await h.connection.lastParameters("session.resume")?["session_id"] == .string("health-root"))
        try await h.cleanup()
    }

    @Test func `failed chat opens disable composition until an explicit refresh succeeds`() async throws {
        let h = try Harness(); await h.connect()
        #expect(!h.model.conversationReady)
        await h.connection.queue("session.resume", .failure(.rpc(4007, "")))
        try await h.open()
        #expect(h.model.connected && !h.model.loadingChat)
        #expect(!h.model.conversationReady)
        h.model.draft = "Keep my unsent message"; h.model.saveDraft()
        await h.model.send()
        #expect(await h.connection.count("prompt.submit") == 0)
        #expect(h.model.attachmentTarget(for: "mail") == nil)
        await h.model.refreshConversation()
        #expect(h.model.conversationReady)
        #expect(h.model.notice == nil)
        #expect(h.model.draft == "Keep my unsent message")
        #expect(await h.connection.count("session.resume") == 2)
        #expect(await h.connection.count("session.create") == 0)
        try await h.cleanup()
        #expect(!h.model.conversationReady)
    }

    @Test func `switching bots clears readiness before the next chat finishes loading`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        #expect(h.model.conversationReady)
        let gate = ReplyGate(); await h.connection.queue("session.resume", .gate(gate))
        let opening = Task { try await h.open("health") }; await gate.started()
        #expect(!h.model.conversationReady)
        await gate.finish(.success(FakeConnection.snapshot(session: "health-root")))
        try await opening.value
        #expect(h.model.conversationReady)
        try await h.cleanup()
    }

    @Test func `returning to an active bot restores thinking before Hermes responds`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        h.model.draft = "A long task"; await h.model.send()
        #expect(h.model.working)
        try await h.open("health"); #expect(!h.model.working)
        let gate = ReplyGate(); await h.connection.queue("session.resume", .gate(gate))
        let returning = Task { try await h.open() }; await gate.started()
        #expect(h.model.working && h.model.loadingChat && !h.model.conversationReady)
        #expect(h.model.messages.last?.text == "A long task")
        var snapshot = FakeConnection.snapshot().object!
        snapshot["running"] = .bool(true)
        await gate.finish(.success(.object(snapshot))); try await returning.value
        #expect(h.model.working && h.model.conversationReady)
        try await h.cleanup()
    }

    @Test func `an offscreen completion clears thinking without changing the current bot`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        h.model.draft = "A long task"; await h.model.send(); try await h.open("health")
        await h.connection.emit("session.idle")
        let reads = await h.connection.count("profiles.list")
        await h.connection.emit("sessions.changed")
        #expect(await Self.waitUntil { await h.connection.count("profiles.list") > reads })
        #expect(h.model.selected?.id == "health" && !h.model.working)
        let gate = ReplyGate(); await h.connection.queue("session.resume", .gate(gate))
        let returning = Task { try await h.open() }; await gate.started()
        #expect(!h.model.working)
        await gate.finish(.success(FakeConnection.snapshot())); try await returning.value
        try await h.cleanup()
    }

    @Test func `an acknowledgement received offscreen restores thinking on return`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        h.model.draft = "A long task"
        let ack = ReplyGate(); await h.connection.queue("prompt.submit", .gate(ack))
        let send = Task { await h.model.send() }; await ack.started()
        try await h.open("health")
        await ack.finish(.success(.object([:]))); await send.value
        #expect(!h.model.working)
        let gate = ReplyGate(); await h.connection.queue("session.resume", .gate(gate))
        let returning = Task { try await h.open() }; await gate.started()
        #expect(h.model.working)
        await gate.finish(.success(FakeConnection.snapshot())); try await returning.value
        #expect(!h.model.working)
        try await h.cleanup()
    }

    @Test func `an offscreen idle event fences a late send acknowledgement`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        h.model.draft = "A short task"
        let ack = ReplyGate(); await h.connection.queue("prompt.submit", .gate(ack))
        let send = Task { await h.model.send() }; await ack.started()
        try await h.open("health")
        await h.connection.emit("session.idle")
        let reads = await h.connection.count("profiles.list")
        await h.connection.emit("sessions.changed")
        #expect(await Self.waitUntil { await h.connection.count("profiles.list") > reads })
        await ack.finish(.success(.object([:]))); await send.value
        let bot = try #require(h.model.bots.first { $0.id == "mail" })
        h.model.showCached(bot)
        #expect(!h.model.working)
        try await h.cleanup()
    }

    @Test func `a completion during return is not replaced by an older busy snapshot`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        h.model.draft = "A long task"; await h.model.send(); try await h.open("health")
        let gate = ReplyGate(); await h.connection.queue("session.resume", .gate(gate))
        let returning = Task { try await h.open() }; await gate.started()
        #expect(h.model.working)
        await h.connection.emit("session.idle")
        #expect(await Self.waitUntil { !h.model.working })
        var stale = FakeConnection.snapshot().object!
        stale["running"] = .bool(true)
        await gate.finish(.success(.object(stale))); try await returning.value
        #expect(!h.model.working)
        try await h.cleanup()
    }

    @Test func `the bot list shows which opened bots are working`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        let mail = try #require(h.model.bots.first { $0.id == "mail" })
        let health = try #require(h.model.bots.first { $0.id == "health" })
        #expect(!h.model.isWorking(mail) && !h.model.isWorking(health))
        // Mail starts replying, then the person opens another bot.
        await h.connection.emit("session.busy", payload: ["busy": .bool(true)])
        #expect(await Self.waitUntil { h.model.isWorking(mail) })
        try await h.open("health")
        #expect(h.model.isWorking(mail) && !h.model.isWorking(health))
        var redraw = false
        withObservationTracking { _ = h.model.isWorking(mail) } onChange: { redraw = true }
        await h.connection.emit("session.idle")
        #expect(await Self.waitUntil { !h.model.isWorking(mail) })
        #expect(redraw)
        try await h.cleanup()
    }

    @Test func `background activity remains scoped to its bot and runtime`() async throws {
        let h = try Harness(); await h.connect(); try await h.open(); try await h.open("health")
        await h.connection.emit("session.busy", payload: ["busy": .bool(true)])
        let reads = await h.connection.count("profiles.list")
        await h.connection.emit("sessions.changed")
        #expect(await Self.waitUntil { await h.connection.count("profiles.list") > reads })
        #expect(!h.model.working)
        let bot = try #require(h.model.bots.first { $0.id == "mail" })
        h.model.showCached(bot); #expect(h.model.working)
        await h.connection.emit("session.idle", profile: "health")
        await h.connection.emit("session.idle", session: "old-mail-runtime")
        let updatedReads = await h.connection.count("profiles.list")
        await h.connection.emit("sessions.changed")
        #expect(await Self.waitUntil { await h.connection.count("profiles.list") > updatedReads })
        #expect(h.model.working)
        await h.connection.emit("session.idle")
        #expect(await Self.waitUntil { !h.model.working })
        try await h.cleanup()
    }

    @Test func `a reply completed during reopening is recovered without another bot switch`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        h.model.draft = "A long task"; await h.model.send(); try await h.open("health")
        let gate = ReplyGate(); await h.connection.queue("session.resume", .gate(gate))
        let returning = Task { try await h.open() }; await gate.started()
        await h.connection.emit("message.complete", payload: ["content": .string("Finished while you were returning")])
        await h.connection.emit("session.idle")
        #expect(await Self.waitUntil { !h.model.working })
        let reply: JSONValue = .object(["id": .string("final"), "role": .string("assistant"), "content": .string("Finished while you were returning")])
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(messages: [reply])))
        await gate.finish(.success(FakeConnection.snapshot())); try await returning.value
        #expect(h.model.messages.last?.text == "Finished while you were returning")
        #expect(!h.model.working && !h.model.conversationRecoveryNeeded)
        try await h.cleanup()
    }

    @Test func `completion without an idle event also refreshes a reopening conversation`() async throws {
        let h = try Harness(); await h.connect(); try await h.open(); try await h.open("health")
        let gate = ReplyGate(); await h.connection.queue("session.resume", .gate(gate))
        let returning = Task { try await h.open() }; await gate.started()
        await h.connection.emit("message.complete", payload: ["content": .string("Finished")])
        let reads = await h.connection.count("profiles.list")
        await h.connection.emit("sessions.changed")
        #expect(await Self.waitUntil { await h.connection.count("profiles.list") > reads })
        let reply: JSONValue = .object(["id": .string("final"), "role": .string("assistant"), "content": .string("Finished")])
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(messages: [reply])))
        await gate.finish(.success(FakeConnection.snapshot())); try await returning.value
        #expect(h.model.messages.last?.text == "Finished")
        try await h.cleanup()
    }

    @Test func `a first visit recovers a completion received before its runtime was known`() async throws {
        let h = try Harness(); await h.connect()
        let gate = ReplyGate(); await h.connection.queue("session.resume", .gate(gate))
        let opening = Task { try await h.open() }; await gate.started()
        await h.connection.emit("message.complete", payload: ["content": .string("Finished")])
        let reads = await h.connection.count("profiles.list")
        await h.connection.emit("sessions.changed")
        #expect(await Self.waitUntil { await h.connection.count("profiles.list") > reads })
        let reply: JSONValue = .object(["id": .string("final"), "role": .string("assistant"), "content": .string("Finished")])
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(messages: [reply])))
        await gate.finish(.success(FakeConnection.snapshot())); try await opening.value
        #expect(h.model.messages.last?.text == "Finished")
        try await h.cleanup()
    }

    @Test func `an approval arriving during opening is recovered from a fresh snapshot`() async throws {
        let h = try Harness(); await h.connect()
        let gate = ReplyGate(); await h.connection.queue("session.resume", .gate(gate))
        let opening = Task { try await h.open() }; await gate.started()
        await h.connection.emitRequest("approval")
        let reads = await h.connection.count("profiles.list")
        await h.connection.emit("sessions.changed")
        #expect(await Self.waitUntil { await h.connection.count("profiles.list") > reads })
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true)))
        await gate.finish(.success(FakeConnection.snapshot())); try await opening.value
        #expect(h.model.decisions.count == 1)
        try await h.cleanup()
    }

    @Test func `an unscoped cancellation during opening cannot restore an obsolete approval`() async throws {
        let h = try Harness(); await h.connect()
        let gate = ReplyGate(); await h.connection.queue("session.resume", .gate(gate))
        let opening = Task { try await h.open() }; await gate.started()
        await h.connection.emitCancellation(id: "request")
        let reads = await h.connection.count("profiles.list")
        await h.connection.emit("sessions.changed")
        #expect(await Self.waitUntil { await h.connection.count("profiles.list") > reads })
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot()))
        await gate.finish(.success(FakeConnection.snapshot(pending: true))); try await opening.value
        #expect(h.model.decisions.isEmpty)
        try await h.cleanup()
    }

    @Test func `resume uses the durable key while prompts use the current runtime ID`() async throws {
        let h = try Harness(); await h.connect()
        // A new, unpersisted chat resumes with stored_session_id; later
        // snapshots expose the same durable identity as session_key.
        let first = JSONValue.object(["session_id": .string("runtime-first"), "stored_session_id": .string("mail-root"), "messages": .array([])])
        await h.connection.queue("session.resume", .value(first)); try await h.open()
        h.model.draft = "First message"; await h.model.send()
        #expect(await h.connection.lastParameters("prompt.submit")?["session_id"] == .string("runtime-first"))
        let next = JSONValue.object(["session_id": .string("runtime-next"), "session_key": .string("mail-root"), "messages": .array([])])
        await h.connection.queue("session.resume", .value(next))
        #expect(await h.model.reconcile())
        #expect(await h.connection.lastParameters("session.resume")?["session_id"] == .string("mail-root"))
        h.model.draft = "Second message"; await h.model.send()
        #expect(await h.connection.lastParameters("prompt.submit")?["session_id"] == .string("runtime-next"))
        try await h.cleanup()
    }
    @Test func `resume missing a durable key cannot replace a valid conversation`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        await h.connection.queue("session.resume", .value(.object(["session_id": .string("wrong-runtime"), "messages": .array([])])))
        #expect(!(await h.model.reconcile()))
        h.model.draft = "Still the original conversation"; await h.model.send()
        #expect(await h.connection.lastParameters("prompt.submit")?["session_id"] == .string("mail-root"))
        try await h.cleanup()
    }
    @Test func `an earlier optimistic duplicate cannot confirm a later uncertain send`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        h.model.draft = "Check in"
        await h.model.send()
        h.model.draft = "Check in"
        await h.connection.queue("prompt.submit", .failure(.uncertain))
        await h.model.send()
        #expect(h.model.uncertainBots.contains("mail"))
        let earlier = JSONValue.object(["id": .string("server-first-message"), "role": .string("user"), "text": .string("Check in")])
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(messages: [earlier])))
        #expect(await h.model.reconcile())
        #expect(h.model.uncertainBots.contains("mail"))
        #expect(h.model.draft == "Check in")
        #expect(!LocalStore(directory: h.directory).content.pendingSends.isEmpty)
        let delivered = JSONValue.object(["id": .string("server-second-message"), "role": .string("user"), "text": .string("Check in")])
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(messages: [earlier, delivered])))
        #expect(await h.model.reconcile())
        #expect(!h.model.uncertainBots.contains("mail"))
        #expect(h.model.draft.isEmpty)
        try await h.cleanup()
    }

    @Test func `saving an unchanged draft leaves the persisted cache untouched`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        h.model.draft = "Keep this draft"; h.model.saveDraft()
        let file = h.directory.appendingPathComponent("presentation.json")
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)
        h.model.saveDraft()
        let unchanged = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(unchanged[.modificationDate] as? Date == stamp)
        h.model.draft = "Keep the new draft too"; h.model.saveDraft()
        let store = LocalStore(directory: h.directory)
        #expect(store.content.drafts[store.key("mail")] == "Keep the new draft too")
        try await h.cleanup()
    }

    @Test func `an unchanged draft retries a failed cache write`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        let file = h.directory.appendingPathComponent("presentation.json")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        h.model.draft = "Retry without more typing"; h.model.saveDraft()
        #expect(h.model.notice?.contains("Could not save") == true)
        try FileManager.default.removeItem(at: file)
        h.model.saveDraft()
        let store = LocalStore(directory: h.directory)
        #expect(store.content.drafts[store.key("mail")] == "Retry without more typing")
        try await h.cleanup()
    }

    @Test func `send acknowledgement preserves newer typing and accepted message order`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        let gate = ReplyGate(); await h.connection.queue("prompt.submit", .gate(gate))
        h.model.draft = "first message"
        let send = Task { await h.model.send() }; await gate.started()
        #expect(h.model.messages.first?.role == "user")
        h.model.draft = "my next message"; h.model.saveDraft()
        await gate.finish(.success(.object([:])))
        await send.value
        #expect(h.model.draft == "my next message")
        #expect(h.model.messages.filter { $0.role == "user" }.count == 1)
        let store = LocalStore(directory: h.directory)
        #expect(store.content.drafts[store.key("mail")] == "my next message")
        try await h.cleanup()
    }

    @Test func `failed approval refresh cannot submit a stale approval`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true)))
        try await h.open()
        let decision = try #require(h.model.decisions.first)
        await h.connection.queue("session.resume", .failure(.disconnected))
        await h.model.decide(decision, answer: "once")
        #expect(await h.connection.count("approval.respond") == 0)
        #expect(h.model.deciding.isEmpty)
        try await h.cleanup()
    }

    @Test func `approval is locked before asynchronous revalidation`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true)))
        try await h.open(); let decision = try #require(h.model.decisions.first)
        let gate = ReplyGate(); await h.connection.queue("session.resume", .gate(gate))
        let first = Task { await h.model.decide(decision, answer: "once") }; await gate.started()
        await h.model.decide(decision, answer: "once")
        await gate.finish(.success(FakeConnection.snapshot(pending: true))); await first.value
        #expect(await h.connection.count("approval.respond") == 1)
        try await h.cleanup()
    }

    @Test func `sign out clears authority before waiting for transport cleanup`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        h.model.draft = "must not leave after sign out"
        let gate = ReplyGate(); await h.connection.holdForget(gate)
        let signOut = Task { await h.model.signOut() }; await gate.started()
        #expect(!h.model.connected); #expect(h.model.selected == nil)
        await h.model.send()
        #expect(await h.connection.count("prompt.submit") == 0)
        await gate.finish(.success(.null)); await signOut.value
        try FileManager.default.removeItem(at: h.directory)
    }

    @Test func `only the latest resume can replace conversation history`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        let gate = ReplyGate(); await h.connection.queue("session.resume", .gate(gate))
        let older = Task { await h.model.reconcile() }; await gate.started()
        let newest: JSONValue = .object(["id": .string("new"), "role": .string("assistant"), "text": .string("new history")])
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(messages: [newest])))
        #expect(await h.model.reconcile())
        await gate.finish(.success(FakeConnection.snapshot())); #expect(await older.value == false)
        #expect(h.model.messages.first?.text == "new history")
        try await h.cleanup()
    }

    @Test func `usage events cannot discard a completed turns decision refresh`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(FakeConnection.clarification(batch: true))); try await h.open()
        let gate = ReplyGate(); await h.connection.queue("session.resume", .gate(gate))
        await h.connection.emit("message.complete", payload: ["text": .string("Fresh reply")])
        await gate.started()
        #expect(await Self.waitUntil { h.model.messages.last?.text == "Fresh reply" })
        await h.connection.emit("session.usage", payload: ["tokens": .number(42)])
        await h.connection.emit("session.info")
        // A following unsupported request is a non-mutating event-loop barrier.
        await h.connection.emitRequest("preview.open")
        for _ in 0..<100 {
            if await h.connection.count("decline:preview.open") == 1 { break }
            await Task.yield()
        }
        #expect(await h.connection.count("decline:preview.open") == 1)
        let delivered: JSONValue = .object(["id": .string("saved"), "role": .string("assistant"), "text": .string("Fresh reply")])
        await gate.finish(.success(FakeConnection.snapshot(messages: [delivered])))
        #expect(await Self.waitUntil { h.model.decisions.isEmpty })
        #expect(h.model.messages.last?.id == "saved")
        try await h.cleanup()
    }

    @Test func `message completion refreshes decisions even without a later idle event`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(FakeConnection.clarification(batch: true))); try await h.open()
        await h.connection.emit("message.complete", payload: ["content": .string("Answer accepted")])
        #expect(await Self.waitUntil { h.model.decisions.isEmpty })
        try await h.cleanup()
    }

    @Test func `denied file reads preserve the draft without uploading and allow a later retry`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        let target = try #require(h.model.attachmentTarget(for: "mail"))
        let file = h.directory.appendingPathComponent("permission-fixture.txt")
        try Data("Fictional attachment".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        h.model.draft = "Keep this draft"
        await h.model.addFile(file, target: target)
        #expect(h.model.notice != nil)
        #expect(h.model.draft == "Keep this draft" && h.model.attachments.isEmpty && !h.model.attaching)
        #expect(await h.connection.count("file.attach") == 0)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        h.model.notice = nil
        await h.connection.queue("file.attach", .value(.object(["ref_text": .string("@file:permission-fixture.txt")])))
        await h.model.addFile(file, target: target)
        #expect(h.model.notice == nil && h.model.draft == "Keep this draft")
        #expect(h.model.attachments.map(\.name) == ["permission-fixture.txt"])
        #expect(await h.connection.count("file.attach") == 1)
        try await h.cleanup()
    }

    @Test func `acknowledged attachments do not retain the already delivered draft`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        let target = try #require(h.model.attachmentTarget(for: "mail"))
        await h.connection.queue("file.attach", .value(.object(["ref_text": .string("@file:receipt.jpg")])))
        await h.model.addAttachment(Data([1]), name: "receipt.jpg", mime: "image/jpeg", target: target)
        h.model.draft = "read this receipt"
        await h.connection.queue("prompt.submit", .failure(.uncertain)); await h.model.send()
        #expect(h.model.uncertainBots.contains("mail"))
        let delivered: JSONValue = .object(["id": .string("server-new"), "role": .string("user"), "text": .string("read this receipt\n@file:receipt.jpg")])
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(messages: [delivered])))
        #expect(await h.model.reconcile())
        #expect(h.model.draft.isEmpty); #expect(h.model.attachments.isEmpty); #expect(h.model.uncertainBots.isEmpty)
        try await h.cleanup()
    }

    private func previewPhoto() throws -> Data {
        let context = try #require(CGContext(data: nil, width: 1200, height: 600, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test func `local photo previews are downsampled oriented and released with the attachment`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        let target = try #require(h.model.attachmentTarget(for: "mail"))
        let photo = try previewPhoto()
        await h.connection.queue("file.attach", .value(.object(["ref_text": .string("@file:photo.jpg")])))
        await h.model.addAttachment(photo, name: "photo.jpg", mime: "image/jpeg", target: target)
        let attachment = try #require(h.model.attachments.first)
        let preview = try #require(attachment.preview)
        #expect(preview.width == 128 && preview.height == 256)
        #expect(await h.connection.count("file.attach") == 1)
        h.model.draft = "Describe this image"
        await h.model.send()
        #expect(h.model.attachments.isEmpty)
        #expect(await h.connection.lastParameters("prompt.submit")?["text"]?.string == "Describe this image\n@file:photo.jpg")
        try await h.cleanup()
    }

    @Test func `documents and undecodable images retain filename-only attachment support`() async throws {
        let photo = try previewPhoto()
        #expect(StagedAttachment.imagePreview(photo, mime: "application/octet-stream") == nil)
        #expect(StagedAttachment.imagePreview(Data("broken".utf8), mime: "image/jpeg") == nil)
        let h = try Harness(); await h.connect(); try await h.open()
        let target = try #require(h.model.attachmentTarget(for: "mail"))
        await h.connection.queue("file.attach", .value(.object(["ref_text": .string("@file:notes.txt")])))
        await h.model.addAttachment(Data("notes".utf8), name: "notes.txt", mime: "text/plain", target: target)
        let attachment = try #require(h.model.attachments.first)
        #expect(attachment.preview == nil && attachment.name == "notes.txt")
        h.model.removeAttachment(attachment.id)
        #expect(h.model.attachments.isEmpty)
        try await h.cleanup()
    }

    @Test func `unchecking saved login removes the old credential`() async throws {
        let h = try Harness(); h.saved = SavedCredential(username: "fixture", password: "old")
        await h.connect()
        #expect(h.saved == nil)
        try await h.cleanup()
    }

    @Test func `switching server or account clears delivery blocks from the previous identity`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        h.model.draft = "old account message"
        await h.connection.queue("prompt.submit", .failure(.uncertain)); await h.model.send()
        #expect(h.model.uncertainBots.contains("mail"))
        h.model.preview()
        h.model.profile.username = "another-user"
        try h.model.allowAISharing()
        await h.model.connect(password: "fixture", remember: false)
        #expect(h.model.uncertainBots.isEmpty)
        try await h.open(); #expect(h.model.draft.isEmpty); #expect(h.model.messages.isEmpty)
        h.model.draft = "second account message"
        await h.connection.queue("prompt.submit", .failure(.uncertain)); await h.model.send()
        h.model.preview()
        h.model.profile.url = "https://another-fixture.invalid"
        try h.model.allowAISharing()
        await h.model.connect(password: "fixture", remember: false)
        #expect(h.model.uncertainBots.isEmpty)
        try await h.cleanup()
    }

    @Test func `leaving sample mode preserves real cached drafts`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        h.model.draft = "keep my real draft"; h.model.saveDraft()
        h.model.preview(); await h.model.open(Bot.samples[4])
        #expect(h.model.draft.isEmpty)
        await h.model.connect(password: "fixture", remember: false)
        try await h.open()
        #expect(h.model.draft == "keep my real draft")
        try await h.cleanup()
    }

    @Test func `a changed approval prompt requires another user review`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true))); try await h.open()
        let original = try #require(h.model.decisions.first)
        var changed = FakeConnection.snapshot(pending: true).object!
        changed["pending_approval"] = .object(["request_id": .string("request"), "command": .string("A different action")])
        await h.connection.queue("session.resume", .value(.object(changed)))
        await h.model.decide(original, answer: "once")
        #expect(await h.connection.count("approval.respond") == 0)
        #expect(h.model.decisions.first?.prompt == "A different action")
        try await h.cleanup()
    }



    @Test func `live events are not overwritten by an older resume snapshot`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        let gate = ReplyGate(); await h.connection.queue("session.resume", .gate(gate))
        let resume = Task { await h.model.reconcile() }; await gate.started()
        await h.connection.emit("message.delta", payload: ["text": .string("live reply")])
        #expect(await Self.waitUntil { h.model.messages.last?.text == "live reply" })
        await gate.finish(.success(FakeConnection.snapshot())); #expect(await resume.value == false)
        #expect(h.model.messages.last?.text == "live reply")
        try await h.cleanup()
    }

    @Test func `an idle event before acknowledgement is not replaced with a stuck working state`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        h.model.working = true; h.model.draft = "queue this"
        let gate = ReplyGate(); await h.connection.queue("prompt.submit", .gate(gate))
        let send = Task { await h.model.send() }; await gate.started()
        await h.connection.emit("session.idle")
        #expect(await Self.waitUntil { !h.model.working })
        await gate.finish(.success(.null)); await send.value
        #expect(!h.model.working)
        try await h.cleanup()
    }

    @Test func `a provider failure remains visible after its transient reply is replaced by history`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        h.model.draft = "Please answer"; await h.model.send()
        await h.connection.emit("message.complete", payload: ["content": .string("The model provider could not authenticate.")])
        #expect(await Self.waitUntil { h.model.messages.last?.role == "assistant" })
        await h.connection.emit("error", payload: ["message": .string("Codex token refresh failed")])
        // Hermes does not persist this synthetic error as an assistant turn.
        // Completion can already have emptied history before the queued error
        // arrives. Wait for the error's notice as well as its reconciled state.
        #expect(await Self.waitUntil { h.model.notice != nil && h.model.messages.isEmpty && !h.model.working })
        #expect(h.model.notice == "Hermes could not complete this request. Check the bot's model provider and server connection, then try again.")
        try await h.cleanup()
    }

    @Test func `unreadable drafts are preserved until an explicit clear`() throws {
        let h = try Harness()
        let file = h.directory.appendingPathComponent("presentation.json")
        let original = Data("{broken local draft cache".utf8); try original.write(to: file)
        let store = LocalStore(directory: h.directory)
        #expect(store.unreadable)
        #expect(throws: StoreError.self) { try store.save() }
        #expect(try Data(contentsOf: file) == original)
        try store.clear(); try store.save()
        #expect(!LocalStore(directory: h.directory).unreadable)
        try FileManager.default.removeItem(at: h.directory)
    }


    @Test func `bot instructions arriving after sign out are discarded`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        let bot = try #require(h.model.selected); let connection = h.model.connectionID
        let gate = ReplyGate(); await h.connection.queue("profiles.describe", .gate(gate))
        let details = Task { try await h.model.botDetails(bot, connection: connection) }; await gate.started()
        await h.model.signOut()
        await gate.finish(.success(.object(["description": .string("Old description"), "soul": .string("old instructions")])))
        do { _ = try await details.value; Issue.record("Stale bot instructions escaped their connection") }
        catch is CancellationError { }
        catch { Issue.record("Unexpected error: \(error)") }
        try FileManager.default.removeItem(at: h.directory)
    }

    @Test func `uncertain legacy approvals stay blocked while still pending`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true))); try await h.open()
        let decision = try #require(h.model.decisions.first)
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true)))
        await h.connection.queue("approval.respond", .failure(.uncertain))
        await h.model.decide(decision, answer: "once")
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true)))
        #expect(await h.model.reconcile())
        #expect(h.model.uncertainDecisions.contains(decision.id))
        await h.model.decide(decision, answer: "once")
        #expect(await h.connection.count("approval.respond") == 1)
        try await h.cleanup()
    }

    private static func waitUntil(_ predicate: @MainActor () async -> Bool) async -> Bool {
        for _ in 0..<1_000 { if await predicate() { return true }; await Task.yield() }
        return await predicate()
    }

    @Test func `reopening a bot does not permit repeating an uncertain approval`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true))); try await h.open()
        let original = try #require(h.model.decisions.first)
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true)))
        await h.connection.queue("approval.respond", .failure(.uncertain))
        await h.model.decide(original, answer: "once")
        #expect(h.model.uncertainDecisions.contains(original.id))
        try await h.open("health")
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true))); try await h.open()
        #expect(h.model.uncertainDecisions.contains(original.id))
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true)))
        await h.model.decide(original, answer: "once")
        #expect(await h.connection.count("approval.respond") == 1)
        try await h.cleanup()
    }

    @Test func `decision delivery is journaled before sending and fenced across bot switches`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true))); try await h.open()
        let decision = try #require(h.model.decisions.first)
        let gate = ReplyGate()
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true)))
        await h.connection.queue("approval.respond", .gate(gate))
        let response = Task { await h.model.decide(decision, answer: "once") }; await gate.started()
        #expect(LocalStore(directory: h.directory).content.pendingDecisionResponses.contains(PendingDecisionResponse(decision)))
        try await h.open("health")
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true))); try await h.open()
        #expect(h.model.deciding.contains(decision.id))
        await h.model.decide(decision, answer: "once")
        #expect(await h.connection.count("approval.respond") == 1)
        try await h.open("health")
        h.model.notice = "Health notice"
        await gate.finish(.failure(.uncertain)); await response.value
        #expect(h.model.notice == "Health notice")
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true))); try await h.open()
        #expect(h.model.uncertainDecisions.contains(decision.id))
        try await h.cleanup()
    }

    @Test func `uncertain decisions survive restart and clear only after server resolution`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true))); try await h.open()
        let decision = try #require(h.model.decisions.first)
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true)))
        await h.connection.queue("approval.respond", .failure(.uncertain)); await h.model.decide(decision, answer: "once")
        let transport = FakeConnection()
        let restarted = AppModel(directory: h.directory, credentials: CredentialAccess(load: { _ in nil }, save: { _, _ in }, remove: { _ in }), makeTransport: { _ in transport })
        await restarted.connect(password: "fixture", remember: false)
        await transport.queue("session.resume", .value(FakeConnection.snapshot(pending: true)))
        await restarted.open(try #require(restarted.bots.first { $0.id == "mail" }))
        #expect(restarted.uncertainDecisions.contains(decision.id))
        await restarted.decide(decision, answer: "once")
        #expect(await transport.count("approval.respond") == 0)
        #expect(await restarted.reconcile())
        #expect(restarted.decisions.isEmpty); #expect(restarted.uncertainDecisions.isEmpty)
        #expect(LocalStore(directory: h.directory).content.pendingDecisionResponses.isEmpty)
        await restarted.signOut(); try await h.cleanup()
    }

    @Test func `uncertain approval IDs do not block another bots request with the same ID`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true))); try await h.open()
        let mail = try #require(h.model.decisions.first)
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true)))
        await h.connection.queue("approval.respond", .failure(.uncertain)); await h.model.decide(mail, answer: "once")
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(session: "health-root", pending: true))); try await h.open("health")
        let health = try #require(h.model.decisions.first)
        #expect(!h.model.uncertainDecisions.contains(health.id))
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(session: "health-root", pending: true)))
        await h.model.decide(health, answer: "once")
        #expect(await h.connection.count("approval.respond") == 2)
        #expect(LocalStore(directory: h.directory).content.pendingDecisionResponses == [PendingDecisionResponse(mail)])
        try await h.cleanup()
    }


    @Test func `failed decision journal writes prevent transmission`() async throws {
        let h = try Harness(); await h.connect()
        let file = h.directory.appendingPathComponent("presentation.json")
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true))); try await h.open()
        let decision = try #require(h.model.decisions.first)
        let original = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: h.directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: h.directory.path) }
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true)))
        await h.model.decide(decision, answer: "once")
        #expect(await h.connection.count("approval.respond") == 0)
        #expect(h.model.deciding.isEmpty); #expect(h.model.uncertainDecisions.isEmpty)
        #expect(try Data(contentsOf: file) == original)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: h.directory.path)
        try await h.cleanup()
    }

    @Test func `a definitive decision rejection permits an explicit retry`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true))); try await h.open()
        let decision = try #require(h.model.decisions.first)
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true)))
        await h.connection.queue("approval.respond", .failure(.rpc(4001, "")))
        await h.model.decide(decision, answer: "once")
        #expect(h.model.uncertainDecisions.isEmpty)
        #expect(LocalStore(directory: h.directory).content.pendingDecisionResponses.isEmpty)
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true)))
        await h.model.decide(decision, answer: "once")
        #expect(await h.connection.count("approval.respond") == 2)
        try await h.cleanup()
    }

    @Test func `unacknowledged clarification frames remain blocked until server confirmation`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(FakeConnection.clarification())); try await h.open()
        let decision = try #require(h.model.decisions.first)
        #expect(decision.isServerRequest); #expect(decision.questionID == nil)
        await h.connection.queue("session.resume", .value(FakeConnection.clarification()))
        await h.connection.queue("session.resume", .failure(.disconnected))
        await h.model.decide(decision, answer: "Saturday")
        #expect(h.model.uncertainDecisions.contains(decision.id))
        #expect(LocalStore(directory: h.directory).content.pendingDecisionResponses.contains(PendingDecisionResponse(decision)))
        await h.model.decide(decision, answer: "Saturday")
        #expect(await h.connection.count("server.answer") == 1)
        #expect(await h.model.reconcile())
        #expect(h.model.uncertainDecisions.isEmpty)
        try await h.cleanup()
    }

    @Test func `batch clarifications lock the gateway qid and advance to unanswered questions`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(FakeConnection.clarification(batch: true))); try await h.open()
        let first = try #require(h.model.decisions.first)
        #expect(first.questionID == "day")
        await h.connection.queue("session.resume", .value(FakeConnection.clarification(batch: true)))
        await h.connection.queue("clarify.lock", .value(.object(["status": .string("ok"), "remaining": .array([.string("time")])])))
        await h.connection.queue("session.resume", .value(FakeConnection.clarification(batch: true, answers: ["day": .string("Saturday")])))
        await h.model.decide(first, answer: "Saturday")
        #expect(await h.connection.count("server.answer") == 0)
        let lock = try #require(await h.connection.lastParameters("clarify.lock"))
        #expect(lock["question_id"] == .string("day"))
        #expect(lock["profile"] == .string("mail"))
        #expect(lock["request_id"] == .string(first.id))
        #expect(Set(lock.keys) == ["profile", "request_id", "question_id", "answer"])
        let second = try #require(h.model.decisions.first)
        #expect(second.questionID == "time"); #expect(second.prompt == "What time?")
        #expect(PendingDecisionResponse(first) != PendingDecisionResponse(second))
        #expect(h.model.uncertainDecisions.isEmpty)
        try await h.cleanup()
    }

    @Test func `live and legacy approval cards share the actual queue response identity`() throws {
        let payload = JSONValue.object(["request_id": .string("queue-request"), "command": .string("Review this action")])
        let live = try #require(Decision.parse(.object(["method": .string("approval"), "params": payload]), profile: "mail", session: "root", serverID: "server-request"))
        let restored = try #require(Decision.parse(payload, profile: "mail", session: "root"))
        #expect(live.id != restored.id)
        #expect(PendingDecisionResponse(live) == PendingDecisionResponse(restored))
    }

    @Test func `reconnect restores send uncertainty before the old send finishes`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        h.model.draft = "Do this once"
        let gate = ReplyGate(); await h.connection.queue("prompt.submit", .gate(gate))
        let first = Task { await h.model.send() }; await gate.started()
        await h.model.connect(password: "fixture", remember: false)
        #expect(h.model.connected)
        #expect(h.model.uncertainBots.contains("mail"))
        await h.model.send()
        #expect(await h.connection.count("prompt.submit") == 1)
        await gate.finish(.failure(.uncertain)); await first.value
        #expect(!LocalStore(directory: h.directory).content.pendingSends.isEmpty)
        try await h.cleanup()
    }

    @Test func `reconnect can confirm a journaled send before its old acknowledgement arrives`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        h.model.draft = "Do this once"
        let gate = ReplyGate(); await h.connection.queue("prompt.submit", .gate(gate))
        let first = Task { await h.model.send() }; await gate.started()
        let delivered = JSONValue.object(["id": .string("delivered"), "role": .string("user"), "text": .string("Do this once")])
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(messages: [delivered])))
        await h.model.connect(password: "fixture", remember: false)
        #expect(h.model.draft.isEmpty); #expect(h.model.uncertainBots.isEmpty)
        #expect(h.model.notice == nil)
        #expect(LocalStore(directory: h.directory).content.pendingSends.isEmpty)
        await gate.finish(.failure(.uncertain)); await first.value
        #expect(h.model.uncertainBots.isEmpty)
        try await h.cleanup()
    }

    @Test func `returning to a bot before its send acknowledgement clears only its delivered draft`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        h.model.draft = "Do this once"
        let gate = ReplyGate(); await h.connection.queue("prompt.submit", .gate(gate))
        let send = Task { await h.model.send() }; await gate.started()
        try await h.open("health"); h.model.draft = "Health draft"
        try await h.open()
        #expect(h.model.uncertainBots.contains("mail"))
        await gate.finish(.success(.object([:]))); await send.value
        #expect(h.model.draft.isEmpty); #expect(h.model.uncertainBots.isEmpty)
        #expect(LocalStore(directory: h.directory).content.pendingSends.isEmpty)
        try await h.open("health"); #expect(h.model.draft == "Health draft")
        try await h.cleanup()
    }

    @Test func `malformed pending state cannot clear an uncertain approval or replace history`() async throws {
        let h = try Harness(); await h.connect()
        let old = JSONValue.object(["id": .string("old"), "role": .string("assistant"), "text": .string("Keep this history")])
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(messages: [old], pending: true))); try await h.open()
        let decision = try #require(h.model.decisions.first)
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(messages: [old], pending: true)))
        await h.connection.queue("approval.respond", .failure(.uncertain)); await h.model.decide(decision, answer: "once")
        var invalid = try #require(FakeConnection.snapshot().object)
        invalid["open_requests"] = .object(["malformed": .bool(true)])
        await h.connection.queue("session.resume", .value(.object(invalid)))
        #expect(await h.model.reconcile() == false)
        #expect(h.model.messages.first?.text == "Keep this history")
        #expect(h.model.decisions == [decision]); #expect(h.model.uncertainDecisions.contains(decision.id))
        #expect(LocalStore(directory: h.directory).content.pendingDecisionResponses.contains(PendingDecisionResponse(decision)))
        await h.model.decide(decision, answer: "once")
        #expect(await h.connection.count("approval.respond") == 1)
        try await h.cleanup()
    }

    @Test func `malformed approval acknowledgements do not release delivery locks`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true))); try await h.open()
        let decision = try #require(h.model.decisions.first)
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true)))
        await h.connection.queue("approval.respond", .value(.object([:])))
        await h.model.decide(decision, answer: "once")
        #expect(h.model.uncertainDecisions.contains(decision.id))
        #expect(LocalStore(directory: h.directory).content.pendingDecisionResponses.contains(PendingDecisionResponse(decision)))
        await h.model.decide(decision, answer: "once")
        #expect(await h.connection.count("approval.respond") == 1)
        try await h.cleanup()
    }

    @Test func `a successful decision reply with a failed refresh retains its journal`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true))); try await h.open()
        let decision = try #require(h.model.decisions.first)
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true)))
        await h.connection.queue("session.resume", .failure(.disconnected))
        await h.model.decide(decision, answer: "once")
        #expect(h.model.uncertainDecisions.contains(decision.id))
        #expect(LocalStore(directory: h.directory).content.pendingDecisionResponses.contains(PendingDecisionResponse(decision)))
        #expect(await h.model.reconcile())
        #expect(LocalStore(directory: h.directory).content.pendingDecisionResponses.isEmpty)
        try await h.cleanup()
    }

    @Test func `requests for another bot remain pending until the user opens it`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        await h.connection.emitRequest("approval", id: "health-approval", profile: "health", session: "health-root")
        await h.connection.emitRequest("clarify", id: "health-question", profile: "health", session: "health-root")
        await h.connection.emitRequest("approval", id: "visible-mail")
        #expect(await Self.waitUntil { h.model.decisions.contains { $0.id == "visible-mail" } })
        #expect(await h.connection.count("decline:approval") == 0)
        #expect(await h.connection.count("decline:clarify") == 0)
        #expect(await h.connection.count("approval.respond") == 0)
        #expect(await h.connection.count("server.answer") == 0)
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(session: "health-root", pending: true)))
        try await h.open("health")
        #expect(h.model.decisions.first?.profile == "health")
        try await h.cleanup()
    }

    @Test func `unsupported request routing retains the method for the decline policy`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        await h.connection.emitRequest("preview.act")
        #expect(await Self.waitUntil { await h.connection.count("decline:preview.act") == 1 })
        try await h.cleanup()
    }

    @Test func `withdrawals without a session envelope clear only the matching decision journal`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true))); try await h.open()
        let decision = try #require(h.model.decisions.first)
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true)))
        await h.connection.queue("approval.respond", .failure(.uncertain)); await h.model.decide(decision, answer: "once")
        await h.connection.emitCancellation(id: "unrelated")
        await h.connection.emit("tool.start", payload: ["name": .string("barrier")])
        #expect(await Self.waitUntil { h.model.activity.contains("barrier") })
        #expect(h.model.uncertainDecisions.contains(decision.id))
        await h.connection.emitCancellation(id: decision.id)
        #expect(await Self.waitUntil { h.model.decisions.isEmpty })
        #expect(h.model.uncertainDecisions.isEmpty)
        #expect(LocalStore(directory: h.directory).content.pendingDecisionResponses.isEmpty)
        try await h.cleanup()
    }

    @Test func `a stale resume cannot resurrect a withdrawn request`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true))); try await h.open()
        let decision = try #require(h.model.decisions.first)
        let gate = ReplyGate(); await h.connection.queue("session.resume", .gate(gate))
        let older = Task { await h.model.reconcile() }; await gate.started()
        await h.connection.emitCancellation(id: decision.id)
        #expect(await Self.waitUntil { h.model.decisions.isEmpty })
        await gate.finish(.success(FakeConnection.snapshot(pending: true)))
        #expect(await older.value == false); #expect(h.model.decisions.isEmpty)
        try await h.cleanup()
    }

    @Test func `a withdrawal confirms resolution despite a later lost reply`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true))); try await h.open()
        let decision = try #require(h.model.decisions.first)
        let gate = ReplyGate()
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(pending: true)))
        await h.connection.queue("approval.respond", .gate(gate))
        let response = Task { await h.model.decide(decision, answer: "once") }; await gate.started()
        await h.connection.emitCancellation(id: decision.id)
        #expect(await Self.waitUntil { h.model.decisions.isEmpty })
        await gate.finish(.failure(.uncertain)); await response.value
        #expect(h.model.notice == nil); #expect(h.model.uncertainDecisions.isEmpty)
        #expect(LocalStore(directory: h.directory).content.pendingDecisionResponses.isEmpty)
        try await h.cleanup()
    }

    @Test func `routine requests are sent to the owning bot as chat messages`() async throws {
        let h = try Harness(); await h.connect(); try await h.open("health")
        h.model.draft = "Pause my morning check-in."
        await h.model.send()
        let params = try #require(await h.connection.lastParameters("prompt.submit"))
        #expect(params["profile"] == .string("health"))
        #expect(params["session_id"] == .string("health-root"))
        #expect(params["text"] == .string("Pause my morning check-in."))
        #expect(await h.connection.count("POST /api/cron/jobs?profile=health") == 0)
        try await h.cleanup()
    }

    @Test func `pins and visibility stay local through refresh restart and offline edits`() async throws {
        let h = try Harness(); await h.connect()
        let bot = try #require(h.model.bots.first { $0.id == "mail" })
        h.model.setLocalFlag(bot, key: "pinned", value: true)
        h.model.setLocalFlag(bot, key: "hidden", value: true)
        await h.model.refresh()
        let refreshed = try #require(h.model.bots.first { $0.id == "mail" })
        #expect(refreshed.isPinned && refreshed.isHidden)
        #expect(h.model.bots.first?.id == "mail")
        let restored = AppModel(directory: h.directory)
        #expect(restored.bots.first { $0.id == "mail" }?.isPinned == true)
        #expect(restored.bots.first { $0.id == "mail" }?.isHidden == true)
        h.model.connected = false
        h.model.setLocalFlag(refreshed, key: "hidden", value: false)
        #expect(LocalStore(directory: h.directory).content.bots.first { $0.id == "mail" }?.isHidden == false)
        #expect(await h.connection.count("profiles.configure") == 0)
        try await h.cleanup()
        #expect(LocalStore(directory: h.directory).content.botListPreferences.isEmpty)
    }

    @Test(arguments: ["account", "server"])
    func `presentation overrides do not cross connection identities`(_ changed: String) async throws {
        let h = try Harness(); await h.connect()
        let bot = try #require(h.model.bots.first)
        h.model.setLocalFlag(bot, key: "hidden", value: true)
        h.model.preview()
        if changed == "account" { h.model.profile.username = "another-user" }
        else { h.model.profile.url = "https://another-fixture.invalid" }
        try h.model.allowAISharing()
        await h.model.connect(password: "fixture", remember: false)
        #expect(!h.model.bots.contains { $0.isHidden })
        #expect(LocalStore(directory: h.directory).content.botListPreferences.isEmpty)
        try await h.cleanup()
    }

    @Test func `demo presentation changes cannot overwrite real preferences`() async throws {
        let h = try Harness(); await h.connect()
        let bot = try #require(h.model.bots.first)
        h.model.setLocalFlag(bot, key: "pinned", value: true)
        let file = h.directory.appendingPathComponent("presentation.json")
        let original = try Data(contentsOf: file)
        h.model.preview()
        let sample = try #require(h.model.bots.first)
        h.model.setLocalFlag(sample, key: "pinned", value: false)
        h.model.setLocalFlag(sample, key: "hidden", value: true)
        #expect(try Data(contentsOf: file) == original)
        try await h.cleanup()
    }

    @Test func `legacy presentation caches retain drafts without the new preference field`() throws {
        let content = try JSONDecoder().decode(LocalStore.Content.self, from: Data(#"{"drafts":{"old-key":"Keep this draft"}}"#.utf8))
        #expect(content.drafts["old-key"] == "Keep this draft")
        #expect(content.botListPreferences.isEmpty)
    }

    @Test func `old routine reads cannot replace another bots routine list`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        let bot = try #require(h.model.selected)
        let gate = ReplyGate(); await h.connection.queue("GET /api/cron/jobs?profile=mail", .gate(gate))
        let read = Task { await h.model.loadRoutines(bot) }; await gate.started()
        try await h.open("health")
        let current = try Routine.decode(.array([.object(["id": .string("health-job")])]))
        h.model.routines = current
        await gate.finish(.success(.array([.object(["id": .string("old-mail-job")])]))); await read.value
        #expect(h.model.routines == current)
        #expect(h.model.routineLoadState == .notLoaded)
        try await h.cleanup()
    }

    @Test func `failed routine reads from an old connection leave its replacement notice intact`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        let bot = try #require(h.model.selected)
        let gate = ReplyGate(); await h.connection.queue("GET /api/cron/jobs?profile=mail", .gate(gate))
        let read = Task { await h.model.loadRoutines(bot) }; await gate.started()
        await h.model.signOut(); h.model.notice = "New session"
        await gate.finish(.failure(.http(500))); await read.value
        #expect(h.model.notice == "New session")
        try FileManager.default.removeItem(at: h.directory)
    }

    @Test func `stale detail and history screens cannot read through a replacement connection`() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        let connection = h.model.connectionID; let bot = try #require(h.model.selected)
        let job = try #require(Routine.decode(.array([.object(["id": .string("job")])])).first)
        await h.model.signOut(); await h.connect(); try await h.open()
        do { _ = try await h.model.botDetails(bot, connection: connection); Issue.record("Stale details read accepted") }
        catch { #expect(error as? BotsError == .disconnected) }
        do { _ = try await h.model.routineRuns(job, bot: bot, connection: connection); Issue.record("Stale history read accepted") }
        catch { #expect(error as? BotsError == .disconnected) }
        #expect(await h.connection.count("profiles.describe") == 0)
        #expect(await h.connection.count("GET /api/cron/jobs/job/runs?profile=mail&limit=20") == 0)
        try await h.cleanup()
    }
}

private func historyPath(_ profile: String = "mail", offset: Int = 0) -> String {
    "GET /api/sessions/\(AddressPolicy.segment(profile + "-root"))/messages?profile=\(AddressPolicy.segment(profile))&limit=100&offset=\(offset)&order=latest&include_compacted=true&inline_images=false"
}
private func pagedResume(_ profile: String = "mail") -> JSONValue {
    .object(["session_id": .string(profile + "-root"), "session_key": .string(profile + "-root"), "messages_omitted": .bool(true)])
}
private func historyPage(_ ids: [Int], offset: Int = 0, replacements: [Int: String] = [:]) -> JSONValue {
    .object(["profile": .string("mail"), "session_id": .string("mail-root"), "messages": .array(ids.map {
        .object(["id": .number(Double($0)), "role": .string("user"), "content": .string(replacements[$0] ?? "Row \($0)")])
    }), "pagination": .object(["limit": .number(100), "offset": .number(Double(offset))])])
}

@Suite @MainActor struct ConversationPagingTests {
    @Test(arguments: [false, true])
    func `loading older history anchors to a visible reply instead of a hidden scheduler input`(typed: Bool) async throws {
        let h = try Harness(); await h.connect()
        let envelope = "[Cronjob \"checkpoint\" output — scheduled job, not the user. Review it, act on anything that needs action, and summarize for the chat.]\n\nReminder"
        var page = historyPage(Array(101...200)).object!
        page["messages"] = .array((101...200).map { id -> JSONValue in
            var row: [String: JSONValue] = ["id": .number(Double(id)), "role": .string(id == 101 ? "user" : id == 102 ? "assistant" : "tool"),
                "content": .string(id == 101 ? (typed ? "Internal checkpoint" : envelope) : id == 102 ? "Visible reminder" : "Internal")]
            if id == 101 && typed { row["display_kind"] = .string("internal_notification") }
            return .object(row)
        })
        await h.connection.queue("session.resume", .value(pagedResume()))
        await h.connection.queue(historyPath(), .value(.object(page)))
        try await h.open()
        #expect(h.model.messages.compactMap { $0.displayMessage() }.map(\.id) == ["102"])
        await h.connection.queue(historyPath(offset: 99), .value(historyPage(Array(2...101), offset: 99)))
        let anchor = await h.model.loadOlderHistory()
        #expect(anchor == "102")
        #expect(h.model.messages.compactMap { $0.displayMessage() }.contains { $0.id == anchor })
        try await h.cleanup()
    }

    @Test(arguments: [false, true])
    func `paging cannot replace a current human question with a matching hidden notification`(typed: Bool) async throws {
        let h = try Harness(); await h.connect()
        var state = pagedResume().object!
        state["running"] = .bool(true)
        state["inflight"] = .object(["user": .string("Current question"), "assistant": .string("Current reply")])
        var page = historyPage(Array(101...200)).object!
        page["messages"] = .array((101...200).map { id -> JSONValue in
            .object(["id": .number(Double(id)), "role": .string(id == 150 ? "assistant" : "tool"), "content": .string(id == 150 ? "Earlier reply" : "Internal")])
        })
        await h.connection.queue("session.resume", .value(.object(state)))
        await h.connection.queue(historyPath(), .value(.object(page)))
        try await h.open()
        var older = historyPage(Array(2...101), offset: 99).object!
        older["messages"] = .array((2...101).map { id -> JSONValue in
            let notification = typed ? "Current question" : "[Cronjob \"checkpoint\" output — scheduled job, not the user. Review it, act on anything that needs action, and summarize for the chat.]\n\nCurrent question"
            var row: [String: JSONValue] = ["id": .number(Double(id)), "role": .string(id == 50 ? "user" : "tool"), "content": .string(id == 50 ? notification : "Internal")]
            if id == 50 && typed { row["display_kind"] = .string("internal_notification") }
            return .object(row)
        })
        await h.connection.queue(historyPath(offset: 99), .value(.object(older)))
        let anchor = await h.model.loadOlderHistory()
        let visible = h.model.messages.compactMap { $0.displayMessage() }
        #expect(visible.map(\.text) == ["Current question", "Earlier reply", "Current reply"])
        #expect(anchor == visible.first?.id)
        try await h.cleanup()
    }

    @Test(arguments: [false, true])
    func `loading older history keeps the current question before its replies`(includesQuestion: Bool) async throws {
        let h = try Harness(); await h.connect()
        var state = pagedResume().object!
        state["running"] = .bool(true)
        state["inflight"] = .object(["user": .string("Current question"), "assistant": .string("Still working")])
        var page = historyPage(Array(101...200)).object!
        page["messages"] = .array((101...200).map { id -> JSONValue in
            .object(["id": .number(Double(id)), "role": .string(id == 150 ? "assistant" : "tool"), "content": .string(id == 150 ? "First part of reply" : "Internal")])
        })
        await h.connection.queue("session.resume", .value(.object(state)))
        await h.connection.queue(historyPath(), .value(.object(page)))
        try await h.open()
        var older = historyPage(Array(2...101), offset: 99).object!
        older["messages"] = .array((2...101).map { id -> JSONValue in
            let role = includesQuestion && id == 50 ? "user" : id == 75 ? "assistant" : "tool"
            let text = includesQuestion && id == 50 ? "Current question" : id == 75 ? "Earlier part of reply" : "Internal"
            return .object(["id": .number(Double(id)), "role": .string(role), "content": .string(text)])
        })
        await h.connection.queue(historyPath(offset: 99), .value(.object(older)))
        let anchor = await h.model.loadOlderHistory()
        #expect(h.model.messages.map(\.text) == ["Current question", "Earlier part of reply", "First part of reply", "Still working"])
        #expect(h.model.messages.first?.id == anchor)
        #expect(h.model.streamMessageID == h.model.messages.last?.id)
        try await h.cleanup()
    }

    @Test func `uncertain delivery is recovered after tool rows push its prompt out of the tail`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(pagedResume()))
        await h.connection.queue(historyPath(), .value(historyPage(Array(101...200))))
        try await h.open()
        h.model.draft = "A new prompt"
        await h.connection.queue("prompt.submit", .failure(.uncertain)); await h.model.send()
        var tools = historyPage(Array(301...400)).object!
        tools["messages"] = .array((301...400).map { .object(["id": .number(Double($0)), "role": .string("tool"), "content": .string("Internal result")]) })
        await h.connection.queue("session.resume", .value(pagedResume()))
        await h.connection.queue(historyPath(), .value(.object(tools)))
        await h.connection.queue("GET /api/sessions/mail%2Droot/timeline?profile=mail&limit=100&after_row_id=200", .value(.object(["profile": .string("mail"), "entries": .array([.object(["row_id": .number(201)])]) ])))
        await h.connection.queue("GET /api/sessions/mail%2Droot/messages/around?profile=mail&row_id=201&limit=1", .value(.object(["profile": .string("mail"), "messages": .array([
            .object(["id": .number(201), "role": .string("user"), "content": .string("A new prompt")])
        ])])))
        #expect(await h.model.reconcile())
        #expect(!h.model.uncertainBots.contains("mail") && h.model.draft.isEmpty)
        #expect(LocalStore(directory: h.directory).content.pendingSends.isEmpty)
        #expect(await h.connection.count("prompt.submit") == 1)
        try await h.cleanup()
    }

    @Test func `a tool-heavy recent page preserves the native active prompt reply and queue`() async throws {
        let h = try Harness(); await h.connect()
        var state = pagedResume().object!
        state["running"] = .bool(true)
        state["inflight"] = .object(["user": .string("Current question"), "assistant": .string("Partial answer")])
        state["queued"] = .object(["user": .string("Follow-up question")])
        var page = historyPage(Array(101...200)).object!
        page["messages"] = .array((101...200).map { .object(["id": .number(Double($0)), "role": .string("tool"), "content": .string("Internal result")]) })
        await h.connection.queue("session.resume", .value(.object(state)))
        await h.connection.queue(historyPath(), .value(.object(page)))
        try await h.open()
        #expect(h.model.messages.map(\.text) == ["Current question", "Partial answer", "Follow-up question"])
        #expect(h.model.working && h.model.streamMessageID != nil)
        try await h.cleanup()
    }

    @Test func `opening a bot presents its newest cache while a bounded request is pending`() async throws {
        let h = try Harness()
        let store = LocalStore(directory: h.directory)
        store.content.profile = ServerProfile(url: "https://fixture.invalid", username: "fixture")
        store.content.transcripts[store.key("mail")] = (1...200).map { ChatMessage(id: String($0), role: "user", text: "Row \($0)") }
        try store.save()
        await h.connect()
        let gate = ReplyGate()
        await h.connection.queue("session.resume", .value(pagedResume()))
        await h.connection.queue(historyPath(), .gate(gate))
        let task = Task { try await h.open() }; await gate.started()
        #expect(h.model.messages.count == HistoryPage.cacheLimit)
        #expect(h.model.messages.last?.id == "200" && h.model.loadingChat)
        #expect(await h.connection.lastParameters("session.resume")?["omit_messages"] == .bool(true))
        await gate.finish(.success(historyPage(Array(101...200))))
        try await task.value
        #expect(h.model.conversationReady && h.model.hasOlderHistory)
        #expect(await h.connection.count(historyPath(offset: 99)) == 0)
        try await h.cleanup()
    }

    @Test func `older history loads on demand and caches only the bounded tail`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(pagedResume()))
        await h.connection.queue(historyPath(), .value(historyPage(Array(101...200))))
        try await h.open()
        await h.connection.queue(historyPath(offset: 99), .value(historyPage(Array(2...101), offset: 99)))
        let anchor = await h.model.loadOlderHistory()
        #expect(anchor == "101")
        #expect(h.model.messages.first?.id == "2" && h.model.messages.last?.id == "200")
        let store = LocalStore(directory: h.directory)
        let cached = store.content.transcripts[store.key("mail")]
        #expect(cached?.count == HistoryPage.cacheLimit && cached?.last?.id == "200")
        try await h.cleanup()
    }

    @Test func `an older page cannot cross a bot switch`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(pagedResume()))
        await h.connection.queue(historyPath(), .value(historyPage(Array(101...200))))
        try await h.open()
        let gate = ReplyGate(); await h.connection.queue(historyPath(offset: 99), .gate(gate))
        let task = Task { await h.model.loadOlderHistory() }; await gate.started()
        try await h.open("health")
        await gate.finish(.success(historyPage(Array(2...101), offset: 99))); _ = await task.value
        #expect(h.model.selected?.id == "health" && h.model.messages.isEmpty)
        #expect(!h.model.loadingOlder)
        try await h.cleanup()
    }

    @Test func `a stale older page cannot overwrite a refreshed tail`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(pagedResume()))
        await h.connection.queue(historyPath(), .value(historyPage(Array(101...200))))
        try await h.open()
        let gate = ReplyGate(); await h.connection.queue(historyPath(offset: 99), .gate(gate))
        let task = Task { await h.model.loadOlderHistory() }; await gate.started()
        await h.connection.queue("session.resume", .value(pagedResume()))
        await h.connection.queue(historyPath(), .value(historyPage(Array(102...201))))
        #expect(await h.model.reconcile())
        await gate.finish(.success(historyPage(Array(2...101), offset: 99))); _ = await task.value
        #expect(h.model.messages.first?.id == "101" && h.model.messages.last?.id == "201")
        try await h.cleanup()
    }

    @Test func `uncertain repeated sends reconcile with a durable row boundary in a bounded page`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(pagedResume()))
        await h.connection.queue(historyPath(), .value(historyPage(Array(101...200))))
        try await h.open()
        h.model.draft = "Row 101"
        await h.connection.queue("prompt.submit", .failure(.uncertain))
        await h.model.send()
        #expect(h.model.uncertainBots.contains("mail"))
        await h.connection.queue("session.resume", .value(pagedResume()))
        await h.connection.queue(historyPath(), .value(historyPage(Array(101...200))))
        #expect(await h.model.reconcile())
        #expect(h.model.uncertainBots.contains("mail"))
        await h.connection.queue("session.resume", .value(pagedResume()))
        await h.connection.queue(historyPath(), .value(historyPage(Array(102...201), replacements: [201: "Row 101"])))
        await h.connection.queue("GET /api/sessions/mail%2Droot/timeline?profile=mail&limit=100&after_row_id=200", .value(.object(["profile": .string("mail"), "entries": .array([.object(["row_id": .number(201)])]) ])))
        #expect(await h.model.reconcile())
        #expect(!h.model.uncertainBots.contains("mail") && h.model.draft.isEmpty)
        #expect(await h.connection.count("prompt.submit") == 1)
        try await h.cleanup()
    }

    @Test func `a projected old ask cannot confirm an uncertain paged send`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(pagedResume()))
        await h.connection.queue(historyPath(), .value(historyPage(Array(101...200))))
        try await h.open()
        h.model.draft = "Row 101"
        await h.connection.queue("prompt.submit", .failure(.uncertain)); await h.model.send()
        var page = historyPage(Array(102...200)).object!
        var rows = page["messages"]!.array!
        rows.append(.object(["id": .number(201), "role": .string("user"), "content": .string("Compacted old context"), "display_content": .string("Row 101"), "_compressed_summary": .bool(true)]))
        page["messages"] = .array(rows)
        await h.connection.queue("session.resume", .value(pagedResume()))
        await h.connection.queue(historyPath(), .value(.object(page)))
        #expect(await h.model.reconcile())
        #expect(h.model.uncertainBots.contains("mail") && h.model.draft == "Row 101")
        #expect(await h.connection.count("prompt.submit") == 1)
        try await h.cleanup()
    }

    @Test func `a compaction copy without a new logical prompt cannot confirm delivery`() async throws {
        let h = try Harness(); await h.connect()
        await h.connection.queue("session.resume", .value(pagedResume()))
        await h.connection.queue(historyPath(), .value(historyPage(Array(101...200))))
        try await h.open()
        h.model.draft = "Row 101"
        await h.connection.queue("prompt.submit", .failure(.uncertain)); await h.model.send()
        await h.connection.queue("session.resume", .value(pagedResume()))
        await h.connection.queue(historyPath(), .value(historyPage(Array(102...201), replacements: [201: "Row 101"])))
        await h.connection.queue("GET /api/sessions/mail%2Droot/timeline?profile=mail&limit=100&after_row_id=200", .value(.object(["profile": .string("mail"), "entries": .array([])])))
        #expect(await h.model.reconcile())
        #expect(h.model.uncertainBots.contains("mail") && h.model.draft == "Row 101")
        #expect(await h.connection.count("prompt.submit") == 1)
        try await h.cleanup()
    }
}

@Suite @MainActor struct ConversationModelAppTests {
    private let route = ModelRoute(model: "alternate", provider: "subscription")
    private func select(_ h: Harness, route: ModelRoute? = ModelRoute(model: "alternate", provider: "subscription")) async throws {
        try await h.model.selectModel(route, target: #require(h.model.attachmentTarget(for: "mail")))
    }
    @Test func selectionIsSavedOnServerAndSendsNeverCarryAnOverride() async throws {
        let h = try Harness(); await h.connection.enableModels(); await h.connect(); try await h.open()
        try await select(h)
        #expect(h.model.selectedModel == route)
        h.model.draft = "First"; await h.model.send()
        #expect(await h.connection.lastParameters("prompt.submit")?["model_override"] == nil)
        h.model.draft = "Second"; await h.model.send()
        #expect(await h.connection.count("session.mutate") == 1)
        #expect(await h.connection.count("prompt.submit") == 2)
        try await h.open("health"); #expect(h.model.selectedModel == nil)
        try await h.open("mail"); #expect(h.model.selectedModel == route)
        try await select(h, route: nil)
        #expect(h.model.selectedModel == nil)
        #expect(await h.connection.lastParameters("session.mutate")?["payload"] == ModelRoute(model: "default", provider: "subscription").wire)
        #expect(await h.connection.count("profiles.configure") == 0)
        try await h.cleanup()
    }
    @Test func relaunchReadsTheServerSelectionAndDiscardsOldDeviceChoices() async throws {
        let h = try Harness(); await h.connection.enableModels(["mail-root": route]); await h.connect(); try await h.open()
        #expect(h.model.selectedModel == route)
        let transport = FakeConnection(); await transport.enableModels(["mail-root": route])
        let restarted = AppModel(directory: h.directory, credentials: CredentialAccess(load: { _ in nil }, save: { _, _ in }, remove: { _ in }), makeTransport: { _ in transport })
        await restarted.connect(password: "fixture", remember: false)
        await restarted.open(try #require(restarted.bots.first { $0.id == "mail" }))
        #expect(restarted.selectedModel == route)
        #expect(await transport.count("session.mutate") == 0)
        let data = Data(#"{"draftModels":{"fixture|mail":{"model":"old-local-choice","provider":"subscription"}}}"#.utf8)
        let encoded = try JSONValue.decode(JSONEncoder().encode(JSONDecoder().decode(LocalStore.Content.self, from: data)))
        #expect(encoded["draftModels"] == .null)
        await restarted.signOut(); try await h.cleanup()
    }
    @Test func rejectedMutationKeepsTheDraftAndPreviousSelection() async throws {
        let h = try Harness(); await h.connection.enableModels(); await h.connect(); try await h.open()
        h.model.draft = "Keep me"
        await h.connection.queue("session.mutate", .failure(.rpc(4001, "stale_revision")))
        do { try await select(h); Issue.record("Rejected mutation was accepted") } catch { }
        #expect(h.model.draft == "Keep me" && h.model.selectedModel == nil)
        #expect(!h.model.changingModel && !h.model.modelSelectionNeedsRefresh)
        #expect(await h.connection.count("prompt.submit") == 0)
        try await h.cleanup()
    }
    @Test func uncertainMutationBlocksSendingUntilThePickerRefreshes() async throws {
        let h = try Harness(); await h.connection.enableModels(); await h.connect(); try await h.open()
        h.model.draft = "Keep me"
        await h.connection.queue("session.mutate", .failure(.uncertain))
        do { try await select(h); Issue.record("Unverified model change was accepted") } catch { }
        #expect(h.model.modelSelectionNeedsRefresh)
        await h.model.send()
        #expect(await h.connection.count("prompt.submit") == 0)
        _ = try await h.model.modelOptions(for: #require(h.model.attachmentTarget(for: "mail")))
        #expect(!h.model.modelSelectionNeedsRefresh)
        #expect(await h.connection.count("session.mutate") == 1)
        try await h.cleanup()
    }
    @Test func changingConversationsDuringReadPreventsAMutation() async throws {
        let h = try Harness(); await h.connection.enableModels(); await h.connect(); try await h.open()
        let target = try #require(h.model.attachmentTarget(for: "mail"))
        let gate = ReplyGate(); await h.connection.queue("model.options", .gate(gate))
        let selection = Task { try await h.model.selectModel(route, target: target) }; await gate.started()
        #expect(h.model.changingModel)
        h.model.draft = "Blocked during change"; await h.model.send()
        try await h.open("health")
        await gate.finish(.success(.object(["providers": .array([])])))
        do { try await selection.value; Issue.record("Stale picker was accepted") } catch { }
        #expect(h.model.selectedModel == nil && !h.model.changingModel)
        #expect(await h.connection.count("session.mutate") == 0)
        #expect(await h.connection.count("prompt.submit") == 0)
        try await h.cleanup()
    }

    @Test func genericCustomRuntimeMetadataDoesNotRepeatedlyReopenANamedProvider() async throws {
        let h = try Harness()
        let custom = ModelRoute(model: "alternate", provider: "local-endpoint")
        await h.connection.enableModels(["mail-root": custom]); await h.connect(); try await h.open()
        #expect(h.model.selectedModel == custom)
        let reads = await h.connection.count("session.resume")
        await h.connection.emit("session.info", payload: ["model": .string("alternate"), "provider": .string("custom")])
        // Drain the fixture event task and any reconciliation it schedules.
        for _ in 0..<500 { await Task.yield() }
        #expect(await h.connection.count("session.resume") == reads)
        #expect(h.model.selectedModel == custom)
        try await h.cleanup()
    }

    @Test func executedModelUsesTurnUsageAndSurvivesReconciliation() async throws {
        let h = try Harness(); await h.connect(); try await h.open()
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(messages: [.object([
            "id": .number(12), "role": .string("assistant"), "content": .string("Answer")
        ])])))
        await h.connection.emit("session.info", payload: ["model": .string("default-model")])
        await h.connection.emit("message.complete", payload: ["text": .string("Answer"),
            "usage": .object(["model": .string("actually-used")]),
            "persisted_turn": .object(["final_assistant_row_id": .number(12)])])
        for _ in 0..<200 {
            if h.model.messages.contains(where: { $0.id == "12" && $0.executedModel == "actually-used" }) { break }
            await Task.yield()
        }
        #expect(h.model.messages.first(where: { $0.id == "12" })?.executedModel == "actually-used")
        await h.connection.queue("session.resume", .value(FakeConnection.snapshot(messages: [.object([
            "id": .number(12), "role": .string("assistant"), "content": .string("Answer")
        ])])))
        #expect(await h.model.reconcile())
        #expect(h.model.messages.first(where: { $0.id == "12" })?.executedModel == "actually-used")
        try await h.cleanup()
    }
}

@Suite @MainActor struct ModelRouteReviewTests {
    @Test(arguments: ["New reply in progress", "Earlier"], [false, true])
    func replayedCompletionPreservesAnUnrelatedLiveReply(partial: String, cached: Bool) async throws {
        let h = try Harness(); await h.connect()
        let snapshot = FakeConnection.snapshot(messages: cached ? [.object([
            "id": .number(12), "role": .string("assistant"), "content": .string("Earlier answer")
        ])] : [])
        await h.connection.queue("session.resume", .value(snapshot)); try await h.open()
        let gate = ReplyGate(); await h.connection.queue("session.resume", .gate(gate))
        await h.connection.emit("message.start", admissionID: "new-turn")
        await h.connection.emit("message.delta", payload: ["text": .string(partial)], admissionID: "new-turn")
        await h.connection.emit("message.complete", payload: ["text": .string("Earlier answer"),
            "usage": .object(["model": .string("earlier-model")]),
            "persisted_turn": .object(["final_assistant_row_id": .number(12)])], admissionID: "old-turn")
        await gate.started()
        #expect(h.model.messages.count == 2)
        let live = h.model.messages.first(where: { $0.id != "12" })
        #expect(live?.text == partial)
        #expect(h.model.streamMessageID == live?.id)
        await gate.finish(.success(snapshot))
        try await h.cleanup()
    }

    @Test func journalCarriesTheCurrentSessionsReplayWatermark() async throws {
        let h = try Harness(); await h.connect()
        var snapshot = try #require(FakeConnection.snapshot().object)
        snapshot["replay_epoch"] = .string("mail-epoch"); snapshot["last_sequence"] = .number(15)
        await h.connection.queue("session.resume", .value(.object(snapshot))); try await h.open()
        h.model.draft = "Question"
        await h.connection.queue("prompt.submit", .failure(.uncertain)); await h.model.send()
        let pending = try #require(h.model.unconfirmedSend?.submission)
        #expect(pending.replayCursor?.epoch == "mail-epoch" && pending.replayCursor?.sequence == 15)
        try await h.open("health")
        h.model.draft = "Another bot"
        await h.connection.queue("prompt.submit", .failure(.uncertain)); await h.model.send()
        #expect(h.model.unconfirmedSend?.submission.replayCursor == nil)
        try await h.cleanup()
    }

    @Test(arguments: [false, true])
    func replayedCompletionDoesNotDuplicateADurableReply(withPartial: Bool) async throws {
        let h = try Harness(); await h.connect()
        let snapshot = FakeConnection.snapshot(messages: [.object([
            "id": .number(12), "role": .string("assistant"), "content": .string("Answer")
        ])])
        await h.connection.queue("session.resume", .value(snapshot)); try await h.open()
        let gate = ReplyGate(); await h.connection.queue("session.resume", .gate(gate))
        if withPartial {
            await h.connection.emit("message.start", admissionID: "same-turn")
            await h.connection.emit("message.delta", payload: ["text": .string("Ans")], admissionID: "same-turn")
        }
        await h.connection.emit("message.complete", payload: ["text": .string("Answer"),
            "usage": .object(["model": .string("actual-model")]),
            "persisted_turn": .object(["final_assistant_row_id": .number(12)])], admissionID: "same-turn")
        await gate.started()
        #expect(h.model.messages.map(\.id) == ["12"])
        #expect(h.model.messages.first?.executedModel == "actual-model")
        await gate.finish(.success(snapshot))
        try await h.cleanup()
    }
}

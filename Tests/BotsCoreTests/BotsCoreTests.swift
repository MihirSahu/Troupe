import XCTest
@testable import BotsCore

actor FakeAPI: HermesAPI {
    struct Call: Sendable { var method: String; var params: [String: JSONValue] }
    var calls: [Call] = []
    var replies: [String: [Result<JSONValue, BotsError>]]
    init(_ replies: [String: [Result<JSONValue, BotsError>]]) { self.replies = replies }
    func rpc(_ method: String, params: [String: JSONValue]) async throws -> JSONValue {
        calls.append(Call(method: method, params: params))
        guard var queue = replies[method], !queue.isEmpty else { throw BotsError.invalidResponse }
        let result = queue.removeFirst(); replies[method] = queue; return try result.get()
    }
    func request(_ path: String, method: String, body: JSONValue?) async throws -> JSONValue {
        let key = method + " " + path
        calls.append(Call(method: key, params: body?.object ?? [:]))
        if var queue = replies[key], !queue.isEmpty {
            let result = queue.removeFirst(); replies[key] = queue
            return try result.get()
        }
        return .object([:])
    }
    func captured() -> [Call] { calls }
}

final class BotsCoreTests: XCTestCase {
    func decode(_ string: String) throws -> JSONValue { try JSONValue.decode(Data(string.utf8)) }
    var bot: Bot { var bot = Bot.samples[4]; bot.canonicalID = "root"; return bot }

    func testJSONRoundTripPreservesUnknownMetadata() throws {
        let source = try decode(#"{"n":1,"extra":{"future":[true,null,"face"]}}"#)
        XCTAssertEqual(try JSONValue.decode(source.data()), source)
    }
    func testAddressPolicyRejectsCredentialAndTransportLeaks() throws {
        for address in ["http://home.example", "https://user:pass@host.example", "https://host.example?token=secret", "https://host.example#fragment", "file:///etc/passwd", "https://"] {
            XCTAssertThrowsError(try AddressPolicy.normalize(address))
        }
        XCTAssertEqual(try AddressPolicy.normalize(" https://host.example/hermes/ ").absoluteString, "https://host.example/hermes")
        XCTAssertEqual(try AddressPolicy.endpoint(URL(string: "https://host.example/hermes")!, "/api/auth/providers").absoluteString, "https://host.example/hermes/api/auth/providers")
        XCTAssertThrowsError(try AddressPolicy.endpoint(URL(string: "https://host.example")!, "//attacker.example"))
    }
    func testRosterSortMetadataAndLineage() throws {
        let bots = try Bot.roster(decode(#"{"profiles":[{"name":"b","display_name":"Bee","canonical_session":{"id":"root","resolved_id":"tip","last_active":5,"preview":"hello"},"ui_meta":{"hermes-bots":{"future":{"a":1}}}},{"name":"a","ui_meta":{"hermes-bots":{"pinned":true,"title":"Pinned"}}}]}"#))
        XCTAssertEqual(bots.map(\.name), ["Pinned", "Bee"])
        XCTAssertEqual(bots[1].resolvedID, "tip")
        XCTAssertEqual(bots[1].metadata["future"]?["a"], .number(1))
        XCTAssertThrowsError(try Bot.roster(decode(#"{"error":"bad"}"#)))
        XCTAssertThrowsError(try Bot.roster(decode(#"{"profiles":[{}]}"#)))
    }
    func testCanonicalUsesExactTitleAndResolvedTip() throws {
        let rows = try decode(#"{"sessions":[{"id":"root","title":"Bot Chat","resolved_id":"tip"}]}"#)
        XCTAssertEqual(try CanonicalChat.resolve(bot: bot, response: rows), "tip")
    }
    func testCanonicalNeverCreatesOnContradictionOrMalformedResponse() throws {
        for source in [#"{"sessions":[]}"#, #"{"sessions":[{"id":"other","title":"Bot Chat"}]}"#, #"{"sessions":[{"id":"root","title":"Bot Chatty"}]}"#, #"{"sessions":[{"id":"root","title":"Bot Chat"},{"id":"two","title":"Bot Chat"}]}"#, #"{}"#] {
            XCTAssertThrowsError(try CanonicalChat.resolve(bot: bot, response: decode(source)))
        }
        var fresh = bot; fresh.canonicalID = nil
        XCTAssertNil(try CanonicalChat.resolve(bot: fresh, response: decode(#"{"sessions":[]}"#)))
    }
    func testNetworkFailureDuringLookupDoesNotCreate() async throws {
        let api = FakeAPI(["session.list": [.failure(.disconnected)]])
        do { _ = try await HermesService(api: api).open(bot); XCTFail("Expected failure") } catch { }
        let calls = await api.captured()
        XCTAssertEqual(calls.map(\.method), ["session.list"])
        XCTAssertEqual(calls.first?.params["profile"], .string(bot.id))
    }
    func testOpenScopesResumeToOwnerAndUsesStoredTip() async throws {
        let api = FakeAPI([
            "session.list": [.success(try decode(#"{"sessions":[{"id":"root","title":"Bot Chat","resolved_id":"tip"}]}"#))],
            "session.resume": [.success(.object(["session_id": .string("tip"), "messages": .array([])]))]
        ])
        _ = try await HermesService(api: api).open(bot)
        let calls = await api.captured()
        XCTAssertEqual(calls.last?.params["session_id"], .string("tip"))
        XCTAssertEqual(calls.last?.params["profile"], .string(bot.id))
        XCTAssertFalse(calls.contains { $0.method == "session.create" })
    }
    func testNewChatResumesStoredKeyInsteadOfRuntimeID() async throws {
        var fresh = bot; fresh.canonicalID = nil
        let api = FakeAPI([
            "session.list": [.success(try decode(#"{"sessions":[]}"#))],
            "session.create": [.success(try decode(#"{"session_id":"runtime-123","stored_session_id":"durable-key"}"#))],
            "session.title": [.success(try decode(#"{"title":"Bot Chat","pending":false}"#))],
            "session.resume": [.success(try decode(#"{"session_id":"runtime-456","session_key":"durable-key","messages":[]}"#))]
        ])
        _ = try await HermesService(api: api).open(fresh)
        let calls = await api.captured()
        XCTAssertEqual(calls.last?.params["session_id"], .string("durable-key"))
        let title = calls.first { $0.method == "session.title" }
        XCTAssertEqual(title?.params["session_id"], .string("runtime-123"))
        XCTAssertEqual(title?.params["profile"], .string(fresh.id))
        XCTAssertEqual(calls.map(\.method), ["session.list", "session.create", "session.title", "session.resume"])
        XCTAssertEqual(calls.filter { $0.method == "session.create" }.count, 1)
    }
    func testPendingCanonicalTitleCannotOpenAnUnregisteredChat() async throws {
        var fresh = bot; fresh.canonicalID = nil
        let api = FakeAPI([
            "session.list": [.success(try decode(#"{"sessions":[]}"#))],
            "session.create": [.success(try decode(#"{"session_id":"runtime","stored_session_id":"stored"}"#))],
            "session.title": [.success(try decode(#"{"title":"Bot Chat","pending":true}"#))],
            "profiles.list": [.success(try decode(#"{"profiles":[]}"#))]
        ])
        do { _ = try await HermesService(api: api).open(fresh); XCTFail("Expected unconfirmed title failure") } catch { }
        let calls = await api.captured()
        XCTAssertFalse(calls.contains { $0.method == "session.resume" })
        XCTAssertEqual(calls.filter { $0.method == "session.create" }.count, 1)
    }
    func testLostPromptAcknowledgementIsNeverRetried() async throws {
        let api = FakeAPI(["prompt.submit": [.failure(.uncertain)]])
        do { _ = try await HermesService(api: api).send(profile: "mail", session: "root", text: "draft only", queued: true); XCTFail("Expected uncertain") } catch { }
        let calls = await api.captured()
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls[0].params["queued"], .bool(true))
        XCTAssertEqual(calls[0].params["profile"], .string("mail"))
    }
    func testAttachmentBoundsRejectBeforeNetworkWrite() async throws {
        let api = FakeAPI([:])
        do { _ = try await HermesService(api: api).attach(profile: "health", session: "one", name: "empty", mime: "text/plain", data: Data()); XCTFail("Expected bounds failure") } catch { }
        let calls = await api.captured(); XCTAssertTrue(calls.isEmpty)
    }
    func testServerDecisionIDsStayDistinctFromApprovalQueueIDs() throws {
        let frame = try decode(#"{"method":"approval","params":{"session_id":"s","request_id":"queue","command":"draft"}}"#)
        let decision = try XCTUnwrap(Decision.parse(frame, profile: "mail", session: "s", serverID: "server-request"))
        XCTAssertEqual(decision.id, "server-request"); XCTAssertEqual(decision.queueID, "queue")
        XCTAssertTrue(decision.isServerRequest)
    }
    func testSlugIsStableAndCannotBecomeAPath() {
        XCTAssertEqual(Bot.slug("Dr Éclair / ../../"), "dr-eclair")
        XCTAssertEqual(Bot.samples.count, 11)
    }
    func testPendingSubmissionSurvivesRestartAndCannotMatchAnOlderRepeatedPrompt() throws {
        let pending = PendingSubmission(text: "draft only", previousMessageIDs: ["old"])
        let restored = try JSONDecoder().decode(PendingSubmission.self, from: JSONEncoder().encode(pending))
        XCTAssertFalse(restored.isConfirmed(in: [ChatMessage(id: "old", role: "user", text: "draft only")]))
        XCTAssertFalse(restored.isConfirmed(in: [ChatMessage(id: "new", role: "assistant", text: "draft only")]))
        XCTAssertTrue(restored.isConfirmed(in: [ChatMessage(id: "new", role: "user", text: "draft only")]))
    }
    func testUntrustedAvatarNumbersCannotTrapAndCASZeroIsPreserved() throws {
        let roster = try Bot.roster(decode(#"{"profiles":[{"name":"mail","last_session":{"last_active":1e200},"ui_meta_revisions":{},"ui_meta":{"hermes-bots":{"title":"  ","personal_bots_shape":1e100}}}]}"#))
        XCTAssertTrue((0..<6).contains(roster[0].shape))
        XCTAssertEqual(roster[0].lastActive, 0)
        XCTAssertEqual(roster[0].name, "mail")
        XCTAssertEqual(roster[0].metadataRevision, 0)
        XCTAssertThrowsError(try Bot.roster(decode(#"{"profiles":[{"name":"mail","ui_meta_revisions":{"hermes-bots":-1}}]}"#)))
    }
}

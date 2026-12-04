import Foundation
import Testing
@testable import BotsCore

@Suite struct ModelRouteTests {
    private let route = ModelRoute(model: "alternate", provider: "subscription")
    private func json(_ text: String) throws -> JSONValue { try JSONValue.decode(Data(text.utf8)) }

    @Test func catalogExcludesUnauthenticatedAndUnavailableRoutes() throws {
        let catalog = try ModelCatalog(json(#"{"providers":[{"slug":"subscription","name":"Subscription","authenticated":true,"models":["alternate","locked","alternate"],"unavailable_models":["locked"]},{"slug":"other","authenticated":false,"models":["paid"]}]}"#))
        #expect(catalog.providers.count == 1)
        #expect(catalog.providers[0].models == ["alternate", "locked"])
        #expect(catalog.contains(route))
        #expect(!catalog.contains(ModelRoute(model: "locked", provider: "subscription")))
        #expect(!catalog.contains(ModelRoute(model: "paid", provider: "other")))
        #expect(throws: BotsError.invalidResponse) { try ModelCatalog(json(#"{"providers":[{"slug":"subscription","authenticated":true,"models":[5]}]}"#)) }
    }

    private func snapshot(_ model: String = "default", revision: Int = 2, generation: Int = 3) -> JSONValue {
        .object(["session_id": .string("chat"), "info": .object(["model": .string(model), "provider": .string("subscription")]),
                 "revision": .number(Double(revision)), "execution_generation": .number(Double(generation)), "running": .bool(false)])
    }
    private var config: JSONValue { .object(["model": .object(["default": .string("default"), "provider": .string("subscription")])]) }
    private var state: ConversationModelState { get throws { try ConversationModelState(snapshot: snapshot(), configuration: config) } }

    @Test func selectionUsesRevisionAndGenerationAndReadsBackTheCommittedRoute() async throws {
        let api = FakeAPI(["session.mutate": [.success(.object([:]))], "session.resume": [.success(snapshot("alternate", revision: 3))], "profiles.describe": [.success(config)]])
        let saved = try await HermesService(api: api).selectModel(profile: "mail", session: "chat", state: state, route: route, requestID: "pick")
        #expect(saved.selection == route)
        let calls = await api.captured()
        #expect(calls.map(\.method) == ["session.mutate", "session.resume", "profiles.describe"])
        #expect(calls[1].params == ["profile": .string("mail"), "session_id": .string("chat"), "omit_messages": .bool(true)])
        #expect(calls[0].params == ["profile": .string("mail"), "session_id": .string("chat"), "request_id": .string("pick"),
            "expected_revision": .number(2), "expected_generation": .number(3), "operation": .string("model"), "payload": route.wire])
    }
    @Test func botDefaultSelectsTheActualOwningProfileRoute() async throws {
        let alternate = try ConversationModelState(snapshot: snapshot("alternate"), configuration: config)
        let api = FakeAPI(["session.mutate": [.success(.object([:]))], "session.resume": [.success(snapshot(revision: 3))], "profiles.describe": [.success(config)]])
        let saved = try await HermesService(api: api).selectModel(profile: "mail", session: "chat", state: alternate, route: nil)
        #expect(saved.selection == nil)
        #expect(await api.captured().first?.params["payload"] == ModelRoute(model: "default", provider: "subscription").wire)
        #expect(await api.captured().allSatisfy { $0.method != "profiles.configure" })
    }
    @Test(arguments: [BotsError.uncertain, .disconnected, .rpc(-32603, "")])
    func lostMutationAcknowledgementIsRecoveredByReadWithoutRepeatingTheWrite(error: BotsError) async throws {
        let api = FakeAPI(["session.mutate": [.failure(error)], "session.resume": [.success(snapshot("alternate", revision: 3))], "profiles.describe": [.success(config)]])
        #expect(try await HermesService(api: api).selectModel(profile: "mail", session: "chat", state: state, route: route).selection == route)
        #expect(await api.captured().filter { $0.method == "session.mutate" }.count == 1)
    }
    @Test func unverifiedMutationDoesNotClaimTheRequestedModelWasSaved() async throws {
        let api = FakeAPI(["session.mutate": [.success(.object([:]))], "session.resume": [.success(snapshot())], "profiles.describe": [.success(config)]])
        await #expect(throws: BotsError.uncertainModelSelection) { try await HermesService(api: api).selectModel(profile: "mail", session: "chat", state: state, route: route) }
    }
    @Test func namedCustomProvidersUseTheCanonicalPickerIdentityForVerification() async throws {
        let selected = ModelRoute(model: "alternate", provider: "local-endpoint")
        var saved = snapshot("alternate", revision: 3).object ?? [:]
        saved["info"] = .object(["model": .string("alternate"), "provider": .string("custom")])
        let api = FakeAPI([
            "session.mutate": [.success(.object([:]))], "session.resume": [.success(.object(saved))],
            "profiles.describe": [.success(config)],
            "model.options": [.success(.object(["model": .string("alternate"), "provider": .string("local-endpoint")]))]
        ])
        let result = try await HermesService(api: api).selectModel(profile: "mail", session: "chat", state: state, route: selected)
        #expect(result.current == selected)
        let read = try #require(await api.captured().last)
        #expect(read.method == "model.options" && read.params["profile"] == .string("mail") && read.params["session_id"] == .string("chat"))
    }
    @Test func canonicalProviderReadCannotMixRoutesFromDifferentModels() async throws {
        var saved = snapshot("alternate", revision: 3).object ?? [:]
        saved["info"] = .object(["model": .string("alternate"), "provider": .string("custom")])
        let api = FakeAPI([
            "session.resume": [.success(.object(saved))], "profiles.describe": [.success(config)],
            "model.options": [.success(.object(["model": .string("newer-pick"), "provider": .string("another-endpoint")]))]
        ])
        await #expect(throws: BotsError.invalidResponse) { try await HermesService(api: api).conversationModel(profile: "mail", session: "chat") }
    }

    @Test func nativeResumeUsesTheOwnersStrictFieldsAfterLegacyFieldsAreRejected() async throws {
        let native: JSONValue = .object(["capabilities": .array([.string("durable-admission-v1")])])
        let api = FakeAPI(["session.resume": [.failure(.rpc(4001, "")), .success(snapshot())], "runtime.describe": [.success(native)]])
        _ = try await HermesService(api: api).resume(profile: "mail", session: "chat")
        let calls = await api.captured()
        #expect(calls.map(\.method) == ["session.resume", "runtime.describe", "session.resume"])
        #expect(calls.last?.params == ["profile": .string("mail"), "session_id": .string("chat"), "omit_messages": .bool(true)])
    }
    @Test func nativeCreationPersistsTheTitleWithoutALegacyTitleWrite() async throws {
        var bot = Bot.samples[4]; bot.canonicalID = nil; bot.resolvedID = nil
        let native: JSONValue = .object(["capabilities": .array([.string("durable-admission-v1")])])
        let api = FakeAPI([
            "session.list": [.success(.object(["sessions": .array([])]))],
            "session.create": [.failure(.rpc(4001, "")), .success(.object(["session_id": .string("chat"), "stored_session_id": .string("chat")]))],
            "runtime.describe": [.success(native), .success(native)],
            "session.resume": [.failure(.rpc(4001, "")), .success(snapshot())]
        ])
        _ = try await HermesService(api: api).open(bot)
        let calls = await api.captured()
        let create = try #require(calls.last(where: { $0.method == "session.create" }))
        #expect(create.params["source"] == .string("gui") && create.params["cols"] == nil)
        #expect(create.params["title"] == .string("Bot Chat") && create.params["follow_profile_config"] == .bool(true))
        #expect(create.params["request_id"]?.string?.isEmpty == false)
        #expect(calls.allSatisfy { $0.method != "session.title" })
    }

    @Test func busySnapshotsCannotWriteAModelChange() async throws {
        var busy = snapshot().object ?? [:]; busy["running"] = .bool(true)
        let state = try ConversationModelState(snapshot: .object(busy), configuration: config)
        let api = FakeAPI([:])
        await #expect(throws: BotsError.modelSelectionBusy) { try await HermesService(api: api).selectModel(profile: "mail", session: "chat", state: state, route: route) }
        #expect(await api.captured().isEmpty)
    }
    @Test func selectionGuardDoesNotGetSilentlyConfirmed() async throws {
        let api = FakeAPI(["session.mutate": [.success(.object(["status": .string("confirmation_required")]))]])
        await #expect(throws: BotsError.modelSelectionConfirmation) { try await HermesService(api: api).selectModel(profile: "mail", session: "chat", state: state, route: route) }
        #expect(await api.captured().count == 1)
    }

    @Test func sendsNeverCarryModelOverrides() async throws {
        let api = FakeAPI(["prompt.submit": [.success(.object([:]))]])
        _ = try await HermesService(api: api).send(profile: "mail", session: "chat", text: "question", queued: true, submissionID: "submission")
        #expect(await api.captured().first?.params == ["profile": .string("mail"), "session_id": .string("chat"), "text": .string("question"), "queued": .bool(true), "submission_id": .string("submission")])
    }

    @Test func unsupportedRuntimeCannotOfferAnOverride() async throws {
        let api = FakeAPI(["runtime.describe": [.success(.object(["capabilities": .array([])]))]])
        await #expect(throws: BotsError.unsupportedModelSelection) { try await HermesService(api: api).modelOptions(profile: "mail", session: "chat") }
        #expect(await api.captured().map(\.method) == ["runtime.describe"])
    }

    @Test(arguments: ["runtime.describe", "model.options"])
    func missingModelSelectionMethodReportsFeatureCompatibility(method: String) async throws {
        var replies: [String: [Result<JSONValue, BotsError>]] = [
            "runtime.describe": [.success(.object(["capabilities": .array([.string("durable-admission-v1")])]))]
        ]
        replies[method] = [.failure(.unsupported)]
        let api = FakeAPI(replies)
        await #expect(throws: BotsError.unsupportedModelSelection) {
            try await HermesService(api: api).modelOptions(profile: "mail", session: "chat")
        }
        #expect(await api.captured().map(\.method) == (method == "runtime.describe" ? [method] : ["runtime.describe", method]))
    }

    @Test func modelSelectionDiscoveryIsHostScopedAndCatalogRemainsProfileScoped() async throws {
        let api = FakeAPI([
            "runtime.describe": [.success(.object(["capabilities": .array([.string("durable-admission-v1")])]))],
            "model.options": [.success(.object(["providers": .array([])]))]
        ])
        _ = try await HermesService(api: api).modelOptions(profile: "mail", session: "chat", refresh: true)
        let calls = await api.captured()
        #expect(calls.count == 2)
        #expect(calls[0].params.isEmpty)
        #expect(calls[1].params == ["profile": .string("mail"), "session_id": .string("chat"),
                                  "explicit_only": .bool(true), "include_unconfigured": .bool(false), "refresh": .bool(true)])
    }

    @Test(arguments: [BotsError.authentication, .disconnected, .rpc(5000, "")])
    func modelSelectionDiscoveryPreservesOtherFailures(error: BotsError) async throws {
        let api = FakeAPI(["runtime.describe": [.failure(error)]])
        await #expect(throws: error) {
            try await HermesService(api: api).modelOptions(profile: "mail", session: "chat")
        }
        #expect(await api.captured().map(\.method) == ["runtime.describe"])
    }

    @Test func journalPreservesOverrideAndCannotConfirmFromRepeatedText() throws {
        let pending = PendingSubmission(text: "same question", previousMessageIDs: [], afterRowID: "1", submissionID: "submission", modelOverride: route, sessionKey: "chat")
        let restored = try JSONDecoder().decode(PendingSubmission.self, from: JSONEncoder().encode(pending))
        #expect(restored == pending)
        #expect(!restored.isConfirmed(in: [ChatMessage(id: "2", role: "user", text: "same question")]))
        let event = try json(#"{"events":[{"type":"message.complete","session_id":"chat","payload":{"persisted_turn":{"complete":true,"submission_id":"submission"}}}]}"#)
        #expect(SubmissionIdentity.confirms(restored, snapshot: .null, events: event))
        let wrongScope = try json(#"{"events":[{"type":"message.complete","session_id":"other-chat","payload":{"persisted_turn":{"complete":true,"submission_id":"submission"}}}]}"#)
        #expect(!SubmissionIdentity.confirms(restored, snapshot: .null, events: wrongScope))
        let legacy = try JSONDecoder().decode(PendingSubmission.self, from: Data(#"{"text":"old","previousMessageIDs":[]}"#.utf8))
        #expect(legacy.modelOverride == nil && legacy.submissionID == nil)
    }

    @Test func executionMetadataSurvivesHistoryRefreshAndOldCachesDecode() throws {
        let executed = ChatMessage(id: "10", role: "assistant", text: "answer", executedModel: "actual-model", executedProvider: "actual-provider")
        let history = ChatMessage(id: "10", role: "assistant", text: "answer").retainingExecution(from: [executed])
        #expect(history == executed)
        #expect(history.displayMessage()?.executedModel == "actual-model")
        #expect(ChatMessage(id: "10", role: "assistant", text: "changed").retainingExecution(from: [executed]).executedModel == nil)
        let old = try JSONDecoder().decode(ChatMessage.self, from: Data(#"{"id":"1","role":"assistant","text":"old"}"#.utf8))
        #expect(old.executedModel == nil)
    }

    @Test func recoveryNegotiatesTheReplayEpochBeforeLookingForCompletion() async throws {
        let pending = PendingSubmission(text: "question", previousMessageIDs: [], submissionID: "submission", modelOverride: route, sessionKey: "chat")
        let gap = try json(#"{"events":[],"replay_epoch":"current-epoch","last_sequence":5,"snapshot_required":true}"#)
        let replay = try json(#"{"events":[{"type":"message.complete","session_id":"chat","payload":{"persisted_turn":{"complete":true,"submission_id":"submission"}}}],"replay_epoch":"current-epoch","snapshot_required":false}"#)
        let api = FakeAPI([
            "session.resume": [.success(try json(#"{"session_id":"runtime","session_key":"chat","messages":[]}"#))],
            "session.events.since": [.success(gap), .success(replay)]
        ])
        let resumed = try await HermesService(api: api).resume(profile: "mail", session: "chat", pending: pending)
        #expect(resumed["delivery_submission_id"] == .string("submission"))
        let reads = await api.captured().filter { $0.method == "session.events.since" }
        #expect(reads.count == 2)
        #expect(reads.last?.params["replay_epoch"] == .string("current-epoch"))
        #expect(reads.last?.params["last_sequence"] == .number(0))
        #expect(await api.captured().allSatisfy { $0.method != "prompt.submit" })
    }

    @Test func recoveryUsesTheSavedCursorAndDoesNotAcceptATruncatedReplay() async throws {
        let cursor = try #require(ReplayCursor(json(#"{"replay_epoch":"epoch","last_sequence":40}"#)))
        let pending = PendingSubmission(text: "question", previousMessageIDs: [], submissionID: "submission", modelOverride: route, sessionKey: "chat", replayCursor: cursor)
        let restored = try JSONDecoder().decode(PendingSubmission.self, from: JSONEncoder().encode(pending))
        #expect(restored.replayCursor == cursor)
        let state = try json(#"{"session_id":"runtime","session_key":"chat","messages":[],"replay_epoch":"epoch","last_sequence":500}"#)
        let truncated = try json(#"{"events":[{"type":"message.complete","session_id":"chat","payload":{"persisted_turn":{"complete":true,"submission_id":"submission"}}}],"replay_epoch":"epoch","snapshot_required":true,"truncated":true}"#)
        let api = FakeAPI(["session.resume": [.success(state)], "session.events.since": [.success(truncated)]])
        let resumed = try await HermesService(api: api).resume(profile: "mail", session: "chat", pending: restored)
        #expect(resumed["delivery_submission_id"] == .null)
        let reads = await api.captured().filter { $0.method == "session.events.since" }
        #expect(reads.count == 1 && reads[0].params["replay_epoch"] == .string("epoch"))
        #expect(reads[0].params["last_sequence"] == .number(40))
    }

    @Test func queuedAdmissionConfirmsDeliveryWithoutReplayingEvents() async throws {
        let pending = PendingSubmission(text: "question", previousMessageIDs: [], submissionID: "submission", modelOverride: route, sessionKey: "chat")
        let state = try json(#"{"session_id":"runtime","session_key":"chat","messages":[],"pending":[{"input_id":"submission","text":"question","ref":{"session_id":"chat"}}]}"#)
        let api = FakeAPI(["session.resume": [.success(state)]])
        let resumed = try await HermesService(api: api).resume(profile: "mail", session: "chat", pending: pending)
        #expect(resumed["delivery_submission_id"] == .string("submission"))
        #expect(await api.captured().count == 1)
    }
}

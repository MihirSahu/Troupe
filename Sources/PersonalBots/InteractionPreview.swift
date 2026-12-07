#if DEBUG
import SwiftUI
import BotsCore

/// UI automation exercises the real navigation with synthetic cached bots.
/// Credentials and transport are synthetic in this launch mode.
struct InteractionPreview: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var model: AppModel
    private let verifyRecovery: Bool
    private let verifyRoutines: Bool
    private let verifyComposer: Bool
    private let verifyCredentials: Bool
    private let verifyChoices: Bool
    private let directory: URL

    init() {
        let verifyRecovery = ProcessInfo.processInfo.arguments.contains("--ui-test-recovery")
        let slowRoutines = ProcessInfo.processInfo.arguments.contains("--ui-test-slow-routines")
        let verifyRoutines = ProcessInfo.processInfo.arguments.contains("--ui-test-routines") || slowRoutines
        let verifyComposer = ProcessInfo.processInfo.arguments.contains("--ui-test-composer")
        let verifyCredentials = ProcessInfo.processInfo.arguments.contains("--ui-test-credentials")
        let verifyChoices = ProcessInfo.processInfo.arguments.contains("--ui-test-choices")
        self.verifyRecovery = verifyRecovery
        self.verifyRoutines = verifyRoutines
        self.verifyComposer = verifyComposer
        self.verifyCredentials = verifyCredentials
        self.verifyChoices = verifyChoices
        let connection = InteractionConnection(verifyRecovery: verifyRecovery, verifyRoutines: verifyRoutines, slowRoutines: slowRoutines, verifyComposer: verifyComposer, verifyCredentials: verifyCredentials, verifyChoices: verifyChoices)
        let storeID = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--ui-test-store-id=") }
            .flatMap { UUID(uuidString: String($0.dropFirst("--ui-test-store-id=".count))) } ?? UUID()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("personal-bots-ui-" + storeID.uuidString)
        self.directory = directory
        if verifyComposer && ProcessInfo.processInfo.arguments.contains("--ui-test-seed-draft") {
            let store = LocalStore(directory: directory)
            store.content.profile = ServerProfile(url: "https://fixture.invalid", username: "fixture")
            if ProcessInfo.processInfo.arguments.contains("--ui-test-pending") {
                store.content.pendingSends[store.key("health")] = PendingSubmission(text: "Saved before relaunch", previousMessageIDs: [], draft: "Saved before relaunch")
            } else { store.content.drafts[store.key("health")] = "Saved before relaunch" }
            do { try store.save() } catch { preconditionFailure("Could not seed isolated composer fixture: \(error)") }
        }
        let model = AppModel(directory: directory, credentials: CredentialAccess(
            load: { _ in nil }, save: { _, _ in }, remove: { _ in }), makeTransport: { _ in connection })
        model.profile = ServerProfile(url: "https://fixture.invalid", username: "fixture")
        if !ProcessInfo.processInfo.arguments.contains("--ui-test-no-consent") {
            do { try model.allowAISharing() }
            catch { preconditionFailure("Could not seed isolated sharing consent: \(error)") }
        }
        if !verifyRecovery && !verifyRoutines && !verifyComposer && !verifyCredentials && !verifyChoices { model.preview() }
        model.bots = model.bots.map { bot in
            var bot = bot
            if bot.id == "health" {
                bot.preview = ProcessInfo.processInfo.arguments.contains("--ui-test-long-table") ? "Long table fixture" : Self.longConversation
            }
            return bot
        }
        if ProcessInfo.processInfo.arguments.contains("--ui-test-reconnecting") {
            model.demo = false; model.connecting = true
        }
        _model = State(initialValue: model)
    }

    var body: some View {
        if ProcessInfo.processInfo.arguments.contains("--ui-test-onboarding") {
            FirstLaunchView(directory: directory) { interactionContent }
        } else { interactionContent }
    }

    private var interactionContent: some View {
        RootView(model: model).task {
            if verifyRecovery || verifyRoutines || verifyComposer || verifyCredentials || verifyChoices { await model.connect(password: "fixture", remember: false) }
        }
        .dynamicTypeSize(ProcessInfo.processInfo.arguments.contains("--ui-test-large-conversation")
                         ? (model.selected == nil ? .large : .accessibility5) : textSize)
        .onChange(of: model.selected?.id) { _, id in
            if model.demo, id == "health", ProcessInfo.processInfo.arguments.contains("--ui-test-long-table") {
                model.messages = [ChatMessage(id: "long-table", role: "assistant", text: Self.longTable)]
            }
        }
    }

    static let markdown = """
    ## Weekly food notes

    **[Read the source](https://example.com/notes)** for details.

    | Food | Amount | Note |
    | :--- | :---: | ---: |
    | **Yogurt** | 1 | [Confirmed](https://example.com/entry) |
    | | 2 | Not logged |

    1. Keep confirmed entries.
    2. Missing logs mean unknown intake.

    > This is synthetic preview data.

    ```text
    No food records are created by this preview.
    ```
    """

    static let longTable = """
    Synthetic meal notes for layout testing.

    | Date | Food and drink recorded |
    | :--- | :--- |
    | Oct 21–23 | No confirmed intake recorded |
    | Oct 24–26 | No intake records found |
    | Oct 27 | **Breakfast:** oats; fruit and tea. **Lunch:** chickpea salad and sourdough toast from the picnic basket. **After lunch:** a pear and almonds. **Evening snack:** crackers and hummus. |
    | Oct 28 | No intake record found |
    | Oct 29 | **Breakfast:** scrambled eggs and toast. **Lunch:** roasted vegetable soup with a side salad. **After lunch:** grapes. **Snack:** apple slices with nut butter. **Evening snack:** popcorn. |
    | Oct 30 | **Breakfast:** a berry smoothie and granola. **Lunch:** tomato pasta with fresh basil. **Dinner:** baked potatoes and steamed vegetables. |
    | Nov 1 | **Breakfast:** pancakes and blueberries. **Lunch:** lentil stew and a bread roll. |
    | Nov 3 | An orange and a handful of walnuts. |

    End of table fixture.
    """

    static let longConversation = markdown + String(repeating: "\n\nA saved conversation stays readable while Hermes reconnects. You can keep drafting and return to your bot list.", count: 7) + "\n\nLatest fixture message."
}

private actor InteractionConnection: HermesConnection {
    nonisolated let events: AsyncStream<JSONValue>
    private let emitter: AsyncStream<JSONValue>.Continuation
    private let verifyRecovery: Bool
    private let verifyRoutines: Bool
    private let slowRoutines: Bool
    private let verifyComposer: Bool
    private let verifyCredentials: Bool
    private let verifyChoices: Bool
    private var choiceAnswers: [String: JSONValue] = [:]
    private var credentialStep = 0
    private var resumeCount = 0
    private var routineCount = 0

    init(verifyRecovery: Bool, verifyRoutines: Bool, slowRoutines: Bool, verifyComposer: Bool, verifyCredentials: Bool, verifyChoices: Bool) {
        let pair = AsyncStream<JSONValue>.makeStream()
        events = pair.stream; emitter = pair.continuation
        self.verifyRecovery = verifyRecovery; self.verifyRoutines = verifyRoutines
        self.slowRoutines = slowRoutines
        self.verifyComposer = verifyComposer
        self.verifyCredentials = verifyCredentials
        self.verifyChoices = verifyChoices
    }
    func connect(username: String, password: String) throws {
        guard verifyRecovery || verifyRoutines || verifyComposer || verifyCredentials || verifyChoices else { throw BotsError.unsupported }
    }
    func disconnect() { }
    func forget() { emitter.finish() }
    func answerServerRequest(id: String, result: JSONValue) throws {
        guard verifyCredentials, id == "fixture-input-\(credentialStep)", let value = result["value"].string else { throw BotsError.unsupported }
        // Synthetic input is discarded; only the request phase is retained.
        credentialStep = value.isEmpty ? 2 : credentialStep + 1
        emitter.yield(.object(["method": .string("event"), "params": .object([
            "type": .string("request.cancel"), "session_id": .string("health-runtime"),
            "profile": .string("health"), "payload": .object(["id": .string(id)])
        ])]))
        if credentialStep < 2 { emitter.yield(credentialRequest) }
    }
    private var credentialRequest: JSONValue {
        .object(["id": .string("fixture-input-\(credentialStep)"), "method": .string("secret"), "params": .object([
            "profile": .string("health"), "session_id": .string("health-runtime"),
            "prompt": .string(credentialStep == 0 ? "Username for https://example.com" : "Password for https://example.com"),
            "metadata": .object(["purpose": .string("browser-input"), "origin": .string("https://example.com")])
        ])])
    }
    private var choiceRequest: JSONValue {
        let questions: [JSONValue] = [
            .object(["qid": .string("q0"), "question": .string("Which area?"),
                     "choices": .array([.string("Oak Park (Recommended)"), .string("Riverside"), .string("Evanston")]), "multi_select": .bool(false)]),
            .object(["qid": .string("q1"), "question": .string("Which features matter?"),
                     "choices": .array([.string("Parking"), .string("Transit"), .string("Garden")]), "multi_select": .bool(true)]),
            .object(["qid": .string("q2"), "question": .string("Anything else?"), "choices": .null, "multi_select": .bool(false)])
        ]
        return .object(["id": .string("fixture-choices"), "method": .string("clarify"), "params": .object([
            "profile": .string("health"), "session_id": .string("health-runtime"),
            "questions": .array(questions), "answers": .object(choiceAnswers)
        ])])
    }
    private var validChoiceAnswers: Bool {
        guard let text = choiceAnswers["q1"]?.string,
              let multi = try? JSONValue.decode(Data(text.utf8)) else { return false }
        return choiceAnswers["q0"] == .string("Oak Park (Recommended)")
            && multi == .array([.string("Parking"), .string("Transit"), .string("Quiet street")])
            && choiceAnswers["q2"] == .string("Near the train")
    }
    private var conversationRoute = ModelRoute(model: "fixture-default", provider: "fixture-provider")
    private var modelRevision = 0
    /// Messages sent during `--ui-test-working-after-send`, returned by later
    /// resumes the way Hermes history includes a submitted prompt.
    private var submitted: [JSONValue] = []
    func declineServerRequest(id: String, method: String) { }
    func request(_ path: String, method: String, body: JSONValue?) async throws -> JSONValue {
        guard verifyRoutines, path == "/api/cron/jobs?profile=health", method == "GET", body == nil else { throw BotsError.unsupported }
        routineCount += 1
        try await Task.sleep(for: slowRoutines ? .seconds(30) : .milliseconds(300))
        if routineCount == 1 { throw BotsError.http(503) }
        return .array([.object(["id": .string("weekly"), "name": .string("Saturday health review"),
                               "schedule": .string("0 10 * * 6"), "enabled": .bool(true)])])
    }
    func rpc(_ method: String, params: [String: JSONValue]) async throws -> JSONValue {
        switch method {
        case "runtime.describe":
            return .object(["capabilities": .array([.string("durable-admission-v1")])])
        case "model.options":
            if ProcessInfo.processInfo.arguments.contains("--ui-test-slow-model-options") {
                try await Task.sleep(for: .seconds(10))
            }
            return .object(["model": .string("fixture-default"), "providers": .array([
                .object(["slug": .string("fixture-provider"), "name": .string("Fixture provider"), "authenticated": .bool(true),
                    "models": .array([.string("fixture-default"), .string("fixture-alternate"), .string("fixture-unavailable")]), "unavailable_models": .array([.string("fixture-unavailable")])]),
                .object(["slug": .string("unconfigured"), "authenticated": .bool(false), "models": .array([.string("unconfigured-model")])])
            ])])
        case "profiles.list":
            return .object(["profiles": .array([.object([
                "name": .string("health"), "canonical_session": .object(["id": .string("health-root")])
            ])])])
        case "session.list":
            return .object(["sessions": .array([.object(["id": .string("health-root"), "title": .string("Bot Chat")])])])
        case "session.resume":
            resumeCount += 1
            if verifyRecovery && resumeCount == 1 { throw BotsError.disconnected }
            // A cancelled SwiftUI task must cancel this request, just like a
            // real transport. A task keyed by !loadingChat can never finish it.
            try await Task.sleep(for: .milliseconds(500))
            if verifyChoices {
                let finished = choiceAnswers.count == 3
                let messages: [JSONValue] = finished ? [.object(["id": .string("choice-result"), "role": .string("assistant"),
                    "text": .string(validChoiceAnswers ? "Choice answers received." : "Unexpected choice answers.")])] : []
                return .object(["session_id": .string("health-runtime"), "session_key": .string("health-root"),
                    "running": .bool(!finished), "messages": .array(messages), "open_requests": .array(finished ? [] : [choiceRequest])])
            }
            if verifyCredentials {
                return .object(["session_id": .string("health-runtime"), "session_key": .string("health-root"),
                    "running": .bool(credentialStep < 2), "messages": .array([]),
                    "open_requests": .array(credentialStep < 2 ? [credentialRequest] : [])])
            }
            if verifyComposer {
                let args = ProcessInfo.processInfo.arguments
                let messages: [JSONValue] = (args.contains("--ui-test-long-reply") ? [
                    .object(["id": .string("long-reply"), "role": .string("assistant"), "text": .string(
                        String(repeating: "A long response must be visible immediately after entering the conversation.\n\n", count: 100)
                            + "End of long reply fixture.")])
                ] : []) + submitted
                return .object(["session_id": .string(params["source"] == nil ? "health-root" : "health-runtime"), "session_key": .string("health-root"),
                    "running": .bool(args.contains("--ui-test-thinking") || !submitted.isEmpty), "revision": .number(Double(modelRevision)), "execution_generation": .number(0),
                    "info": .object(["model": .string(conversationRoute.model), "provider": .string(conversationRoute.provider)]), "messages": .array(messages)])
            }
            return .object(["session_id": .string("health-runtime"), "session_key": .string("health-root"),
                            "messages": .array([.object(["id": .string("recovered"), "role": .string("assistant"),
                                                        "text": .string("Recovered without replaying.")])])])
        case "clarify.lock":
            guard verifyChoices, params["request_id"] == .string("fixture-choices"), params["profile"] == .string("health"),
                  params["session_id"] == nil, let qid = params["question_id"]?.string,
                  ["q0", "q1", "q2"].contains(qid), let answer = params["answer"]?.string else { throw BotsError.invalidResponse }
            choiceAnswers[qid] = .string(answer)
            return .object(["status": .string("ok"), "remaining": .array(["q0", "q1", "q2"].filter { choiceAnswers[$0] == nil }.map(JSONValue.string))])
        case "profiles.describe":
            return .object(["description": .string("Your personal health bot"), "soul": .string("Use confirmed health records."),
                "model": .object(["default": .string("fixture-default"), "provider": .string("fixture-provider")])])
        case "session.mutate":
            guard verifyComposer, params["operation"] == .string("model"),
                  params["expected_revision"] == .number(Double(modelRevision)),
                  let name = params["payload"]?["model"].string,
                  ["fixture-default", "fixture-alternate"].contains(name),
                  params["payload"]?["provider"] == .string("fixture-provider") else { throw BotsError.invalidResponse }
            conversationRoute = ModelRoute(model: name, provider: "fixture-provider"); modelRevision += 1
            return .object(["session_id": .string("health-root"), "operation": .string("model")])
        case "prompt.submit":
            guard verifyComposer else { throw BotsError.unsupported }
            guard params["model_override"] == nil else { throw BotsError.invalidResponse }
            if ProcessInfo.processInfo.arguments.contains("--ui-test-working-after-send") {
                // Keep the bot working after a send, with the prompt in history.
                submitted.append(.object(["id": .string("fixture-sent-\(submitted.count + 1)"), "role": .string("user"),
                                          "text": params["text"] ?? .string("")]))
                return .object([:])
            }
            emitter.yield(.object(["method": .string("event"), "params": .object([
                "type": .string("session.idle"), "session_id": .string("health-runtime"), "profile": .string("health"), "payload": .object([:])])]))
            return .object([:])
        default: throw BotsError.unsupported
        }
    }
}
#endif

import Foundation
import Testing
@testable import BotsCore

struct ClarificationChoiceTests {
    @Test func `native gateway prompt snapshots retain clarification choices`() throws {
        let snapshot: JSONValue = .object(["execution_generation": .number(7), "prompts": .array([
            .object(["kind": .string("clarify"), "prompt_id": .string("native-question"),
                "execution_generation": .number(7), "question": .string("Which target?"),
                "choices": .array([.string("staging"), .string("production")]), "multi_select": .bool(false)])
        ])])
        let parsed = try #require(Decision.snapshot(snapshot, profile: "mail", session: "runtime").first)
        #expect(parsed.id == "native-question" && parsed.choices == ["staging", "production"])
        #expect(parsed.executionGeneration == 7 && !parsed.isServerRequest)
    }

    private func nativeSnapshot(kind: String = "clarify") -> JSONValue {
        .object(["execution_generation": .number(7), "prompts": .array([
            .object(["kind": .string(kind), "prompt_id": .string("native-question"),
                "execution_generation": .number(7), "question": .string("Which target?"),
                "command": .string("Review this action"),
                "choices": .array((kind == "approval" ? ["once", "deny", "always"] : ["staging", "production"]).map(JSONValue.string)),
                "multi_select": .bool(false)])
        ])])
    }

    @Test(arguments: ["clarify", "approval"])
    func `native responses use the owning prompt and generation without legacy fields`(_ kind: String) async throws {
        let decision = try #require(Decision.snapshot(nativeSnapshot(kind: kind), profile: "mail", session: "runtime").first)
        let method = kind + ".respond"
        let api = FakeAPI([method: [.success(.object(["status": .string("resolved"), "prompt_id": .string(decision.id)]))]])
        try await HermesService(api: api).respondToNativePrompt(decision, answer: kind == "approval" ? "deny" : "staging")
        let call = try #require(await api.captured().first)
        #expect(call.method == method)
        #expect(Set(call.params.keys) == ["profile", "session_id", "execution_generation", "prompt_id", kind == "approval" ? "choice" : "answer"])
        #expect(call.params["execution_generation"] == .integer(7) && call.params["prompt_id"] == .string(decision.id))
        #expect(call.params["profile"] == .string("mail") && call.params["session_id"] == .string("runtime"))
    }

    @Test(arguments: [JSONValue.null, .string("7"), .number(-1), .number(6), .number(7.5)])
    func `malformed or stale native generations cannot become answerable cards`(_ generation: JSONValue) throws {
        var state = try #require(nativeSnapshot().object)
        var row = try #require(state["prompts"]?.array?.first?.object)
        row["execution_generation"] = generation; state["prompts"] = .array([.object(row)])
        #expect(throws: BotsError.invalidResponse) { try Decision.snapshot(.object(state), profile: "mail", session: "runtime") }
    }

    @Test func `native prompts cannot cross profiles or duplicate their identity`() throws {
        for key in ["profile", "session_id"] {
            var state = try #require(nativeSnapshot().object)
            var row = try #require(state["prompts"]?.array?.first?.object)
            row[key] = .string("another-owner"); state["prompts"] = .array([.object(row)])
            #expect(throws: BotsError.invalidResponse) { try Decision.snapshot(.object(state), profile: "mail", session: "runtime") }
        }
        var state = try #require(nativeSnapshot().object)
        let row = try #require(state["prompts"]?.array?.first)
        state["prompts"] = .array([row, row])
        #expect(throws: BotsError.invalidResponse) { try Decision.snapshot(.object(state), profile: "mail", session: "runtime") }
    }

    @Test func `native responses never grant a broader approval`() async throws {
        let decision = try #require(Decision.snapshot(nativeSnapshot(kind: "approval"), profile: "mail", session: "runtime").first)
        let api = FakeAPI([:])
        await #expect(throws: BotsError.invalidResponse) { try await HermesService(api: api).respondToNativePrompt(decision, answer: "always") }
        #expect(await api.captured().isEmpty)
    }

    @Test func `native internal errors and malformed acknowledgements remain uncertain`() async throws {
        let decision = try #require(Decision.snapshot(nativeSnapshot(), profile: "mail", session: "runtime").first)
        for result: Result<JSONValue, BotsError> in [.failure(.rpc(-32603, "")), .success(.object([:])),
            .success(.object(["status": .string("resolved"), "prompt_id": .string("another-question")]))] {
            let api = FakeAPI(["clarify.respond": [result]])
            await #expect(throws: BotsError.uncertain) { try await HermesService(api: api).respondToNativePrompt(decision, answer: "staging") }
            #expect(await api.captured().count == 1)
        }
    }

    private func frame(questions: [JSONValue]? = nil, choices: JSONValue = .array([.string("First (Recommended)"), .string("Second")]), multi: JSONValue = .bool(false), answers: [String: JSONValue] = [:]) -> JSONValue {
        var params: [String: JSONValue] = ["session_id": .string("runtime"), "profile": .string("mail"),
            "question": .string("Which area?"), "choices": choices, "multi_select": multi]
        if let questions {
            params = ["session_id": .string("runtime"), "profile": .string("mail"),
                      "questions": .array(questions), "answers": .object(answers)]
        }
        return .object(["id": .string("srq-choice"), "method": .string("clarify"), "params": .object(params)])
    }
    private func question(_ id: String, choices: [String], multi: Bool = false) -> JSONValue {
        .object(["qid": .string(id), "question": .string("Question \(id)"),
                 "choices": .array(choices.map(JSONValue.string)), "multi_select": .bool(multi)])
    }
    private func decision(_ frame: JSONValue) throws -> Decision {
        try #require(Decision.parse(frame, profile: "mail", session: "runtime", serverID: "srq-choice"))
    }

    @Test func `live and recovered questions retain their choices and selection mode`() throws {
        let request = frame(questions: [question("q0", choices: ["A", "B"], multi: true)])
        let parsed = try decision(request)
        #expect(parsed.questionID == "q0" && parsed.choices == ["A", "B"] && parsed.multiSelect)
        #expect(try Decision.snapshot(.object(["open_requests": .array([request])]), profile: "mail", session: "runtime") == [parsed])
    }

    @Test(arguments: [JSONValue.string("A"), .null, .string("")])
    func `a locked or skipped question advances to the next questions own choices`(_ locked: JSONValue) throws {
        let request = frame(questions: [question("q0", choices: ["A", "B"]), question("q1", choices: ["C", "D"], multi: true)], answers: ["q0": locked])
        let parsed = try decision(request)
        #expect(parsed.questionID == "q1" && parsed.choices == ["C", "D"] && parsed.multiSelect)
        let done = frame(questions: [question("q0", choices: ["A"])], answers: ["q0": locked])
        #expect(Decision.parse(done, profile: "mail", session: "runtime", serverID: "srq-choice") == nil)
    }

    @Test func `legacy single questions retain options and free text stays free text`() throws {
        let parsed = try decision(frame())
        #expect(parsed.questionID == nil && parsed.choices == ["First (Recommended)", "Second"] && !parsed.multiSelect)
        let free = try decision(frame(choices: .null, multi: .bool(true)))
        #expect(free.choices.isEmpty && !free.multiSelect)
    }

    @Test(arguments: [JSONValue.string("not an array"), .array([.number(1)]), .array([.string(" ")])])
    func `malformed choices cannot silently become a free text request`(_ choices: JSONValue) throws {
        let request = frame(choices: choices)
        #expect(Decision.parse(request, profile: "mail", session: "runtime", serverID: "srq-choice") == nil)
        #expect(throws: BotsError.invalidResponse) {
            try Decision.snapshot(.object(["open_requests": .array([request])]), profile: "mail", session: "runtime")
        }
    }

    @Test func `malformed selection flags fail while credentials remain separate`() throws {
        #expect(Decision.parse(frame(multi: .string("true")), profile: "mail", session: "runtime", serverID: "srq-choice") == nil)
        var request = frame().object!
        request["method"] = .string("secret")
        let parsed = try decision(.object(request))
        #expect(parsed.isSensitive && parsed.choices.isEmpty && !parsed.multiSelect)
    }

    @Test func `single choice changes replace the pick and require an explicit answer`() throws {
        let d = try decision(frame())
        var answer = ClarificationAnswer()
        #expect(try answer.wireAnswer(for: d) == nil)
        answer.toggleChoice(0, for: d)
        #expect(try answer.wireAnswer(for: d) == "First (Recommended)")
        answer.toggleChoice(1, for: d)
        #expect(answer.selectedIndices == [1])
        #expect(try answer.wireAnswer(for: d) == "Second")
        answer.toggleOther(for: d)
        #expect(answer.selectedIndices.isEmpty && answer.otherSelected)
        #expect(try answer.wireAnswer(for: d) == nil)
        answer.otherText = "  Custom area  "
        #expect(try answer.wireAnswer(for: d) == "Custom area")
        answer.toggleChoice(0, for: d)
        #expect(!answer.otherSelected)
        #expect(try answer.wireAnswer(for: d) == "First (Recommended)")
    }

    @Test func `multi selection uses JSON with stable option order and escaped Other text`() throws {
        let d = try decision(frame(multi: .bool(true)))
        var answer = ClarificationAnswer()
        answer.toggleChoice(1, for: d); answer.toggleChoice(0, for: d)
        answer.toggleOther(for: d)
        #expect(try answer.wireAnswer(for: d) == nil)
        answer.otherText = "Near \"the park\"\n— 雪"
        let encoded = try answer.wireAnswer(for: d)
        let wire = try #require(encoded)
        #expect(try JSONValue.decode(Data(wire.utf8)) == .array([.string("First (Recommended)"), .string("Second"), .string(answer.otherText)]))
        answer.toggleChoice(0, for: d)
        #expect(answer.selectedIndices == [1])
        answer.toggleOther(for: d)
        let remaining = try answer.wireAnswer(for: d)
        let remainingWire = try #require(remaining)
        #expect(try JSONValue.decode(Data(remainingWire.utf8)) == .array([.string("Second")]))
    }

    @Test func `stale or contradictory selections cannot be submitted`() throws {
        let d = try decision(frame())
        var answer = ClarificationAnswer()
        answer.selectedIndices = [9]
        #expect(try answer.wireAnswer(for: d) == nil)
        answer.selectedIndices = [0, 1]
        #expect(try answer.wireAnswer(for: d) == nil)
        answer.selectedIndices = [0]; answer.otherSelected = true; answer.otherText = "Custom"
        #expect(try answer.wireAnswer(for: d) == nil)
    }
}

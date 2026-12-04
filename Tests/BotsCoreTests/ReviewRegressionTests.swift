import Foundation
import Testing
@testable import BotsCore

struct WireReviewTests {
    @Test(arguments: [("Photo", "image/jpeg", "Photo.jpg"), ("Photo.bin", "image/png", "Photo.bin.png"),
                      ("Photo.JPEG", "image/jpeg", "Photo.JPEG"), ("Report", "application/pdf", "Report")])
    func `recognized image uploads keep an image extension without changing document uploads`(_ name: String, _ mime: String, _ uploaded: String) async throws {
        let api = FakeAPI(["file.attach": [.success(.object(["ref_text": .string("@file:/opt/data/profiles/health/attachments/" + uploaded)]))]])
        _ = try await HermesService(api: api).attach(profile: "health", session: "root", name: name, mime: mime, data: Data([1]))
        let calls = await api.captured()
        #expect(calls.count == 1)
        #expect(calls.first?.method == "file.attach")
        #expect(calls.first?.params["name"] == .string(uploaded))
        #expect(calls.first?.params["data_url"] == .string("data:\(mime);base64,AQ=="))
    }

    @Test(arguments: [
        (#"{"ref_path":"/tmp/Receipt October.jpg"}"#, "@file:`/tmp/Receipt October.jpg`"),
        (#"{"path":"/tmp/report[1].pdf"}"#, "@file:`/tmp/report[1].pdf`"),
        (#"{"path":"/tmp/plain.pdf"}"#, "@file:/tmp/plain.pdf"),
        (#"{"path":"/tmp/it's `odd`.pdf"}"#, "@file:\"/tmp/it's `odd`.pdf\""),
        (#"{"ref_text":"  @file:`/tmp/Receipt October.jpg`  ","path":"/tmp/other.jpg"}"#, "@file:`/tmp/Receipt October.jpg`"),
        (#"{"ref_text":"","ref_path":"/tmp/report.pdf"}"#, "@file:/tmp/report.pdf"),
        (#"{"ref_text":"invalid reference","ref_path":"/tmp/report.pdf","path":"/tmp/other.pdf"}"#, "@file:/tmp/report.pdf")
    ])
    func `attachment references preserve the full path in submitted prompts`(_ json: String, _ expected: String) async throws {
        let api = FakeAPI(["file.attach": [.success(try JSONValue.decode(Data(json.utf8)))], "prompt.submit": [.success(.object([:]))]])
        let service = HermesService(api: api)
        let reference = try await service.attach(profile: "mail", session: "root", name: "report.pdf", mime: "application/pdf", data: Data([1]))
        _ = try await service.send(profile: "mail", session: "root", text: "Read this file\n" + reference, queued: false)
        #expect(reference == expected)
        #expect(await api.captured().last?.params["text"] == .string("Read this file\n" + expected))
    }

    @Test func `routine inspection uses read-only requests scoped to its owner`() async throws {
        let listPath = "GET /api/cron/jobs?profile=mail%2Ftest"
        let runsPath = "GET /api/cron/jobs/one%2F%2E%2E%2Ftwo/runs?profile=mail%2Ftest&limit=20"
        let response = try JSONValue.decode(Data(#"{"jobs":[{"id":"one/../two","name":"Review","schedule":{"display":"Custom schedule"},"paused":true}]}"#.utf8))
        let api = FakeAPI([listPath: [.success(response)], runsPath: [.success(.object(["runs": .array([])]))]])
        let service = HermesService(api: api)
        let routine = try #require(try await service.routines(profile: "mail/test").first)
        #expect(routine.schedule == "Custom schedule")
        #expect(!routine.enabled)
        let result = try await service.runs(profile: "mail/test", routine: routine)
        #expect(result["runs"] == .array([]))
        let calls = await api.captured()
        #expect(calls.map(\.method) == [listPath, runsPath])
        #expect(calls.allSatisfy { $0.params.isEmpty })
    }

    @Test(arguments: [#"{}"#, #"{"ref_text":""}"#, #"{"ref_text":"@file:","path":" "}"#, #"{"ref_text":"not a file"}"#])
    func `missing attachment references fail instead of staging an unusable chip`(_ json: String) async throws {
        let api = FakeAPI(["file.attach": [.success(try JSONValue.decode(Data(json.utf8)))]])
        do {
            _ = try await HermesService(api: api).attach(profile: "mail", session: "root", name: "report.pdf", mime: "application/pdf", data: Data([1]))
            Issue.record("Missing reference was accepted")
        } catch { #expect(error as? BotsError == .invalidResponse) }
    }

    @Test func `legacy journals without a matching baseline stay uncertain`() throws {
        let old = Data(#"{"text":"Check in","previousMessageIDs":["optimistic-first"]}"#.utf8)
        let pending = try JSONDecoder().decode(PendingSubmission.self, from: old)
        #expect(!pending.isConfirmed(in: [ChatMessage(id: "server-first", role: "user", text: "Check in")]))
    }

    @Test func `repeated prompt confirmation baseline survives restart and ID replacement`() throws {
        let pending = PendingSubmission(text: "Check in", previousMessageIDs: ["optimistic-first"], previousMatchingUserCount: 1)
        let restored = try JSONDecoder().decode(PendingSubmission.self, from: JSONEncoder().encode(pending))
        let earlier = ChatMessage(id: "server-first", role: "user", text: "Check in")
        #expect(!restored.isConfirmed(in: [earlier]))
        #expect(restored.isConfirmed(in: [earlier, ChatMessage(id: "server-second", role: "user", text: "Check in")]))
    }

    @Test func `unknown 64 bit integer metadata survives decode and encode exactly`() throws {
        let input = Data(#"{"large":9007199254740993,"unsigned":18446744073709551615,"nested":{"negative":-9007199254740993}}"#.utf8)
        let value = try JSONValue.decode(input)
        let output = try value.data()
        let encoded = try #require(String(data: output, encoding: .utf8))
        #expect(encoded.contains("9007199254740993"))
        #expect(encoded.contains("18446744073709551615"))
        #expect(try JSONValue.decode(output) == value)
        let history = try ChatMessage.history(.object(["messages": .array([.object(["row_id": value["large"], "text": .string("hello")])])]))
        #expect(history.first?.id == "9007199254740993")
    }

    @Test func `existing pending send journals still decode after adding draft metadata`() throws {
        let old = Data(#"{"text":"pending message","previousMessageIDs":["old"]}"#.utf8)
        let pending = try JSONDecoder().decode(PendingSubmission.self, from: old)
        #expect(pending.draft == nil); #expect(pending.attachmentIDs.isEmpty)
        #expect(!pending.isConfirmed(in: [ChatMessage(id: "old", role: "user", text: "pending message")]))
    }

    @Test func `IPv6 loopback works without allowing external HTTP`() throws {
        #expect(try AddressPolicy.normalize("http://[::1]:9119", allowingHTTPHosts: ["[::1]"]).scheme == "http")
        #expect(throws: BotsError.self) { try AddressPolicy.normalize("http://[2001:db8::1]:9119") }
    }

    @Test(arguments: [
        "http://hermes.example.test:9119",
        "http://HERMES.EXAMPLE.TEST:9119/"
    ])
    func `HTTP permits the exact private host and normalizes its ATS hostname`(_ address: String) throws {
        let expected = "http://hermes.example.test:9119"
        let url = try AddressPolicy.normalize(address, allowingHTTPHosts: ["hermes.example.test"])
        #expect(url.absoluteString == expected)
        #expect(try AddressPolicy.endpoint(url, "/api/auth/providers").absoluteString == expected + "/api/auth/providers")
    }

    @Test(arguments: [
        "http://other.example.test:9119",
        "http://hermes.example.test.evil.example:9119",
        "http://sub.hermes.example.test:9119",
        "http://hermes.example.test.:9119",
        "http://100.64.0.10:9119",
        "http://192.168.1.10:9119",
        "http://admin:password@hermes.example.test:9119",
        "http://hermes.example.test:9119?token=fixture"
    ])
    func `the private-host exception does not permit other HTTP destinations or URL credentials`(_ address: String) {
        #expect(throws: BotsError.self) { try AddressPolicy.normalize(address, allowingHTTPHosts: ["hermes.example.test"]) }
    }

    @Test(arguments: ["http://hermes.example.test:9119", "http://localhost:9119", "http://127.0.0.1:9119", "http://[::1]:9119"])
    func `public policy rejects every HTTP destination including private and loopback hosts`(_ address: String) {
        #expect(throws: BotsError.invalidAddress) { try AddressPolicy.normalize(address, allowingHTTPHosts: []) }
        #expect(AddressPolicy.developmentHTTPHosts.isEmpty)
        #expect(throws: BotsError.invalidAddress) { try AddressPolicy.normalize(address) }
    }

    @Test(arguments: ["qid", "question_id", "id"])
    func `batch questions retain their gateway identity and skip locked answers`(_ field: String) throws {
        let questions: [JSONValue] = [
            .object([field: .string("q1"), "question": .string("First question")]),
            .object([field: .string("q2"), "question": .string("Second question")])
        ]
        let value = JSONValue.object(["type": .string("clarify"), "request_id": .string("request"), "questions": .array(questions), "answers": .object(["q1": .string("Already locked")])])
        let decision = try #require(Decision.parse(value, profile: "mail", session: "root"))
        #expect(decision.questionID == "q2"); #expect(decision.prompt == "Second question")
    }

    @Test func `unaddressable batches cannot fall back to a whole request answer`() {
        let value = JSONValue.object(["type": .string("clarify"), "request_id": .string("request"), "question": .string("Fallback would cancel the batch"), "questions": .array([.object(["question": .string("Missing qid")])])])
        #expect(Decision.parse(value, profile: "mail", session: "root") == nil)
    }

    @Test(arguments: [
        #"{"open_requests":{}}"#,
        #"{"open_requests":[null]}"#,
        #"{"pending_approval":"invalid"}"#,
        #"{"pending_clarify":{"request_id":"r","questions":{}}}"#,
        #"{"open_requests":[{"id":"r","method":"clarify","params":{"questions":[{"question":"Missing identity"}]}}]}"#,
        #"{"open_requests":[{"id":"r","method":"clarify","params":{"questions":[{"qid":"q","question":"Question"}],"answers":[]}}]}"#
    ])
    func `malformed decision snapshots fail instead of looking resolved`(_ json: String) throws {
        let value = try JSONValue.decode(Data(json.utf8))
        #expect(throws: BotsError.self) { try Decision.snapshot(value, profile: "mail", session: "root") }
    }

    @Test func `a fully answered batch is a valid completed snapshot`() throws {
        let value = try JSONValue.decode(Data(#"{"open_requests":[{"id":"r","method":"clarify","params":{"questions":[{"qid":"q","question":"Question"}],"answers":{"q":"Already answered"}}}]}"#.utf8))
        #expect(try Decision.snapshot(value, profile: "mail", session: "root").isEmpty)
    }

    @Test(arguments: ["null", "[]", "{}", #"{"description":"Mission"}"#, #"{"description":"Mission","soul":false}"#])
    func `missing or malformed bot details are not interpreted as empty instructions`(_ json: String) async throws {
        let api = FakeAPI(["profiles.describe": [.success(try JSONValue.decode(Data(json.utf8)))]])
        do {
            _ = try await HermesService(api: api).details(Bot.samples[4])
            Issue.record("Malformed bot details were accepted")
        } catch { #expect(error as? BotsError == .invalidResponse) }
        #expect(await api.captured().map(\.method) == ["profiles.describe"])
    }

}

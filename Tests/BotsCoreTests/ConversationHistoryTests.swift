import Foundation
import Testing
@testable import BotsCore

struct ConversationHistoryTests {
    @Test func `native fallback keeps history bounded and retains native control state`() async throws {
        let path = "GET /api/sessions/root/messages?profile=mail&limit=100&offset=0&order=latest&include_compacted=true&inline_images=false"
        let page: JSONValue = .object(["profile": .string("mail"), "messages": .array([]),
            "pagination": .object(["limit": .number(100), "offset": .number(0)])])
        let prompt: JSONValue = .object(["kind": .string("clarify"), "prompt_id": .string("question"),
            "execution_generation": .number(7), "question": .string("Which option?"), "choices": .array([])])
        let snapshot: JSONValue = .object(["session_id": .string("runtime"), "stored_session_id": .string("root"),
            "messages_omitted": .bool(true), "execution_generation": .number(7), "prompts": .array([prompt])])
        let api = FakeAPI(["session.resume": [.failure(.rpc(4001, "invalid_params")), .success(snapshot)],
            "runtime.describe": [.success(.object(["capabilities": .array([.string("durable-admission-v1")])]))],
            path: [.success(page)]])
        let result = try await HermesService(api: api).resume(profile: "mail", session: "root")
        let calls = await api.captured()
        #expect(calls.map(\.method) == ["session.resume", "runtime.describe", "session.resume", path])
        #expect(calls[2].params == ["profile": .string("mail"), "session_id": .string("root"), "omit_messages": .bool(true)])
        #expect(result["history_page"] == page && result["prompts"] == .array([prompt]))
        #expect(try Decision.snapshot(result, profile: "mail", session: "runtime").first?.executionGeneration == 7)
    }

    private func page(_ ids: [Int], limit: Int = 3, offset: Int = 0) throws -> HistoryPage {
        try HistoryPage(.object(["messages": .array(ids.map {
            .object(["id": .number(Double($0)), "role": .string("user"), "content": .string("Message \($0)")])
        }), "pagination": .object(["limit": .number(Double(limit)), "offset": .number(Double(offset))])]))
    }

    @Test func `tail refresh preserves older history and its conservative offset hint`() throws {
        var window = HistoryWindow()
        window.acceptLatest(try page([7, 8, 9]))
        try window.prepend(page([5, 6, 7], offset: 2))
        #expect(window.messages.map(\.id) == ["5", "6", "7", "8", "9"])
        #expect(window.olderOffset == 4 && window.hasOlder)
        window.acceptLatest(try page([8, 9, 10]))
        #expect(window.messages.map(\.id) == ["5", "6", "7", "8", "9", "10"])
        #expect(window.olderBoundary == "5" && window.olderOffset == 4)
        #expect(window.latestRowID == "10")
    }

    @Test func `tool and hidden rows count for paging but never become chat text`() throws {
        let value: JSONValue = .object(["messages": .array([
            .object(["id": .number(1), "role": .string("user"), "content": .string("Question")]),
            .object(["id": .number(2), "role": .string("tool"), "content": .string("internal")]),
            .object(["id": .number(3), "role": .string("user"), "display_kind": .string("hidden"), "content": .string("hidden")]),
            .object(["id": .number(4), "role": .string("assistant"), "content": .string("model-only"), "display_content": .string("Visible reply")])
        ]), "pagination": .object(["limit": .number(4), "offset": .number(0)])])
        let result = try HistoryPage(value)
        #expect(result.rowIDs == ["1", "2", "3", "4"] && result.hasMore)
        #expect(result.messages.map(\.text) == ["Question", "Visible reply"])
        #expect(result.messages.map(\.id) == ["1", "4"])
    }

    @Test func `an older page without its durable boundary cannot introduce a gap`() throws {
        var window = HistoryWindow(); window.acceptLatest(try page([7, 8, 9]))
        #expect(throws: BotsError.self) { try window.prepend(page([3, 4, 5], offset: 3)) }
        #expect(window.messages.map(\.id) == ["7", "8", "9"])
    }

    @Test func `internal notifications keep physical paging anchors while hiding duplicate reminders`() throws {
        let reminder = "Sam, a reminder to water the plants this evening, if you haven’t already."
        let value: JSONValue = .object(["messages": .array([
            .object(["id": .number(7843), "role": .string("user"), "display_kind": .string("internal_notification"), "content": .string(reminder)]),
            .object(["id": .number(7844), "role": .string("assistant"), "content": .string(reminder + " 🌙")])
        ]), "pagination": .object(["limit": .number(2), "offset": .number(0)])])
        let page = try HistoryPage(value)
        var window = HistoryWindow(); window.acceptLatest(page)
        #expect(window.rowIDs == ["7843", "7844"] && window.hasOlder)
        #expect(window.olderBoundary == "7843" && window.latestRowID == "7844")
        #expect(window.messages.compactMap { $0.displayMessage() }.map(\.id) == ["7844"])
        let cached = try JSONDecoder().decode([ChatMessage].self, from: JSONEncoder().encode(window.messages))
        #expect(cached.first?.displayKind == "internal_notification")
        #expect(HistoryWindow(cached: cached).messages.compactMap { $0.displayMessage() }.map(\.id) == ["7844"])
    }

    @Test func `a concurrent reply is not counted twice after loading an older page`() throws {
        var window = HistoryWindow(); window.acceptLatest(try page(Array(201...300), limit: 100))
        // Fifty rows arrived before the older request read offset 99.
        try window.prepend(page(Array(152...251), limit: 100, offset: 99))
        #expect(window.olderOffset == 198)
        window.acceptLatest(try page(Array(251...350), limit: 100))
        #expect(window.olderOffset == 198)
        #expect(window.messages.first?.id == "152" && window.messages.last?.id == "350")
    }

    @Test func `a deep older read followed by a tail refresh cannot overshoot its boundary`() throws {
        var window = HistoryWindow(); window.acceptLatest(try page(Array(201...300), limit: 100))
        try window.prepend(page(Array(102...201), limit: 100, offset: 99))
        // New rows arrive before an older page that no longer overlaps the tail.
        try window.prepend(page(Array(53...152), limit: 100, offset: 198))
        window.acceptLatest(try page(Array(251...350), limit: 100))
        #expect(window.olderBoundary == "53")
        #expect(window.olderOffset <= 297)
    }

    @Test func `interleaved arrivals and older reads preserve a contiguous window`() throws {
        var total = 800
        func read(_ offset: Int) throws -> HistoryPage {
            let end = max(0, total - offset)
            let start = max(1, end - 99)
            return try page(end > 0 ? Array(start...end) : [], limit: 100, offset: offset)
        }
        var window = HistoryWindow(); window.acceptLatest(try read(0))
        for step in 1...12 {
            total += step * 7 % 51
            if window.hasOlder {
                var offset = window.olderOffset
                var older = try read(offset)
                while older.rowIDs.firstIndex(of: window.olderBoundary ?? "") == nil || (older.rowIDs.first == window.olderBoundary && older.hasMore) {
                    offset += 99; older = try read(offset)
                    #expect(!older.rowIDs.isEmpty)
                    if older.rowIDs.isEmpty { return }
                }
                try window.prepend(older)
            }
            total += step * 11 % 41
            window.acceptLatest(try read(0))
            let boundary = try #require(window.olderBoundary.flatMap(Int.init))
            #expect(window.rowIDs == (boundary...total).map(String.init))
            #expect(window.olderOffset <= total - boundary)
        }
    }

    @Test func `a complete short page removes a stale cached prefix`() throws {
        var window = HistoryWindow(cached: (1...9).map { ChatMessage(id: String($0), role: "user", text: "Old") })
        window.acceptLatest(try page([7, 8], limit: 100))
        #expect(window.messages.map(\.id) == ["7", "8"] && !window.hasOlder)
    }

    @Test func `cached live message identities cannot become server paging anchors`() throws {
        var window = HistoryWindow(cached: [
            ChatMessage(id: "live-user-runtime", role: "user", text: "Current question"),
            ChatMessage(id: "150", role: "assistant", text: "Partial reply"),
            ChatMessage(id: "live-runtime", role: "assistant", text: "Still working")
        ])
        window.acceptLatest(try page(Array(101...200), limit: 100))
        #expect(window.rowIDs == (101...200).map(String.init))
        #expect(window.olderBoundary == "101" && window.olderOffset == 99)
    }

    @Test func `a disjoint new tail replaces stale history instead of pretending it is contiguous`() throws {
        var window = HistoryWindow(); window.acceptLatest(try page([1, 2, 3]))
        window.acceptLatest(try page([20, 21], limit: 3))
        #expect(window.messages.map(\.id) == ["20", "21"] && !window.hasOlder)
    }

    @Test func `bounded confirmation accepts only a new durable user row`() throws {
        let pending = PendingSubmission(text: "Done", previousMessageIDs: ["99"], previousMatchingUserCount: 20, afterRowID: "100")
        let restored = try JSONDecoder().decode(PendingSubmission.self, from: JSONEncoder().encode(pending))
        #expect(!restored.isConfirmed(in: [ChatMessage(id: "99", role: "user", text: "Done")]))
        #expect(!restored.isConfirmed(in: [ChatMessage(id: "101", role: "assistant", text: "Done")]))
        #expect(restored.isConfirmed(in: [ChatMessage(id: "101", role: "user", text: "Done")]))
    }

    @Test func `old numeric delivery journals migrate without relying on full transcript counts`() throws {
        let data = Data(#"{"text":"Done","previousMessageIDs":["99.0","100.0","optimistic-uuid"],"previousMatchingUserCount":20}"#.utf8)
        let pending = try JSONDecoder().decode(PendingSubmission.self, from: data)
        #expect(pending.afterRowID == "100")
        #expect(!pending.isConfirmed(in: [ChatMessage(id: "100", role: "user", text: "Done")]))
        #expect(pending.isConfirmed(in: [ChatMessage(id: "101", role: "user", text: "Done")]))
    }

    @Test func `resume omits embedded history and fetches a bounded profile-scoped tail`() async throws {
        let path = "GET /api/sessions/root/messages?profile=mail&limit=100&offset=0&order=latest&include_compacted=true&inline_images=false"
        let response = JSONValue.object(["profile": .string("mail"), "session_id": .string("root"), "messages": .array([]),
                                         "pagination": .object(["limit": .number(100), "offset": .number(0)])])
        let api = FakeAPI(["session.resume": [.success(.object(["session_id": .string("runtime"), "session_key": .string("root"), "messages_omitted": .bool(true)]))], path: [.success(response)]])
        let result = try await HermesService(api: api).resume(profile: "mail", session: "root")
        let calls = await api.captured()
        #expect(calls.map(\.method) == ["session.resume", path])
        #expect(calls[0].params["omit_messages"] == .bool(true))
        #expect(result["session_id"].string == "runtime" && result["history_page"] == response)
    }
}

import Testing
@testable import BotsCore

struct NativeInterruptionTests {
    private let runtime: JSONValue = .object(["capabilities": .array([.string("durable-admission-v1")])])

    @Test func `native stop uses a fresh generation from the owning session`() async throws {
        let api = FakeAPI(["runtime.describe": [.success(runtime)],
            "session.resume": [.success(.object(["session_id": .string("chat"), "execution_generation": .number(7)]))],
            "session.interrupt": [.success(.object([:]))]])
        try await HermesService(api: api).stop(profile: "mail", session: "chat")
        let calls = await api.captured()
        #expect(calls.map(\.method) == ["runtime.describe", "session.resume", "session.interrupt"])
        #expect(calls[1].params == ["profile": .string("mail"), "session_id": .string("chat"), "omit_messages": .bool(true)])
        #expect(calls.last?.params == ["profile": .string("mail"), "session_id": .string("chat"), "execution_generation": .integer(7)])
    }

    @Test func `legacy stop retains its existing wire format`() async throws {
        let api = FakeAPI(["runtime.describe": [.failure(.unsupported)], "session.interrupt": [.success(.object([:]))]])
        try await HermesService(api: api).stop(profile: "mail", session: "chat")
        let calls = await api.captured()
        #expect(calls.map(\.method) == ["runtime.describe", "session.interrupt"])
        #expect(calls.last?.params == ["profile": .string("mail"), "session_id": .string("chat")])
    }

    @Test(arguments: [JSONValue.null, .string("7"), .number(-1), .number(7.5)])
    func `native stop cannot send an unfenced interruption`(_ generation: JSONValue) async throws {
        let api = FakeAPI(["runtime.describe": [.success(runtime)],
            "session.resume": [.success(.object(["session_id": .string("chat"), "execution_generation": generation]))]])
        await #expect(throws: BotsError.invalidResponse) { try await HermesService(api: api).stop(profile: "mail", session: "chat") }
        #expect(await api.captured().allSatisfy { $0.method != "session.interrupt" })
    }

    @Test func `stop cannot cross session ownership or retry a stale generation`() async throws {
        let wrongOwner = FakeAPI(["runtime.describe": [.success(runtime)],
            "session.resume": [.success(.object(["session_id": .string("another-chat"), "execution_generation": .number(7)]))]])
        await #expect(throws: BotsError.invalidResponse) { try await HermesService(api: wrongOwner).stop(profile: "mail", session: "chat") }
        #expect(await wrongOwner.captured().allSatisfy { $0.method != "session.interrupt" })

        let stale = BotsError.rpc(409, "stale_generation")
        let api = FakeAPI(["runtime.describe": [.success(runtime)],
            "session.resume": [.success(.object(["session_id": .string("chat"), "execution_generation": .number(7)]))],
            "session.interrupt": [.failure(stale)]])
        await #expect(throws: stale) { try await HermesService(api: api).stop(profile: "mail", session: "chat") }
        #expect(await api.captured().filter { $0.method == "session.interrupt" }.count == 1)
    }
}

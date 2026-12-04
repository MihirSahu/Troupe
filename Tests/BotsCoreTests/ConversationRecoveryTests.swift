import Testing
@testable import BotsCore

struct ConversationRecoveryTests {
    @Test func `background chat recovery cannot create a missing conversation`() async throws {
        var bot = Bot.samples[4]; bot.canonicalID = nil
        let api = FakeAPI(["session.list": [.success(.object(["sessions": .array([])]))]])
        do {
            _ = try await HermesService(api: api).open(bot, createIfMissing: false)
            Issue.record("A missing conversation should remain unavailable during background recovery")
        } catch let error as BotsError {
            #expect(error == .missingConversation)
        }
        #expect(await api.captured().map(\.method) == ["session.list"])
    }

    @Test func `background recovery resumes a known conversation without writing or submitting prompts`() async throws {
        var bot = Bot.samples[4]; bot.canonicalID = "stored-chat"
        let api = FakeAPI([
            "session.list": [.success(.object(["sessions": .array([
                .object(["id": .string("stored-chat"), "title": .string("Bot Chat")])
            ])]))],
            "session.resume": [.success(.object(["session_id": .string("runtime-chat"), "session_key": .string("stored-chat")]))]
        ])
        _ = try await HermesService(api: api).open(bot, createIfMissing: false)
        #expect(await api.captured().map(\.method) == ["session.list", "session.resume"])
    }
}

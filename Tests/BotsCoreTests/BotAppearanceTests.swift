import Foundation
import Testing
@testable import BotsCore

struct BotAppearanceTests {
    private func bot() -> Bot {
        var bot = Bot.samples[0]
        bot.metadata = ["title": .string("Keep my name"), "pinned": .bool(true),
                        "future": .object(["large": .integer(9007199254740993)]),
                        "color": .string(Bot.palette[0]), "personal_bots_shape": .number(0)]
        bot.metadataRevision = 4
        return bot
    }

    private var saved: JSONValue {
        .object(["applied": .object(["ui_meta": .bool(true),
                                   "ui_meta_revisions": .object(["hermes-bots": .number(5)])])])
    }

    @Test func `a fresh profile needs no preexisting avatar metadata`() async throws {
        let api = FakeAPI([
            "profiles.list": [.success(.object(["profiles": .array([.object([
                "name": .string("default"), "ui_meta_revisions": .object([:])
            ])])]))],
            "profiles.configure": [.success(.object(["applied": .object([
                "ui_meta": .bool(true), "ui_meta_revisions": .object(["hermes-bots": .number(1)])
            ])]))]
        ])
        let service = HermesService(api: api)
        let profile = try await service.appearanceBot(profile: "default")
        #expect(profile.metadata.isEmpty)
        #expect(profile.metadataRevision == 0)
        let result = try await service.saveAppearance(.presets(color: Bot.palette[1], shape: 3), for: profile)
        #expect(result.color == Bot.palette[1]); #expect(result.shape == 3)
        #expect(result.metadataRevision == 1)
        let calls = await api.captured()
        #expect(calls.first?.params == ["include_sessions": .bool(false)])
        #expect(calls.last?.params["ui_meta_expected_revisions"] == .object(["hermes-bots": .integer(0)]))
    }

    @Test func `avatar save preserves unknown metadata and sends no configuration fields`() async throws {
        let original = bot()
        let api = FakeAPI(["profiles.configure": [.success(saved)]])
        let result = try await HermesService(api: api).saveAppearance(.presets(color: Bot.palette[1], shape: 3), for: original)
        #expect(result.color == Bot.palette[1]); #expect(result.shape == 3)
        #expect(result.metadataRevision == 5)
        #expect(result.metadata["future"] == original.metadata["future"])
        let calls = await api.captured()
        #expect(calls.count == 1)
        let call = try #require(calls.first)
        #expect(Set(call.params.keys) == ["name", "ui_meta", "ui_meta_expected_revisions"])
        #expect(call.params["name"] == .string(original.id))
        #expect(call.params["ui_meta"] == .object(["hermes-bots": .object(result.metadata)]))
        #expect(call.params["ui_meta_expected_revisions"] == .object(["hermes-bots": .integer(4)]))
    }

    @Test func `changing shape preserves a color changed on another device`() async throws {
        var latest = bot(); latest.metadata["color"] = .string(Bot.palette[4])
        let api = FakeAPI(["profiles.configure": [.success(saved)]])
        let result = try await HermesService(api: api).saveAppearance(.presets(color: nil, shape: 5), for: latest)
        #expect(result.color == Bot.palette[4]); #expect(result.shape == 5)
    }

    @Test func `automatic removes only avatar overrides`() async throws {
        let original = bot()
        let api = FakeAPI(["profiles.configure": [.success(saved)]])
        let result = try await HermesService(api: api).saveAppearance(.automatic, for: original)
        #expect(result.metadata["color"] == nil); #expect(result.metadata["personal_bots_shape"] == nil)
        #expect(result.metadata["title"] == original.metadata["title"])
        #expect(result.metadata["pinned"] == .bool(true))
        #expect(result.metadata["future"] == original.metadata["future"])
        #expect(result.color == Bot.palette[result.appearanceIndex % 6])
        #expect(result.shape == result.appearanceIndex % 6)
    }

    @Test func `older servers cannot receive an unguarded avatar write`() async throws {
        var original = bot(); original.metadataRevision = nil
        let api = FakeAPI([:])
        await #expect(throws: BotAppearanceError.unsupported) {
            _ = try await HermesService(api: api).saveAppearance(.presets(color: nil, shape: 2), for: original)
        }
        #expect(await api.captured().isEmpty)
    }

    @Test(arguments: [BotAppearanceChange.presets(color: "#123456", shape: nil), .presets(color: nil, shape: -1), .presets(color: nil, shape: Bot.shapeNames.count)])
    func `only preset selections can be written`(_ change: BotAppearanceChange) async throws {
        let api = FakeAPI([:])
        await #expect(throws: BotAppearanceError.invalidPreset) {
            _ = try await HermesService(api: api).saveAppearance(change, for: bot())
        }
        #expect(await api.captured().isEmpty)
    }

    @Test(arguments: Array(Bot.shapeNames.indices))
    func `every shape preset survives the server metadata round trip`(_ shape: Int) async throws {
        let color = Bot.palette[shape % Bot.palette.count]
        let api = FakeAPI(["profiles.configure": [.success(saved)]])
        let result = try await HermesService(api: api).saveAppearance(.presets(color: color, shape: shape), for: bot())
        #expect(result.shape == shape)
        #expect(result.color == color)
        let encoded = try JSONEncoder().encode(result)
        #expect(try JSONDecoder().decode(Bot.self, from: encoded) == result)
    }

    @Test func `new presets preserve all legacy automatic avatars`() {
        #expect(Bot.palette.count == Bot.colorNames.count)
        #expect(Set(Bot.palette).count == Bot.palette.count)
        for id in (0..<600).map({ "profile-\($0)" }) {
            var profile = bot(); profile.id = id; profile.metadata = [:]
            #expect(profile.color == Bot.palette[profile.appearanceIndex % 6])
            #expect(profile.shape == profile.appearanceIndex % 6)
        }
    }

    @Test(arguments: [
        JSONValue.object([:]),
        .object(["applied": .object(["ui_meta": .bool(false)])]),
        .object(["applied": .object(["ui_meta": .bool(true)])]),
        .object(["applied": .object(["ui_meta": .bool(true), "ui_meta_revisions": .object(["hermes-bots": .number(4)])])])
    ])
    func `missing or invalid acknowledgement cannot report success`(_ reply: JSONValue) async throws {
        let api = FakeAPI(["profiles.configure": [.success(reply)]])
        await #expect(throws: BotAppearanceError.unconfirmed) {
            _ = try await HermesService(api: api).saveAppearance(.presets(color: nil, shape: 1), for: bot())
        }
    }
}

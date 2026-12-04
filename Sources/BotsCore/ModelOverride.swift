import Foundation

/// A non-secret provider/model selection. Legacy pending sends also decode this shape.
public struct ModelRoute: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let model: String
    public let provider: String
    public var id: String { provider + "\n" + model }
    public init(model: String, provider: String) { self.model = model; self.provider = provider }
    public var wire: JSONValue { .object(["model": .string(model), "provider": .string(provider)]) }
}

/// The current conversation route and the owning bot's current default, read from Hermes.
public struct ConversationModelState: Equatable, Sendable {
    public let current: ModelRoute
    public let botDefault: ModelRoute
    public let revision: Int
    public let generation: Int
    public let running: Bool
    public var selection: ModelRoute? { current == botDefault ? nil : current }

    public init(snapshot: JSONValue, configuration: JSONValue) throws {
        guard let model = snapshot["info"]["model"].string, !model.isEmpty,
              let provider = snapshot["info"]["provider"].string, !provider.isEmpty,
              let defaultModel = configuration["model"]["default"].string, !defaultModel.isEmpty,
              let defaultProvider = configuration["model"]["provider"].string, !defaultProvider.isEmpty,
              let revision = snapshot["revision"].number.flatMap(Int.init(exactly:)), revision >= 0,
              let generation = snapshot["execution_generation"].number.flatMap(Int.init(exactly:)), generation >= 0,
              let running = snapshot["running"].bool else { throw BotsError.invalidResponse }
        current = ModelRoute(model: model, provider: provider)
        botDefault = ModelRoute(model: defaultModel, provider: defaultProvider)
        self.revision = revision; self.generation = generation; self.running = running
    }
}

public struct ReplayCursor: Codable, Equatable, Sendable {
    public let epoch: String
    public let sequence: Int
    public init?(_ value: JSONValue) {
        guard let epoch = value["replay_epoch"].string, !epoch.isEmpty,
              let sequence = (value["last_sequence"].number ?? value["seq"].number).flatMap(Int.init(exactly:)), sequence >= 0 else { return nil }
        self.epoch = epoch; self.sequence = sequence
    }
}

public struct ModelCatalog: Equatable, Sendable {
    public struct Provider: Equatable, Sendable, Identifiable {
        public let id: String
        public let name: String
        public let models: [String]
        public let unavailable: Set<String>
        public let warning: String?
    }
    public let providers: [Provider]
    public let defaultModel: String?
    public init(_ value: JSONValue) throws {
        guard let rows = value["providers"].array else { throw BotsError.invalidResponse }
        var providers: [Provider] = []
        var seen: Set<String> = []
        for row in rows {
            guard row.object != nil, let slug = row["slug"].string, !slug.isEmpty,
                  let models = row["models"].array, models.allSatisfy({ $0.string != nil }) else { throw BotsError.invalidResponse }
            // The server retains unauthenticated current-provider skeletons for
            // its settings UI. They must never become selectable routes here.
            guard row["authenticated"].bool == true else { continue }
            guard seen.insert(slug).inserted else { throw BotsError.invalidResponse }
            let unavailable = row["unavailable_models"]
            guard unavailable == .null || unavailable.array?.allSatisfy({ $0.string != nil }) == true else { throw BotsError.invalidResponse }
            var seenModels: Set<String> = []
            providers.append(Provider(id: slug, name: row["name"].string ?? slug,
                models: models.compactMap(\.string).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && seenModels.insert($0).inserted },
                unavailable: Set(unavailable.array?.compactMap(\.string) ?? []), warning: row["warning"].string))
        }
        self.providers = providers
        defaultModel = value["model"].string
    }
    public func contains(_ route: ModelRoute) -> Bool {
        providers.contains { $0.id == route.provider && $0.models.contains(route.model) && !$0.unavailable.contains(route.model) }
    }
}

public enum SubmissionIdentity {
    /// Read-only delivery evidence. Completion events name the original client
    /// submission even when their text has been compacted out of recent history.
    public static func confirms(_ pending: PendingSubmission, snapshot: JSONValue, events: JSONValue) -> Bool {
        guard let id = pending.submissionID, !id.isEmpty, let session = pending.sessionKey, !session.isEmpty else { return false }
        if (snapshot["pending"].array ?? []).contains(where: {
            $0["input_id"].string == id && $0["text"].string == pending.text
                && $0["ref"]["session_id"].string == session
        }) { return true }
        guard events["snapshot_required"].bool != true, events["truncated"].bool != true else { return false }
        return (events["events"].array ?? []).contains { event in
            event["type"].string == "message.complete" && event["payload"]["persisted_turn"]["submission_id"].string == id
                && event["payload"]["persisted_turn"]["complete"].bool == true
                && event["session_id"].string == session
        }
    }
}

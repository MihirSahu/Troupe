import Foundation

/// A small patch: an untouched component never replaces another device's edit.
public enum BotAppearanceChange: Equatable, Sendable {
    case presets(color: String?, shape: Int?)
    case automatic

    public func applying(to bot: Bot) throws -> Bot {
        var updated = bot
        switch self {
        case .presets(let color, let shape):
            if let color {
                guard Bot.palette.contains(color) else { throw BotAppearanceError.invalidPreset }
                updated.metadata["color"] = .string(color)
            }
            if let shape {
                guard Bot.shapeNames.indices.contains(shape) else { throw BotAppearanceError.invalidPreset }
                updated.metadata["personal_bots_shape"] = .number(Double(shape))
            }
        case .automatic:
            updated.metadata.removeValue(forKey: "color")
            updated.metadata.removeValue(forKey: "personal_bots_shape")
        }
        return updated
    }
}

public enum BotAppearanceError: LocalizedError, Equatable {
    case invalidPreset, unsupported, conflict, unconfirmed

    public var errorDescription: String? {
        switch self {
        case .invalidPreset: return "Choose one of the preset shapes and colors."
        case .unsupported: return "This Hermes version doesn't support saving avatar changes safely. Update Hermes, then reconnect."
        case .conflict: return "This bot's appearance changed elsewhere. Try saving again."
        case .unconfirmed: return "Couldn't confirm the avatar change. Reopen the picker after refreshing to check its current appearance."
        }
    }
}

extension HermesService {
    /// The normal roster tolerates unknown display metadata for reading. A
    /// write must not turn a namespace it cannot decode into an empty object.
    public func appearanceBot(profile: String) async throws -> Bot {
        let response = try await api.rpc("profiles.list", params: ["include_sessions": .bool(false)])
        guard let rows = response["profiles"].array,
              let row = rows.first(where: { $0["name"].string == profile }) else { throw BotsError.invalidResponse }
        let metadata = row["ui_meta"]["hermes-bots"]
        guard metadata == .null || metadata.object != nil,
              let bot = try Bot.roster(.object(["profiles": .array([row])])).first else { throw BotsError.invalidResponse }
        return bot
    }

    /// Hermes v0.22.5 merges top-level namespaces, so preserve all other fields
    /// inside hermes-bots and guard the replacement with its gateway revision.
    public func saveAppearance(_ change: BotAppearanceChange, for bot: Bot) async throws -> Bot {
        var updated = try change.applying(to: bot)
        guard updated.metadata != bot.metadata else { return bot }
        guard let revision = bot.metadataRevision else { throw BotAppearanceError.unsupported }
        try Task.checkCancellation()
        let response: JSONValue
        do {
            response = try await api.rpc("profiles.configure", params: [
                "name": .string(bot.id),
                "ui_meta": .object(["hermes-bots": .object(updated.metadata)]),
                "ui_meta_expected_revisions": .object(["hermes-bots": .integer(Int64(revision))])
            ])
        } catch is CancellationError { throw CancellationError() }
        catch { throw BotAppearanceError.unconfirmed }
        let applied = response["applied"]
        if applied["ui_meta"].bool == false,
           applied["ui_meta_conflicts"]["hermes-bots"].object != nil {
            throw BotAppearanceError.conflict
        }
        guard applied["ui_meta"].bool == true,
              let value = applied["ui_meta_revisions"]["hermes-bots"].number,
              let next = Int(exactly: value), next > revision else {
            throw BotAppearanceError.unconfirmed
        }
        updated.metadataRevision = next
        return updated
    }
}

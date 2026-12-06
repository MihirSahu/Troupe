import Foundation

/// An intentionally small wire boundary. Unknown metadata must round-trip intact.
public enum JSONValue: Codable, Equatable, Sendable {
    case object([String: JSONValue]), array([JSONValue]), string(String), number(Double), integer(Int64), unsignedInteger(UInt64), bool(Bool), null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        // Preserve integer metadata that cannot be represented by Double.
        else if let v = try? c.decode(Int64.self), Double(exactly: v) == nil { self = .integer(v) }
        else if let v = try? c.decode(UInt64.self), Double(exactly: v) == nil { self = .unsignedInteger(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode([String: JSONValue].self) { self = .object(v) }
        else { self = .array(try c.decode([JSONValue].self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .object(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .integer(let v): try c.encode(v)
        case .unsignedInteger(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
    public subscript(_ key: String) -> JSONValue { object?[key] ?? .null }
    public var object: [String: JSONValue]? { if case .object(let v) = self { return v }; return nil }
    public var array: [JSONValue]? { if case .array(let v) = self { return v }; return nil }
    public var string: String? { if case .string(let v) = self { return v }; return nil }
    public var bool: Bool? { if case .bool(let v) = self { return v }; return nil }
    public var number: Double? {
        switch self { case .number(let v): return v; case .integer(let v): return Double(v); case .unsignedInteger(let v): return Double(v); default: return nil }
    }
    public var numericIdentifier: String? {
        switch self {
        case .number(let v): return Int64(exactly: v).map(String.init) ?? UInt64(exactly: v).map(String.init) ?? String(v)
        case .integer(let v): return String(v)
        case .unsignedInteger(let v): return String(v)
        default: return nil
        }
    }
    public var text: String {
        if let s = string { return s }
        if let a = array { return a.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n") }
        return self["text"].string ?? self["content"].string ?? ""
    }
    public static func decode(_ data: Data) throws -> JSONValue { try JSONDecoder().decode(Self.self, from: data) }
    public func data() throws -> Data { try JSONEncoder().encode(self) }
}

public enum BotsError: LocalizedError, Equatable {
    case modelSelectionBusy, modelSelectionConfirmation, uncertainModelSelection
    case invalidAddress, disconnected, unsupported, unsupportedModelSelection, unavailableModel, unsupportedAuthentication, invalidResponse, invalidAttachment, authentication, signInRejected, sessionRejected, http(Int), rpc(Int, String), uncertain, canonicalConflict, missingConversation
    public var errorDescription: String? {
        switch self {
        case .invalidAddress: return "Check the server address. It should start with https:// or http://, name a server, and leave out any username, password, or text after ? or #."
        case .disconnected: return "The connection to Hermes closed. Reconnect to check the current state."
        case .unsupported: return "This Hermes server does not support the required bot features. Check its version before upgrading."
        case .modelSelectionBusy: return "Wait for the current reply to finish, then change the conversation model."
        case .modelSelectionConfirmation: return "Hermes requires confirmation for this model. Review the selection in Hermes Desktop."
        case .uncertainModelSelection: return "The model change could not be verified. Refresh the model picker before sending another message."
        case .unsupportedModelSelection: return "This Hermes connection does not support model selection in this conversation. You can continue with Bot default."
        case .unavailableModel: return "The selected model is no longer available through an authenticated provider. Refresh the model list or choose Bot default."
        case .unsupportedAuthentication: return "This server does not offer the built-in Hermes dashboard password login. OAuth-only and custom password providers are not supported in this version of Troupe."
        case .invalidResponse: return "Hermes returned an unexpected response. Check client/server compatibility."
        case .invalidAttachment: return "Choose a readable photo or file between 1 byte and 12 MiB."
        case .authentication: return "Sign in to your dashboard again. Your session may have expired."
        case .signInRejected: return "Hermes rejected sign-in. Check your dashboard username and password."
        case .sessionRejected: return "Sign-in succeeded, but Hermes rejected the new session. Check the dashboard’s session cookie settings."
        case .http(let code): return "The dashboard returned HTTP \(code)."
        case .rpc(let code, _): return "Hermes could not complete that request (code \(code))."
        case .uncertain: return "Checking outcome: the connection ended before Hermes confirmed the action. Your draft is retained while the app checks its status."
        case .canonicalConflict: return "Could not confirm this bot's ongoing conversation. Retry instead of creating another chat."
        case .missingConversation: return "No saved conversation is available yet. Reopen this bot to start its chat."
        }
    }
}

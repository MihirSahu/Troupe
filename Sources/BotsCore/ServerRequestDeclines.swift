import Foundation

/// A window-owned request can be answered by another attached client. Only
/// gateways advertising counted declines may receive a "not shown" response.
struct ServerRequestDeclines: Sendable {
    private static let windowOwned: Set<String> = ["preview.read", "preview.act", "terminal.read", "window.read", "tour"]
    private var counted: Bool?
    private var deferred: Set<String> = []

    mutating func response(id: String, method: String) -> JSONValue? {
        guard Self.windowOwned.contains(method) else { return Self.packet(id: id, code: -32601) }
        guard let counted else { deferred.insert(id); return nil }
        return counted ? Self.packet(id: id, code: 4404) : nil
    }

    mutating func capabilities(_ result: JSONValue) -> [JSONValue] {
        let supported = result["declines_not_shown"].bool == true
        counted = supported
        let responses = supported ? deferred.sorted().map { Self.packet(id: $0, code: 4404) } : []
        deferred.removeAll()
        return responses
    }

    mutating func cancel(_ id: String) { deferred.remove(id) }

    private static func packet(id: String, code: Int) -> JSONValue {
        .object(["jsonrpc": .string("2.0"), "id": .string(id), "error": .object([
            "code": .number(Double(code)),
            "message": .string(code == 4404 ? "This client does not show the requested window." : "This client cannot present that request.")
        ])])
    }
}

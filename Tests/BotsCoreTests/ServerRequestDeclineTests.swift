import Testing
@testable import BotsCore

struct ServerRequestDeclineTests {
    @Test(arguments: ["preview.read", "preview.act", "terminal.read", "window.read", "tour"])
    func `window requests wait for explicit counted decline support`(_ method: String) throws {
        var policy = ServerRequestDeclines()
        #expect(policy.response(id: "request", method: method) == nil)
        let responses = policy.capabilities(.object(["declines_not_shown": .bool(true)]))
        #expect(responses.count == 1)
        #expect(responses.first?["id"] == .string("request"))
        #expect(responses.first?["error"]["code"] == .number(4404))
        #expect(policy.response(id: "later", method: method)?["error"]["code"] == .number(4404))
    }

    @Test(arguments: [JSONValue.null, .object([:]), .object(["declines_not_shown": .bool(false)])])
    func `older gateways receive no window error that could cancel another clients work`(_ result: JSONValue) {
        var policy = ServerRequestDeclines()
        #expect(policy.response(id: "request", method: "preview.act") == nil)
        #expect(policy.capabilities(result).isEmpty)
        #expect(policy.response(id: "later", method: "preview.act") == nil)
    }

    @Test func `canceled deferred requests receive no late decline`() {
        var policy = ServerRequestDeclines()
        #expect(policy.response(id: "canceled", method: "window.read") == nil)
        policy.cancel("canceled")
        #expect(policy.capabilities(.object(["declines_not_shown": .bool(true)])).isEmpty)
    }

    @Test func `unsupported nonwindow methods fail promptly`() {
        var policy = ServerRequestDeclines()
        #expect(policy.response(id: "unknown", method: "unsupported.tool")?["error"]["code"] == .number(-32601))
    }

}

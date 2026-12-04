import Foundation
import Testing
@testable import BotsCore

struct CredentialRequestTests {
    private func request(_ method: String, params: [String: JSONValue] = [:]) -> JSONValue {
        .object(["id": .string("srq-fixture"), "method": .string(method), "params": .object(params)])
    }

    @Test(arguments: ["secret", "sudo"])
    func `credential snapshots retain request metadata and exact response identity`(_ method: String) throws {
        let params: [String: JSONValue] = ["session_id": .string("runtime"), "profile": .string("mail"),
            "env_var": .string("FIXTURE_TOKEN"), "prompt": .string("Enter the fixture token"),
            "command": .string("sudo fixture-command"), "value": .string("never-copy-this-value")]
        let frame = request(method, params: params)
        let live = try #require(Decision.parse(frame, profile: "mail", session: "runtime", serverID: "srq-fixture"))
        let recovered = try Decision.snapshot(.object(["open_requests": .array([frame])]), profile: "mail", session: "runtime")
        #expect(recovered == [live])
        #expect(live.id == "srq-fixture" && live.isSensitive && live.isServerRequest && live.questionID == nil)
        #expect(live.credentialName == "FIXTURE_TOKEN")
        #expect(live.prompt == (method == "sudo" ? "sudo fixture-command" : "Enter the fixture token"))
    }

    @Test(arguments: ["secret", "sudo"], ["profile", "session_id"])
    func `credential metadata cannot redirect a snapshot to another owner`(_ method: String, _ field: String) throws {
        let frame = request(method, params: [field: .string("another-owner")])
        #expect(Decision.parse(frame, profile: "mail", session: "runtime", serverID: "srq-fixture") == nil)
        #expect(try Decision.snapshot(.object(["open_requests": .array([frame])]), profile: "mail", session: "runtime").isEmpty)
    }

    @Test(arguments: ["secret", "sudo"])
    func `credentials require the dedicated request channel and a known session`(_ method: String) {
        let frame = request(method)
        #expect(Decision.parse(frame, profile: "mail", session: "runtime") == nil)
        #expect(Decision.parse(frame, profile: "mail", session: "", serverID: "srq-fixture") == nil)
    }

    @Test func `ordinary clarification remains ordinary even when its prompt mentions a password`() throws {
        let frame = request("clarify", params: ["question": .string("Which password manager do you use?")])
        let decision = try #require(Decision.parse(frame, profile: "mail", session: "runtime", serverID: "srq-fixture"))
        #expect(!decision.isSensitive && decision.credentialName == nil)
    }

    @Test func `temporary browser input is distinguished from stored credentials`() throws {
        let frame = request("secret", params: ["metadata": .object(["purpose": .string("browser-input")])])
        let decision = try #require(Decision.parse(frame, profile: "mail", session: "runtime", serverID: "srq-fixture"))
        #expect(decision.isBrowserInput)
        #expect(try Decision.snapshot(.object(["open_requests": .array([frame])]), profile: "mail", session: "runtime") == [decision])
        for method in ["secret", "sudo", "clarify"] {
            let ordinary = try #require(Decision.parse(request(method), profile: "mail", session: "runtime", serverID: "srq-fixture"))
            #expect(!ordinary.isBrowserInput)
        }
    }
}

#if os(macOS)
import Foundation
import Darwin
import Testing
@testable import BotsCore

private final class WebSocketFixture {
    let process = Process()
    let base: URL

    init() throws {
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        let script = try #require(Bundle.module.url(forResource: "websocket_server", withExtension: "py", subdirectory: "Fixtures"))
        process.arguments = ["python3", "-B", "-u", script.path]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        do {
            var descriptor = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor, 1, 5000) > 0 else { throw BotsError.disconnected }
            let data = output.fileHandleForReading.availableData
            let port = try #require(Int(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
            base = try #require(URL(string: "http://127.0.0.1:\(port)"))
        } catch {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            throw error
        }
    }

    func stop() {
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }
}

struct WebSocketWireTests {
    @Test func `RPC requests and server replies use text frames on the actual socket`() async throws {
        let fixture = try WebSocketFixture()
        defer { fixture.stop() }
        let transport = HermesTransport(base: fixture.base)
        do {
            try await transport.connect(username: "fixture", password: "not-a-real-password")
            let result = try await transport.rpc("fixture.echo", params: ["text": .string("Hello — 你好 👋")])
            #expect(result["echo"]["text"].string == "Hello — 你好 👋")
            try await transport.answerServerRequest(id: "fixture-question", result: .object(["answer": .string("Yes — once")]))
            try await transport.answerServerRequest(id: "fixture-credential", result: .object(["value": .string(" fixture-only 'token' $value ")]))
            await transport.declineServerRequest(id: "fixture-unsupported", method: "fixture.unsupported")

            var frames: [JSONValue] = []
            for _ in 0..<50 {
                frames = try await transport.request("/frames", method: "GET", body: nil)["frames"].array ?? []
                if frames.count == 4 { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(frames.count == 4)
            #expect(frames.allSatisfy { $0["opcode"].number == 1 && $0["masked"].bool == true })
            #expect(frames.contains { $0["packet"]["id"].string == "fixture-question" && $0["packet"]["result"]["answer"].string == "Yes — once" })
            #expect(frames.contains { $0["packet"]["id"].string == "fixture-credential" && $0["packet"]["result"] == .object(["value": .string(" fixture-only 'token' $value ")]) })
            #expect(frames.contains { $0["packet"]["id"].string == "fixture-unsupported" && $0["packet"]["error"]["code"].number == -32601 })
            await transport.forget()
        } catch {
            await transport.forget()
            throw error
        }
    }
}
#endif

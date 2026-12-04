import Foundation
import XCTest
import Testing
@testable import BotsCore

private final class StubHTTP: URLProtocol {
    static let lock = NSLock()
    static var requests: [URLRequest] = []
    static var respond: ((URLRequest) -> (Int, [String: String], Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); Self.requests.append(request); let handler = Self.respond; Self.lock.unlock()
        let (status, headers, data) = handler?(request) ?? (500, [:], Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
    static func reset(_ handler: @escaping (URLRequest) -> (Int, [String: String], Data)) {
        lock.lock(); defer { lock.unlock() }; requests = []; respond = handler
    }
    static func captured() -> [URLRequest] { lock.lock(); defer { lock.unlock() }; return requests }
}

@Suite(.serialized) struct CookieAuthenticationReviewTests {
    @Test(arguments: [
        #"{"providers":[{"name":"nous","supports_password":false}]}"#,
        #"{"providers":[{"name":"custom","supports_password":true}]}"#,
        #"{"providers":[{"name":"basic","supports_password":false}]}"#,
        #"{"providers":[]}"#
    ])
    func `unsupported authentication never receives a password`(_ discovery: String) async throws {
        StubHTTP.reset { _ in (200, [:], Data(discovery.utf8)) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubHTTP.self]
        let transport = HermesTransport(base: try #require(URL(string: "https://own.example")), configuration: configuration)
        await #expect(throws: BotsError.unsupportedAuthentication) {
            try await transport.connect(username: "fixture", password: "must-not-be-sent")
        }
        #expect(StubHTTP.captured().map { $0.url?.path } == ["/api/auth/providers"])
        #expect(StubHTTP.captured().first?.httpBody == nil)
        await transport.forget()
    }

    @Test func `malformed authentication discovery is not mistaken for an unsupported provider`() async throws {
        StubHTTP.reset { _ in (200, [:], Data("{}".utf8)) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubHTTP.self]
        let transport = HermesTransport(base: try #require(URL(string: "https://own.example")), configuration: configuration)
        await #expect(throws: BotsError.invalidResponse) {
            try await transport.connect(username: "fixture", password: "must-not-be-sent")
        }
        #expect(StubHTTP.captured().count == 1)
        await transport.forget()
    }

    @Test(arguments: [401, 403], ["/auth/password-login", "/api/auth/ws-ticket"])
    func `fresh sign in errors identify whether login or the session was rejected`(_ status: Int, _ rejectedPath: String) async throws {
        StubHTTP.reset { request in
            let path = request.url!.path
            if path == rejectedPath { return (status, [:], Data("private diagnostic fixture".utf8)) }
            if path == "/api/auth/providers" {
                return (200, [:], Data(#"{"providers":[{"name":"basic","supports_password":true}]}"#.utf8))
            }
            return (200, ["Set-Cookie": "hermes_session=fixture; Path=/; Secure; HttpOnly"], Data("{}".utf8))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubHTTP.self]
        let transport = HermesTransport(base: try #require(URL(string: "https://own.example")), configuration: configuration)
        defer { Task { await transport.forget() } }
        do {
            try await transport.connect(username: "fixture", password: "fixture-only")
            Issue.record("Expected sign-in failure")
        } catch {
            let expected: BotsError = rejectedPath == "/auth/password-login" ? .signInRejected : .sessionRejected
            #expect(error as? BotsError == expected)
            #expect(!error.localizedDescription.contains("private diagnostic"))
        }
        #expect(StubHTTP.captured().last?.url?.path == rejectedPath)
        if rejectedPath == "/api/auth/ws-ticket" {
            #expect(StubHTTP.captured().last?.value(forHTTPHeaderField: "Cookie") == "hermes_session=fixture")
        }
    }

    @Test(arguments: ["/hermes-other", "/hermes2"])
    func `cookies cannot escape their path through a matching string prefix`(_ basePath: String) async throws {
        StubHTTP.reset { request in
            let headers = request.url!.path.hasSuffix("login") ? ["Set-Cookie": "hermes_session=fixture; Path=/hermes; Secure; HttpOnly"] : [:]
            return (200, headers, Data("{}".utf8))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubHTTP.self]
        let transport = HermesTransport(base: try #require(URL(string: "https://own.example" + basePath)), configuration: configuration)
        _ = try await transport.request("/login", method: "POST", body: nil)
        _ = try await transport.request("/api/status", method: "GET", body: nil)
        #expect(StubHTTP.captured().last?.value(forHTTPHeaderField: "Cookie") == nil)
        await transport.forget()
    }

    @Test(arguments: ["https://OWN.example/hermes", "https://own.example/hermes"])
    func `dashboard cookie authentication accepts DNS host casing`(_ address: String) async throws {
        StubHTTP.reset { request in
            (200, request.url!.path.hasSuffix("login") ? ["Set-Cookie": "hermes_session=fixture; Domain=own.example; Path=/hermes; Secure; HttpOnly"] : [:], Data("{}".utf8))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubHTTP.self]
        let transport = HermesTransport(base: try #require(URL(string: address)), configuration: configuration)
        _ = try await transport.request("/login", method: "POST", body: nil)
        _ = try await transport.request("/api/status", method: "GET", body: nil)
        #expect(StubHTTP.captured().last?.value(forHTTPHeaderField: "Cookie") == "hermes_session=fixture")
        await transport.forget()
    }
}

final class TransportTests: XCTestCase {
    private func client() -> HermesTransport {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [StubHTTP.self]
        return HermesTransport(base: URL(string: "https://own.example/hermes")!, configuration: config)
    }
    func testHTTPAuthenticationIsOwnedByOneClientAndCorrectBasePath() async throws {
        StubHTTP.reset { request in
            let headers = request.url!.path.hasSuffix("password-login") ? ["Set-Cookie": "hermes_session=test-only; Path=/hermes; Secure; HttpOnly"] : [:]
            return (200, headers, Data("{}".utf8))
        }
        let first = client()
        _ = try await first.request("/auth/password-login", method: "POST", body: .object(["provider": .string("basic"), "password": .string("fixture-only")]))
        _ = try await first.request("/api/auth/ws-ticket", method: "POST", body: nil)
        let second = client()
        _ = try await second.request("/api/auth/providers", method: "GET", body: nil)
        let requests = StubHTTP.captured()
        XCTAssertEqual(requests[0].url?.path, "/hermes/auth/password-login")
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "Cookie"), "hermes_session=test-only")
        XCTAssertNil(requests[2].value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(requests[0].url?.query)
        await first.forget(); await second.forget()
    }
    func testForeignCookieIsNotForwarded() async throws {
        StubHTTP.reset { request in
            (200, request.url!.path.hasSuffix("login") ? ["Set-Cookie": "foreign=fixture; Domain=other.example; Path=/"] : [:], Data("{}".utf8))
        }
        let c = client()
        _ = try await c.request("/login", method: "POST", body: nil)
        _ = try await c.request("/api/status", method: "GET", body: nil)
        XCTAssertNil(StubHTTP.captured().last?.value(forHTTPHeaderField: "Cookie"))
        await c.forget()
    }
    func testHTTPErrorDoesNotExposeServerResponseBody() async throws {
        StubHTTP.reset { _ in (401, [:], Data("private diagnostic fixture".utf8)) }
        let c = client()
        do { _ = try await c.request("/api/status", method: "GET", body: nil); XCTFail("Expected authentication error") }
        catch { XCTAssertEqual(error as? BotsError, .authentication); XCTAssertFalse(error.localizedDescription.contains("private diagnostic")) }
        await c.forget()
    }
    func testPasswordSupportRequiresExplicitDiscoveryCapability() async throws {
        StubHTTP.reset { _ in (200, [:], Data(#"{"providers":[{"name":"basic","supports_password":false}]}"#.utf8)) }
        let c = client()
        do { try await c.connect(username: "fixture", password: "fixture"); XCTFail("Must not submit a password") }
        catch { XCTAssertEqual(error as? BotsError, .unsupportedAuthentication) }
        XCTAssertEqual(StubHTTP.captured().count, 1)
        await c.forget()
    }
}

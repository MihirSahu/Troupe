import Foundation

/// Every connection owns its HTTP session. Redirects never carry credentials elsewhere.
private final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

public protocol HermesAPI: Sendable {
    func rpc(_ method: String, params: [String: JSONValue]) async throws -> JSONValue
    func request(_ path: String, method: String, body: JSONValue?) async throws -> JSONValue
}

public protocol HermesConnection: HermesAPI {
    var events: AsyncStream<JSONValue> { get }
    func connect(username: String, password: String) async throws
    func disconnect() async
    func forget() async
    func answerServerRequest(id: String, result: JSONValue) async throws
    func declineServerRequest(id: String, method: String) async
}

public actor HermesTransport: HermesConnection {
    public nonisolated let events: AsyncStream<JSONValue>
    private let emitter: AsyncStream<JSONValue>.Continuation
    private let session: URLSession
    private let base: URL
    private var cookies: [HTTPCookie] = []
    private var socket: URLSessionWebSocketTask?
    private var receiver: Task<Void, Never>?
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var deadlines: [Int: Task<Void, Never>] = [:]
    private var sequence = 0
    private var generation = 0
    private var declines = ServerRequestDeclines()
    private var capabilitiesAdvertised = false

    public init(base: URL, configuration: URLSessionConfiguration = .ephemeral) {
        self.base = base
        let pair = AsyncStream<JSONValue>.makeStream(bufferingPolicy: .unbounded)
        events = pair.stream; emitter = pair.continuation
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        // The plists allow HTTP, which also turns off ATS's TLS 1.2 minimum for HTTPS.
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    public func connect(username: String, password: String) async throws {
        await disconnect()
        let discovery = try await request("/api/auth/providers", method: "GET", body: nil)
        guard let providers = discovery["providers"].array else { throw BotsError.invalidResponse }
        guard providers.contains(where: { $0["name"].string == "basic" && $0["supports_password"].bool == true }) else {
            throw BotsError.unsupportedAuthentication
        }
        _ = try await request("/auth/password-login", method: "POST", body: .object([
            "provider": .string("basic"), "username": .string(username), "password": .string(password)
        ]))
        let ticket = try await request("/api/auth/ws-ticket", method: "POST", body: nil)
        guard let token = ticket["ticket"].string, !token.isEmpty else { throw BotsError.invalidResponse }
        var components = URLComponents(url: try AddressPolicy.endpoint(base, "/api/ws"), resolvingAgainstBaseURL: false)!
        components.scheme = base.scheme == "https" ? "wss" : "ws"
        components.queryItems = [URLQueryItem(name: "ticket", value: token)]
        guard let url = components.url else { throw BotsError.invalidAddress }
        var upgrade = URLRequest(url: url)
        // Same dashboard's cookies only; never the process-wide cookie jar.
        let httpURL = try AddressPolicy.endpoint(base, "/api/ws")
        addCookies(to: &upgrade, for: httpURL)
        let socket = session.webSocketTask(with: upgrade)
        socket.maximumMessageSize = 24 * 1024 * 1024
        self.socket = socket
        socket.resume()
        let epoch = generation
        receiver = Task { [weak self] in await self?.receive(socket, epoch: epoch) }
    }

    public func disconnect() async {
        generation += 1
        declines = ServerRequestDeclines(); capabilitiesAdvertised = false
        receiver?.cancel(); receiver = nil
        socket?.cancel(with: .goingAway, reason: nil); socket = nil
        failPending(BotsError.disconnected)
    }

    public func forget() async {
        await disconnect(); cookies.removeAll()
        session.invalidateAndCancel()
        emitter.finish()
    }

    public func request(_ path: String, method: String = "GET", body: JSONValue? = nil) async throws -> JSONValue {
        let url = try AddressPolicy.endpoint(base, path)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body { request.httpBody = try body.data(); request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        addCookies(to: &request, for: url)
        let epoch = generation
        let (data, response) = try await session.data(for: request)
        guard epoch == generation else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse else { throw BotsError.invalidResponse }
        if http.statusCode == 401 || http.statusCode == 403 {
            switch path {
            case "/auth/password-login": throw BotsError.signInRejected
            case "/api/auth/ws-ticket": throw BotsError.sessionRejected
            default: throw BotsError.authentication
            }
        }
        guard (200...299).contains(http.statusCode) else { throw BotsError.http(http.statusCode) }
        if let headers = http.allHeaderFields as? [String: String] {
            for cookie in HTTPCookie.cookies(withResponseHeaderFields: headers, for: url) {
                // Reject unrelated cookies even when a server tries to set a broad domain.
                guard cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased() == base.host?.lowercased() else { continue }
                cookies.removeAll { $0.name == cookie.name && $0.path == cookie.path }
                cookies.append(cookie)
            }
        }
        if data.isEmpty { return .object([:]) }
        return try JSONValue.decode(data)
    }

    private func addCookies(to request: inout URLRequest, for url: URL) {
        let valid = cookies.filter { cookie in
            // Cookie paths match whole segments: /hermes must not match /hermes2.
            let matchesPath = url.path == cookie.path || (url.path.hasPrefix(cookie.path)
                && (cookie.path.hasSuffix("/") || url.path.dropFirst(cookie.path.count).hasPrefix("/")))
            return matchesPath && (cookie.expiresDate.map { $0 > Date() } ?? true)
                && (!cookie.isSecure || url.scheme == "https")
        }
        for (key, value) in HTTPCookie.requestHeaderFields(with: valid) { request.setValue(value, forHTTPHeaderField: key) }
    }

    public func rpc(_ method: String, params: [String: JSONValue] = [:]) async throws -> JSONValue {
        try Task.checkCancellation()
        guard let socket else { throw BotsError.disconnected }
        sequence += 1; let id = sequence
        let packet = JSONValue.object(["jsonrpc": .string("2.0"), "id": .number(Double(id)), "method": .string(method), "params": .object(params)])
        let data = try packet.data()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending[id] = continuation
                deadlines[id] = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 30_000_000_000)
                    guard !Task.isCancelled else { return }
                    await self?.finish(id, result: .failure(BotsError.uncertain))
                }
                Task { [weak self] in
                    // Hermes reads text frames; binary JSON closes the socket.
                    do { try await socket.send(.string(String(decoding: data, as: UTF8.self))) }
                    catch { await self?.finish(id, result: .failure(BotsError.uncertain)) }
                }
            }
        // Once registered, the packet may have left the process. Cancellation
        // cannot establish that a mutation was rejected by the server.
        } onCancel: { Task { await self.finish(id, result: .failure(BotsError.uncertain)) } }
    }

    public func answerServerRequest(id: String, result: JSONValue) async throws {
        try Task.checkCancellation()
        guard let socket else { throw BotsError.disconnected }
        let data = try JSONValue.object(["jsonrpc": .string("2.0"), "id": .string(id), "result": result]).data()
        do { try await socket.send(.string(String(decoding: data, as: UTF8.self))) }
        catch { throw BotsError.uncertain }
    }

    public func declineServerRequest(id: String, method: String) async {
        guard socket != nil, let response = declines.response(id: id, method: method) else { return }
        await writeDecline(response)
    }

    private func writeDecline(_ response: JSONValue) async {
        guard let socket else { return }
        if let data = try? response.data() { try? await socket.send(.string(String(decoding: data, as: UTF8.self))) }
    }

    private func advertiseCapabilities(epoch: Int) async {
        guard epoch == generation else { return }
        let result = (try? await rpc("client.capabilities", params: ["server_requests": .bool(true)])) ?? .null
        guard epoch == generation else { return }
        for response in declines.capabilities(result) {
            guard epoch == generation else { return }
            await writeDecline(response)
        }
    }

    private func finish(_ id: Int, result: Result<JSONValue, Error>) {
        deadlines.removeValue(forKey: id)?.cancel()
        pending.removeValue(forKey: id)?.resume(with: result)
    }
    private func failPending(_ error: Error) { for id in Array(pending.keys) { finish(id, result: .failure(error)) } }

    private func receive(_ socket: URLSessionWebSocketTask, epoch: Int) async {
        do {
            while !Task.isCancelled {
                let message = try await socket.receive()
                guard epoch == generation else { return }
                let data: Data
                switch message { case .data(let d): data = d; case .string(let s): data = Data(s.utf8); @unknown default: continue }
                let value = try JSONValue.decode(data)
                if value["method"] == .null, let numeric = value["id"].number, let id = Int(exactly: numeric) {
                    if value["error"] != .null {
                        let code = value["error"]["code"].number.flatMap(Int.init(exactly:)) ?? -1
                        finish(id, result: .failure(code == -32601 ? BotsError.unsupported : BotsError.rpc(code, "")))
                    } else { finish(id, result: .success(value["result"])) }
                } else {
                    if value["params"]["type"].string == "gateway.ready", !capabilitiesAdvertised {
                        capabilitiesAdvertised = true
                        Task { await self.advertiseCapabilities(epoch: epoch) }
                    }
                    if value["params"]["type"].string == "request.cancel", let id = value["params"]["payload"]["id"].string { declines.cancel(id) }
                    emitter.yield(value)
                }
            }
        } catch {
            guard epoch == generation else { return }
            self.socket = nil; failPending(BotsError.uncertain)
            emitter.yield(.object(["method": .string("connection.closed")]))
        }
    }
}

import Foundation

public struct ServerProfile: Codable, Equatable, Sendable {
    public var name: String
    public var url: String
    public var username: String
    public init(name: String = "My Hermes", url: String = "", username: String = "admin") {
        self.name = name; self.url = url; self.username = username
    }
    public func validatedURL() throws -> URL { try AddressPolicy.normalize(url) }
}

public enum AddressPolicy {
    public static let exampleAddress = "https://hermes.example.com"
    // Signed development/private bundles opt into exact HTTP hosts. Shipping
    // bundles have no allowlist, so the default policy is HTTPS only.
    public static var developmentHTTPHosts: Set<String> {
        Set((Bundle.main.object(forInfoDictionaryKey: "TroupeDevelopmentHTTPHosts") as? [String] ?? []).map { $0.lowercased() })
    }

    public static func normalize(_ address: String, allowingHTTPHosts: Set<String> = developmentHTTPHosts) throws -> URL {
        guard var c = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = c.host, !host.isEmpty, c.user == nil, c.password == nil,
              c.query == nil, c.fragment == nil,
              c.scheme == "https" || (c.scheme == "http" && allowingHTTPHosts.contains(host.lowercased())) else { throw BotsError.invalidAddress }
        // ATS exceptions name an exact lowercase DNS host. Do not accept
        // sibling tailnet hosts, subdomains, IP aliases, or trailing dots.
        if c.scheme == "http" { c.host = host.lowercased() }
        while c.path.hasSuffix("/") { c.path.removeLast() }
        guard let url = c.url else { throw BotsError.invalidAddress }; return url
    }
    public static func endpoint(_ base: URL, _ path: String) throws -> URL {
        guard path.hasPrefix("/"), !path.hasPrefix("//"),
              let result = URL(string: base.absoluteString + path), result.host == base.host,
              result.scheme == base.scheme, result.port == base.port else { throw BotsError.invalidAddress }
        return result
    }
    public static func segment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
    }
}

public struct Bot: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var description: String
    public var preview: String
    public var lastActive: Double
    public var canonicalID: String?
    public var resolvedID: String?
    public var metadata: [String: JSONValue]
    public var metadataRevision: Int?
    public var isPinned: Bool { metadata["pinned"]?.bool == true }
    public var isHidden: Bool { metadata["hidden"]?.bool == true }
    public var displayPreview: String { ChatMessage.previewText(preview) }
    public var color: String { metadata["color"]?.string ?? Self.palette[appearanceIndex % 6] }
    public var shape: Int {
        guard let raw = metadata["personal_bots_shape"]?.number.flatMap(Int.init(exactly:)) else { return appearanceIndex % 6 }
        if Self.shapeNames.indices.contains(raw) { return raw }
        // Preserve the legacy fallback for unknown IDs from other clients.
        return ((raw % 6) + 6) % 6
    }
    public var appearanceIndex: Int { Int(id.utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 } % 600) }
    // Append presets without changing the original six automatic appearances.
    public static let shapeNames = ["Pebble", "Square", "Star", "Clover", "Oval", "Gem",
                                    "Circle", "Heart", "Triangle", "Diamond", "Flower", "Scallop"]
    public static let colorNames = ["Red", "Teal", "Orange", "Pink", "Brown", "Cream",
                                    "Blue", "Purple", "Lavender", "Green", "Lime", "Yellow"]
    public static let palette = ["#FF2545", "#08B8AC", "#FFA300", "#F32BA4", "#966B3C", "#FAFAF7",
                                 "#458BFF", "#9B5EFF", "#C3A6FF", "#35C978", "#B9E64C", "#FFD84D"]

    public static func roster(_ value: JSONValue) throws -> [Bot] {
        guard let rows = value["profiles"].array else { throw BotsError.invalidResponse }
        return try rows.map { row in
            guard let id = row["name"].string, !id.isEmpty else { throw BotsError.invalidResponse }
            let meta = row["ui_meta"]["hermes-bots"].object ?? [:]
            let name = [meta["title"]?.string, row["display_name"].string, id].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first(where: { !$0.isEmpty }) ?? id
            let canonical = row["canonical_session"]
            var revision: Int?
            if row["ui_meta_revisions"].object != nil {
                let value = row["ui_meta_revisions"]["hermes-bots"]
                if value == .null { revision = 0 }
                else {
                    guard let number = value.number, let exact = Int(exactly: number), exact >= 0 else { throw BotsError.invalidResponse }
                    revision = exact
                }
            }
            let activity = canonical["last_active"].number ?? row["last_session"]["last_active"].number ?? 0
            return Bot(id: id, name: name, description: row["description"].string ?? "",
                preview: canonical["preview"].string ?? row["last_session"]["preview"].string ?? "Start a conversation",
                lastActive: activity.isFinite && (0...253402300799).contains(activity) ? activity : 0,
                canonicalID: canonical["id"].string, resolvedID: canonical["resolved_id"].string, metadata: meta,
                metadataRevision: revision)
        }.sorted { a, b in a.isPinned != b.isPinned ? a.isPinned : a.lastActive != b.lastActive ? a.lastActive > b.lastActive : a.id < b.id }
    }

    public static func slug(_ name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return folded.split(whereSeparator: { !$0.isASCII || (!$0.isLetter && !$0.isNumber) }).joined(separator: "-")
    }

    public static let samples: [Bot] = {
        let names = ["Welcome Bot", "nudge", "health", "planner", "mail", "budget", "discover", "habits", "home", "travel", "dev"]
        let previews = ["What would you like to do?", "Your week is ready to review.", "A small check-in for today.", "Your bots are all set.", "I've prepared a draft for your review.", "Here are the next steps to consider.", "A few interesting things this weekend.", "The answers are ready to review.", "Two questions to chew on.", "A new route worth exploring.", "Your project is ready to continue."]
        let colors = ["#FAFAF7", "#FF2545", "#08B8AC", "#FF2545", "#08B8AC", "#FFA300", "#F32BA4", "#FFA300", "#966B3C", "#F32BA4", "#FAFAF7"]
        let shapes = [0, 4, 3, 0, 1, 2, 3, 4, 5, 1, 3]
        return names.enumerated().map { i, n in
            Bot(id: slug(n), name: n, description: "Your personal \(n) bot", preview: previews[i],
                lastActive: Date().timeIntervalSince1970 - (i < 3 ? 3600 : i < 5 ? 86400 : 172800), canonicalID: "sample-\(i)", resolvedID: nil,
                metadata: ["pinned": .bool(i < 3), "color": .string(colors[i]), "personal_bots_shape": .number(Double(shapes[i]))], metadataRevision: nil)
        }
    }()
}

public struct BotDetails: Equatable, Sendable {
    public let botID: String
    public let description: String
    public let soul: String

    public init(_ value: JSONValue, botID: String) throws {
        guard let fields = value.object, value["error"] == .null,
              let description = fields["description"], let soul = fields["soul"],
              description == .null || description.string != nil,
              soul == .null || soul.string != nil else { throw BotsError.invalidResponse }
        self.botID = botID; self.description = description.string ?? ""; self.soul = soul.string ?? ""
    }
}

public enum CanonicalChat {
    /// A network failure or contradictory roster is never permission to fork a forever-chat.
    public static func resolve(bot: Bot, response: JSONValue) throws -> String? {
        guard let rows = response.array ?? response["sessions"].array else { throw BotsError.invalidResponse }
        let matches = rows.filter { ($0["root_title"].string ?? $0["title"].string) == "Bot Chat" }
        guard matches.count <= 1 else { throw BotsError.canonicalConflict }
        if let row = matches.first {
            guard let id = row["id"].string ?? row["session_id"].string, !id.isEmpty else { throw BotsError.invalidResponse }
            if let known = bot.canonicalID, id != known { throw BotsError.canonicalConflict }
            return row["resolved_id"].string ?? id
        }
        guard bot.canonicalID == nil, rows.isEmpty else { throw BotsError.canonicalConflict }
        return nil
    }
}

public struct ChatMessage: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var role: String
    public var text: String
    public var executedModel: String?
    public var executedProvider: String?
    public var displayKind: String?
    public init(id: String = UUID().uuidString, role: String, text: String, executedModel: String? = nil, executedProvider: String? = nil, displayKind: String? = nil) {
        self.id = id; self.role = role; self.text = text; self.executedModel = executedModel; self.executedProvider = executedProvider; self.displayKind = displayKind
    }
    public func retainingExecution(from messages: [ChatMessage]) -> ChatMessage {
        guard role == "assistant", executedModel == nil,
              let prior = messages.first(where: { $0.id == id && $0.role == role && $0.text == text && $0.executedModel != nil }) else { return self }
        var result = self; result.executedModel = prior.executedModel; result.executedProvider = prior.executedProvider
        return result
    }
    public static func retainingExecution(in messages: [ChatMessage], from previous: [ChatMessage]) -> [ChatMessage] {
        var known: [String: ChatMessage] = [:]
        for message in previous where message.executedModel != nil && known[message.id] == nil { known[message.id] = message }
        return messages.map { message in
            guard let prior = known[message.id] else { return message }
            return message.retainingExecution(from: [prior])
        }
    }
    public var isConversationMessage: Bool { Self.isConversationRole(role) }
    public static func isConversationRole(_ role: String) -> Bool { role == "user" || role == "assistant" }

    /// Presentation only: keep the original role/text for delivery reconciliation.
    public func displayMessage(streaming: Bool = false) -> ChatMessage? {
        guard isConversationMessage, displayKind != "hidden", displayKind != "internal_notification",
              Self.schedulerOutput(text) == nil else { return nil }
        let scheduled = Self.schedulerText(text, streaming: streaming)
        let visible = Self.imageAttachmentText(scheduled)
        guard !visible.isEmpty else { return nil }
        return ChatMessage(id: id, role: role, text: visible, executedModel: executedModel, executedProvider: executedProvider, displayKind: displayKind)
    }

    /// Roster previews and delivery comparisons can read the scheduler output;
    /// conversation bubbles hide the internal envelope and show the bot's reply.
    public static func displayText(_ text: String, streaming: Bool = false) -> String {
        imageAttachmentText(schedulerText(text, streaming: streaming))
    }

    /// Roster excerpts lose line breaks and may end midway through a reference.
    /// Prefer the caption; never infer an image type from a truncated path.
    public static func previewText(_ text: String) -> String {
        let visible = displayText(text, streaming: text.hasPrefix("[Cronjob \""))
        guard !visible.isEmpty else { return text.isEmpty ? "" : "Scheduled update" }
        guard !visible.hasPrefix("```"), !visible.hasPrefix("~~~"),
              let marker = visible.range(of: #"(?<!\S)@file:(?=[/`"']|attachments/|images/)"#, options: .regularExpression) else { return visible }
        let value = visible[marker.upperBound...]
        let caption = visible[..<marker.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        if !caption.isEmpty, caption != "📎" { return caption }
        let path: String
        if let quote = value.first, ["`", "\"", "'"].contains(quote) {
            guard let end = value.dropFirst().firstIndex(of: quote) else { return "📎 Attachment" }
            path = String(value[...end])
        } else {
            path = String(value.prefix(while: { !$0.isWhitespace }))
        }
        let reference = "@file:" + path
        let formatted = imageAttachmentText(reference)
        return formatted == reference ? "📎 Attachment" : formatted
    }

    private static func schedulerOutput(_ text: String) -> String? {
        let prefix = "[Cronjob \""
        let suffix = "\" output — scheduled job, not the user. Review it, act on anything that needs action, and summarize for the chat.]"
        guard text.hasPrefix(prefix) else { return nil }
        let lineEnd = text.firstIndex(where: { $0.isNewline }) ?? text.endIndex
        let header = String(text[..<lineEnd]).trimmingCharacters(in: .newlines)
        if header.hasPrefix(prefix), header.hasSuffix(suffix), header.count > prefix.count + suffix.count {
            return String(text[lineEnd...].drop(while: { $0.isNewline }))
        }
        return nil
    }

    private static func schedulerText(_ text: String, streaming: Bool) -> String {
        if let output = schedulerOutput(text) { return output }
        let prefix = "[Cronjob \""
        // Streamed headers and truncated roster previews must not flash their
        // instructions before a complete header and output have arrived.
        if streaming, !text.isEmpty,
           prefix.hasPrefix(text) || (text.hasPrefix(prefix) && !text.contains(where: { $0.isNewline })) { return "" }
        return text
    }

    /// Hide only standalone Hermes image references and their generated binary
    /// context. Preserve raw history, document attachments and quoted examples.
    private static func imageAttachmentText(_ text: String) -> String {
        guard text.contains("@file:") else { return text }
        let reference = #"@file:(?:`([^`]+)`|"([^"]+)"|'([^']+)'|([^\s()\[\]{}<>"'`]+))"#
        guard let pattern = try? NSRegularExpression(pattern: "^(?:" + reference + ")$") else { return text }
        let extensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif", "bmp", "tif", "tiff", "svg", "ico"]
        var fence: (marker: Character, length: Int)?
        var changed = false
        var result: [String] = []
        var labels: Set<String> = []
        var contextHeading: Int?
        var formattedContextImage = false
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let spaces = line.prefix(while: { $0 == " " }).count
            let indented = spaces >= 4 || line.dropFirst(spaces).first == "\t"
            if let active = fence {
                let markers = trimmed.prefix(while: { $0 == active.marker }).count
                if !indented, markers >= active.length,
                   trimmed.dropFirst(markers).allSatisfy(\.isWhitespace) { fence = nil }
                result.append(line); continue
            }
            guard !indented else { result.append(line); continue }
            if let marker = trimmed.first, marker == "`" || marker == "~" {
                let markers = trimmed.prefix(while: { $0 == marker }).count
                if markers >= 3, marker != "`" || !trimmed.dropFirst(markers).contains("`") {
                    fence = (marker, markers)
                    result.append(line); continue
                }
            }
            if trimmed == "--- Attached Context ---" {
                contextHeading = result.count
                formattedContextImage = false
            }
            let metadata = trimmed.hasPrefix("📎 @file:")
            let candidate: String
            if metadata, let end = trimmed.range(of: " (image/") {
                candidate = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<end.lowerBound])
            } else { candidate = trimmed }
            let range = NSRange(candidate.startIndex..., in: candidate)
            guard let match = pattern.firstMatch(in: candidate, range: range),
                  let pathRange = (1...4).compactMap({ Range(match.range(at: $0), in: candidate) }).first else {
                result.append(line); continue
            }
            let path = String(candidate[pathRange])
            let url = URL(fileURLWithPath: path)
            guard path.hasPrefix("/"), path.contains("/attachments/") || path.contains("/images/"),
                  extensions.contains(url.pathExtension.lowercased()) else { result.append(line); continue }
            if metadata {
                let suffix = " — binary file, not inlined as text. It is available on disk at `\(path)`. Use your tools to work with it (read or convert it, extract its text, or view/render it as needed); do not tell the user the file type is unsupported."
                guard trimmed.hasSuffix(suffix) else { result.append(line); continue }
                formattedContextImage = contextHeading != nil
            }
            changed = true
            if labels.insert(path).inserted { result.append("📷 Image uploaded: \(url.lastPathComponent)") }
        }
        guard changed else { return text }
        // Remove only a generated image-only section heading. User-written
        // headings and context with document content remain literal.
        if let heading = contextHeading, formattedContextImage,
           result[(heading + 1)...].allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || $0.hasPrefix("📷 Image uploaded: ") }) {
            result.remove(at: heading)
        }
        return result.joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    /// Render conversation text, never embedded tool calls/results or other
    /// model-only blocks. JSON in a normal text reply is still valid content.
    public static func textContent(_ value: JSONValue) -> String {
        if let text = value.string { return text }
        if let blocks = value.array { return blocks.map(textContent).filter { !$0.isEmpty }.joined(separator: "\n") }
        if let type = value["type"].string, !["text", "input_text", "output_text"].contains(type) { return "" }
        return value.text
    }

    public static func history(_ value: JSONValue) throws -> [ChatMessage] {
        guard let rows = value["messages"].array else { throw BotsError.invalidResponse }
        return rows.enumerated().compactMap { i, row in
            let role = row["role"].string ?? "assistant"
            guard isConversationRole(role) else { return nil }
            guard row["display_kind"].string != "hidden" else { return nil }
            let content = row["display_content"] == .null ? (row["content"] == .null ? row["text"] : row["content"]) : row["display_content"]
            let text = textContent(content)
            guard !text.isEmpty else { return nil }
            return ChatMessage(id: row["id"].string ?? row["id"].numericIdentifier ?? row["row_id"].numericIdentifier ?? "history-\(i)", role: role, text: text, displayKind: row["display_kind"].string)
        }
    }
}

/// A bounded physical-row page. Hidden/tool rows still count toward offsets,
/// but only conversation text enters the presentation/cache.
public struct HistoryPage: Sendable {
    public static let size = 100
    public static let cacheLimit = 80
    public let rowIDs: [String]
    public let messages: [ChatMessage]
    public let offset: Int
    public let limit: Int
    public var hasMore: Bool { rowIDs.count == limit }
    public init(_ value: JSONValue) throws {
        guard let rows = value["messages"].array,
              let offset = value["pagination"]["offset"].number.flatMap(Int.init(exactly:)), offset >= 0,
              let limit = value["pagination"]["limit"].number.flatMap(Int.init(exactly:)), limit > 0,
              rows.count <= limit else { throw BotsError.invalidResponse }
        let ids = rows.compactMap { $0["id"].numericIdentifier ?? $0["row_id"].numericIdentifier ?? $0["id"].string }
        guard ids.count == rows.count, Set(ids).count == ids.count,
              ids.allSatisfy({ Int64($0).map { $0 > 0 } ?? false }) else { throw BotsError.invalidResponse }
        rowIDs = ids; messages = try ChatMessage.history(value); self.offset = offset; self.limit = limit
    }
}

/// Compact row identities preserve an older-reading window during tail refresh.
/// Offsets are hints: an older read must find its exact durable boundary first.
public struct HistoryWindow: Sendable {
    public private(set) var messages: [ChatMessage]
    public private(set) var rowIDs: [String]
    public private(set) var olderOffset = 0
    public private(set) var hasOlder = false
    public private(set) var latestRowID: String?
    public var olderBoundary: String? { rowIDs.first }
    public init(cached: [ChatMessage] = []) {
        messages = Array(cached.filter(\.isConversationMessage).suffix(HistoryPage.cacheLimit))
        // The display cache may contain optimistic or live snapshot IDs and
        // omits tool rows. Establish cursor identities from a server page only.
        rowIDs = []; hasOlder = !messages.isEmpty
    }
    public mutating func acceptLatest(_ page: HistoryPage) {
        let previous = Set(rowIDs)
        if page.hasMore, let common = page.rowIDs.first(where: { previous.contains($0) }), let index = rowIDs.firstIndex(of: common), index > 0 {
            let prefix = Array(rowIDs[..<index]); let keep = Set(prefix)
            messages = messages.filter { keep.contains($0.id) } + page.messages
            rowIDs = prefix + page.rowIDs
            // Keep the last observed boundary offset as a conservative hint.
            // New rows increase the true offset. Guessing a shift from a newer tail
            // can count arrivals twice after a deep older-page request.
        } else {
            messages = page.messages; rowIDs = page.rowIDs
            olderOffset = max(0, page.offset + page.rowIDs.count - 1); hasOlder = page.hasMore
        }
        latestRowID = page.rowIDs.compactMap(Int64.init).max().map(String.init) ?? "0"
    }
    public mutating func prepend(_ page: HistoryPage) throws {
        guard let boundary = olderBoundary, let index = page.rowIDs.firstIndex(of: boundary) else { throw BotsError.invalidResponse }
        let prefix = Array(page.rowIDs[..<index]); let keep = Set(prefix)
        guard Set(prefix).isDisjoint(with: Set(rowIDs)) else { throw BotsError.invalidResponse }
        messages = page.messages.filter { keep.contains($0.id) } + messages
        rowIDs = prefix + rowIDs
        olderOffset = max(0, page.offset + page.rowIDs.count - 1)
        hasOlder = page.hasMore
    }
}

public struct Decision: Identifiable, Equatable, Sendable {
    public static let serverMethods: Set<String> = ["approval", "clarify", "secret", "sudo"]
    public var id: String
    public var sessionID: String
    public var profile: String
    public var kind: String
    public var prompt: String
    public var queueID: String?
    public var isServerRequest: Bool
    public var questionID: String?
    public var allowedChoices: [String]
    public var credentialName: String? = nil
    public var isBrowserInput: Bool = false
    public var choices: [String] = []
    public var multiSelect: Bool = false
    /// Native gateway prompts are answered only within this execution generation.
    public var executionGeneration: Int? = nil
    public var isSensitive: Bool { kind == "secret" || kind == "sudo" }
    public static func parse(_ value: JSONValue, profile: String, session: String, serverID: String? = nil) -> Decision? {
        let kind = value["method"].string ?? value["type"].string ?? "approval"
        let payload = value["params"].object != nil ? value["params"] : value
        let id = serverID ?? payload["request_id"].string ?? value["id"].string
        guard let id, !id.isEmpty else { return nil }
        let sensitive = kind == "secret" || kind == "sudo"
        do { try validateQuestions(payload, kind: kind) }
        catch { return nil }
        // Credentials are only supported on Hermes's dedicated server request
        // channel, bound to this exact profile and runtime session.
        if sensitive {
            guard serverID != nil, !session.isEmpty,
                  payload["profile"].string == nil || payload["profile"].string == profile,
                  payload["session_id"].string == nil || payload["session_id"].string == session else { return nil }
        }
        var questionID: String?
        var questionPayload = payload
        let prompt: String
        if sensitive {
            prompt = kind == "sudo" ? (payload["command"].string ?? "Hermes needs your sudo password.")
                : (payload["prompt"].string ?? "Enter the credential requested by Hermes.")
        } else if !kind.contains("approval"), let questions = payload["questions"].array, !questions.isEmpty {
            let unanswered = questions.compactMap { row -> (String, String, JSONValue)? in
                guard let (qid, text) = questionIdentity(row), payload["answers"].object?[qid] == nil else { return nil }
                return (qid, text, row)
            }.first
            // Never turn an unaddressable batch into a whole-request answer.
            guard let unanswered else { return nil }
            questionID = unanswered.0; prompt = unanswered.1
            questionPayload = unanswered.2
        } else {
            prompt = payload["command"].string ?? payload["description"].string ?? payload["question"].string ?? payload["message"].string ?? "Hermes needs your input."
        }
        return Decision(id: id, sessionID: payload["session_id"].string ?? session, profile: payload["profile"].string ?? profile,
            kind: kind, prompt: prompt, queueID: payload["request_id"].string, isServerRequest: serverID != nil,
            questionID: questionID,
            allowedChoices: payload["choices"].array?.compactMap(\.string) ?? ["once", "deny"],
            credentialName: sensitive ? payload["env_var"].string : nil,
            isBrowserInput: kind == "secret" && payload["metadata"]["purpose"].string == "browser-input",
            choices: kind == "clarify" ? (questionPayload["choices"].array?.compactMap(\.string) ?? []) : [],
            multiSelect: kind == "clarify" && !(questionPayload["choices"].array ?? []).isEmpty && questionPayload["multi_select"].bool == true)
    }

    /// A malformed pending queue cannot establish that an uncertain action resolved.
    public static func snapshot(_ value: JSONValue, profile: String, session: String) throws -> [Decision] {
        var result: [Decision] = []
        let prompts = value["prompts"]
        guard prompts == .null || prompts.array != nil else { throw BotsError.invalidResponse }
        var promptIDs: Set<String> = []
        for row in prompts.array ?? [] {
            guard row.object != nil, let kind = row["kind"].string else { throw BotsError.invalidResponse }
            guard ["approval", "clarify"].contains(kind) else { continue }
            guard let id = row["prompt_id"].string, !id.isEmpty, promptIDs.insert(id).inserted,
                  let generation = row["execution_generation"].number.flatMap(Int.init(exactly:)), generation >= 0,
                  value["execution_generation"].number.flatMap(Int.init(exactly:)) == generation,
                  row["profile"] == .null || row["profile"].string == profile,
                  row["session_id"] == .null || row["session_id"].string == session,
                  let choices = row["choices"].array, choices.allSatisfy({ $0.string != nil }) else { throw BotsError.invalidResponse }
            var body = row.object ?? [:]
            body["type"] = .string(kind); body["request_id"] = .string(id)
            try validateQuestions(.object(body), kind: kind)
            guard var decision = parse(.object(body), profile: profile, session: session),
                  decision.questionID == nil else { throw BotsError.invalidResponse }
            decision.executionGeneration = generation
            result.append(decision)
        }
        let requests = value["open_requests"]
        guard requests == .null || requests.array != nil else { throw BotsError.invalidResponse }
        for row in requests.array ?? [] {
            guard row.object != nil, let method = row["method"].string else { throw BotsError.invalidResponse }
            guard serverMethods.contains(method) else { continue }
            guard let id = row["id"].string, !id.isEmpty, row["params"].object != nil else { throw BotsError.invalidResponse }
            try validateQuestions(row["params"], kind: method)
            if let decision = parse(row, profile: profile, session: session, serverID: id),
               !result.contains(where: { $0.id == decision.id || (decision.queueID != nil && $0.queueID == decision.queueID) }) { result.append(decision) }
        }
        for key in ["pending_approval", "pending_clarify"] where value[key] != .null {
            guard var payload = value[key].object, let id = payload["request_id"]?.string ?? payload["id"]?.string, !id.isEmpty else { throw BotsError.invalidResponse }
            let kind = key == "pending_approval" ? "approval" : "clarify"
            payload["type"] = .string(kind)
            try validateQuestions(.object(payload), kind: kind)
            if let decision = parse(.object(payload), profile: profile, session: session),
               !result.contains(where: { $0.queueID == decision.id || $0.id == decision.id }) { result.append(decision) }
        }
        return result
    }

    private static func questionIdentity(_ row: JSONValue) -> (String, String)? {
        let id = ["qid", "question_id", "id"].compactMap { row[$0].string?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        let text = ["question", "prompt", "text"].map { row[$0].text.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        guard let id, let text else { return nil }
        return (id, text)
    }

    private static func validateQuestions(_ payload: JSONValue, kind: String) throws {
        guard kind == "clarify" else { return }
        let questions = payload["questions"], answers = payload["answers"]
        guard questions == .null || questions.array != nil,
              answers == .null || answers.object != nil else { throw BotsError.invalidResponse }
        var ids: Set<String> = []
        try validateChoiceFields(payload)
        for row in questions.array ?? [] {
            guard let (id, _) = questionIdentity(row), ids.insert(id).inserted else { throw BotsError.invalidResponse }
            try validateChoiceFields(row)
        }
    }

    private static func validateChoiceFields(_ payload: JSONValue) throws {
        guard payload["choices"] == .null || payload["choices"].array != nil,
              payload["multi_select"] == .null || payload["multi_select"].bool != nil else { throw BotsError.invalidResponse }
        for choice in payload["choices"].array ?? [] {
            guard let text = choice.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw BotsError.invalidResponse }
        }
    }
}

public struct Routine: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var prompt: String
    public var schedule: String
    public var enabled: Bool
    public static func decode(_ value: JSONValue) throws -> [Routine] {
        guard let rows = value.array ?? value["jobs"].array else { throw BotsError.invalidResponse }
        return try rows.map { row in
            guard let id = row["id"].string else { throw BotsError.invalidResponse }
            return Routine(id: id, name: row["name"].string ?? id, prompt: row["prompt"].string ?? row["instruction"].string ?? "",
                schedule: row["schedule"].string ?? row["schedule"]["display"].string ?? row["schedule"]["expr"].string ?? "Custom schedule",
                enabled: row["enabled"].bool ?? !(row["paused"].bool ?? false))
        }
    }
}

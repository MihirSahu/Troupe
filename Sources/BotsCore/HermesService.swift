import Foundation

public struct HermesService: Sendable {
    public let api: any HermesAPI
    public init(api: any HermesAPI) { self.api = api }

    public func bots() async throws -> [Bot] { try Bot.roster(await api.rpc("profiles.list", params: [:])) }

    public func open(_ bot: Bot, createIfMissing: Bool = true, pending: PendingSubmission? = nil) async throws -> JSONValue {
        let lookup = try await api.rpc("session.list", params: ["profile": .string(bot.id), "title": .string("Bot Chat"), "include_hidden": .bool(true), "limit": .number(200)])
        let id: String
        if let existing = try CanonicalChat.resolve(bot: bot, response: lookup) { id = existing }
        else {
            guard createIfMissing else { throw BotsError.missingConversation }
            do {
                let created: JSONValue
                var native = false
                do {
                    created = try await api.rpc("session.create", params: ["profile": .string(bot.id), "title": .string("Bot Chat"), "hidden": .bool(true), "follow_profile_config": .bool(true), "source": .string("desktop"), "cols": .number(96)])
                } catch BotsError.rpc(4001, _) {
                    // The native owner rejects legacy launch fields before writing.
                    guard try await nativeRuntime() else { throw BotsError.unsupported }
                    native = true
                    created = try await api.rpc("session.create", params: ["profile": .string(bot.id), "request_id": .string(UUID().uuidString),
                        "title": .string("Bot Chat"), "hidden": .bool(true), "follow_profile_config": .bool(true), "source": .string("gui")])
                }
                // Resume looks up a durable key, not the short-lived runtime ID
                // returned alongside it by session.create.
                guard let value = created["stored_session_id"].string, !value.isEmpty,
                      let runtime = created["session_id"].string, !runtime.isEmpty else { throw BotsError.invalidResponse }
                // Creation is lazy. Persist the canonical title before opening,
                // so another client can discover this chat before its first turn.
                if !native {
                    let titled = try await api.rpc("session.title", params: ["profile": .string(bot.id), "session_id": .string(runtime), "title": .string("Bot Chat")])
                    guard titled["title"].string == "Bot Chat", titled["pending"].bool == false else { throw BotsError.uncertain }
                }
                id = value
            } catch {
                // Creation can race another device or lose its acknowledgement: read, never repeat the write.
                let freshBots = try await bots()
                guard let fresh = freshBots.first(where: { $0.id == bot.id }), let known = fresh.canonicalID else { throw error }
                id = fresh.resolvedID ?? known
            }
        }
        return try await resume(profile: bot.id, session: id, pending: pending)
    }

    public func resume(profile: String, session: String, pending: PendingSubmission? = nil) async throws -> JSONValue {
        let state = try await resumeHistory(profile: profile, session: session, pending: pending)
        guard let pending, pending.modelOverride != nil, let submission = pending.submissionID, var fields = state.object else { return state }
        if SubmissionIdentity.confirms(pending, snapshot: state, events: .null) {
            fields["delivery_submission_id"] = .string(submission); return .object(fields)
        }
        do {
            let epoch = state["replay_epoch"].string ?? pending.replayCursor?.epoch
            let sequence = epoch == pending.replayCursor?.epoch ? (pending.replayCursor?.sequence ?? 0) : 0
            var params: [String: JSONValue] = ["profile": .string(profile),
                "session_id": .string(pending.sessionKey ?? session), "last_sequence": .number(Double(sequence))]
            if let epoch { params["replay_epoch"] = .string(epoch) }
            var events = try await api.rpc("session.events.since", params: params)
            if events["snapshot_required"].bool == true,
               let currentEpoch = events["replay_epoch"].string, !currentEpoch.isEmpty, currentEpoch != epoch {
                // A legacy journal may have no epoch; a restarted gateway has a
                // different one. Negotiate once, never treat a replay gap as
                // evidence of delivery or skip missing events to manufacture it.
                params["replay_epoch"] = .string(currentEpoch); params["last_sequence"] = .number(0)
                events = try await api.rpc("session.events.since", params: params)
            }
            if SubmissionIdentity.confirms(pending, snapshot: state, events: events) { fields["delivery_submission_id"] = .string(submission) }
        } catch is CancellationError { throw CancellationError() }
        catch { /* Keep an uncertain override pending; never resubmit it or infer delivery from text. */ }
        return .object(fields)
    }

    private func resumeHistory(profile: String, session: String, pending: PendingSubmission?) async throws -> JSONValue {
        let state: JSONValue
        do {
            state = try await api.rpc("session.resume", params: ["profile": .string(profile), "session_id": .string(session), "source": .string("desktop"), "cols": .number(96), "inline_images": .bool(false), "omit_messages": .bool(true)])
        } catch BotsError.rpc(4001, _) {
            guard try await nativeRuntime() else { throw BotsError.unsupported }
            state = try await api.rpc("session.resume", params: ["profile": .string(profile), "session_id": .string(session), "omit_messages": .bool(true)])
        }
        guard state["messages_omitted"].bool == true else { return state }
        guard var fields = state.object,
              let key = state["session_key"].string ?? state["stored_session_id"].string, !key.isEmpty else { throw BotsError.invalidResponse }
        try Task.checkCancellation()
        let page = try await history(profile: profile, session: key)
        fields["messages"] = page["messages"]
        fields["history_page"] = page
        if let pending, pending.modelOverride == nil, let boundary = pending.afterRowID {
            // A compaction can copy an old ask to a new physical row. The
            // timeline cursor uses its logical FIRST row, so a copied ask
            // cannot acknowledge a new send. Only probe during recovery.
            fields["delivery_messages"] = .array([])
            do {
                let base = "/api/sessions/" + AddressPolicy.segment(key)
                let timeline = try await api.request(base + "/timeline?profile=" + AddressPolicy.segment(profile)
                    + "&limit=100&after_row_id=" + AddressPolicy.segment(boundary), method: "GET", body: nil)
                guard timeline["profile"].string == profile, let entries = timeline["entries"].array, entries.count <= 100 else { throw BotsError.invalidResponse }
                for entry in entries {
                    try Task.checkCancellation()
                    guard let rowID = entry["row_id"].numericIdentifier, Int64(rowID).map({ $0 > 0 }) == true else { throw BotsError.invalidResponse }
                    let row: JSONValue
                    if let recent = page["messages"].array?.first(where: { ($0["id"].numericIdentifier ?? $0["row_id"].numericIdentifier) == rowID }) { row = recent }
                    else {
                        // A long tool run can push the delivered ask out of the
                        // latest page. Read its exact logical prompt, not a full transcript.
                        let around = try await api.request(base + "/messages/around?profile=" + AddressPolicy.segment(profile)
                            + "&row_id=" + rowID + "&limit=1", method: "GET", body: nil)
                        guard around["profile"].string == profile, let rows = around["messages"].array, rows.count == 1,
                              (rows[0]["id"].numericIdentifier ?? rows[0]["row_id"].numericIdentifier) == rowID else { throw BotsError.invalidResponse }
                        row = rows[0]
                    }
                    guard row["role"].string == "user", row["display_kind"].string != "hidden" else { continue }
                    let text = ChatMessage.textContent(row["content"] == .null ? row["text"] : row["content"])
                    if pending.isConfirmed(in: [ChatMessage(id: rowID, role: "user", text: text)]) {
                        fields["delivery_messages"] = .array([.object(["id": .string(rowID), "role": .string("user"), "content": .string(text)])])
                        break
                    }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { /* Keep the journal pending; history remains readable. */ }
        }
        return .object(fields)
    }
    public func history(profile: String, session: String, offset: Int = 0) async throws -> JSONValue {
        guard offset >= 0 else { throw BotsError.invalidResponse }
        let result = try await api.request("/api/sessions/" + AddressPolicy.segment(session) + "/messages?profile=" + AddressPolicy.segment(profile)
            + "&limit=\(HistoryPage.size)&offset=\(offset)&order=latest&include_compacted=true&inline_images=false", method: "GET", body: nil)
        guard result["profile"].string == profile else { throw BotsError.invalidResponse }
        let page = try HistoryPage(result)
        guard page.offset == offset, page.limit == HistoryPage.size else { throw BotsError.invalidResponse }
        return result
    }
    public func olderHistory(profile: String, session: String, boundary: String, offset: Int) async throws -> HistoryPage {
        var cursor = offset
        // New replies can shift latest-relative offsets. Overlap pages until
        // the durable boundary is found; never silently skip a missing anchor.
        for _ in 0..<16 {
            try Task.checkCancellation()
            let page = try HistoryPage(await history(profile: profile, session: session, offset: cursor))
            if let index = page.rowIDs.firstIndex(of: boundary), index > 0 || !page.hasMore { return page }
            guard page.hasMore else { throw BotsError.invalidResponse }
            cursor += max(1, page.rowIDs.count - 1)
        }
        throw BotsError.invalidResponse
    }
    public func modelOptions(profile: String, session: String, refresh: Bool = false) async throws -> ModelCatalog {
        do {
            // Discovery is host-scoped. The stock dashboard may serve chat
            // without exposing native conversation controls.
            let runtime = try await api.rpc("runtime.describe", params: [:])
            guard runtime["capabilities"].array?.contains(.string("durable-admission-v1")) == true else { throw BotsError.unsupportedModelSelection }
            return try ModelCatalog(await api.rpc("model.options", params: ["profile": .string(profile), "session_id": .string(session),
                "explicit_only": .bool(true), "include_unconfigured": .bool(false), "refresh": .bool(refresh)]))
        } catch BotsError.unsupported {
            throw BotsError.unsupportedModelSelection
        }
    }

    private func nativeRuntime() async throws -> Bool {
        do {
            return try await api.rpc("runtime.describe", params: [:])["capabilities"].array?.contains(.string("durable-admission-v1")) == true
        } catch BotsError.unsupported { return false }
    }

    public func conversationModel(profile: String, session: String) async throws -> ConversationModelState {
        // Model and control reads must not transfer a forever-chat's full history.
        let snapshot = try await api.rpc("session.resume", params: ["profile": .string(profile), "session_id": .string(session), "omit_messages": .bool(true)])
        guard snapshot["session_id"].string == session else { throw BotsError.invalidResponse }
        return try await conversationModel(profile: profile, snapshot: snapshot)
    }

    public func conversationModel(profile: String, snapshot: JSONValue) async throws -> ConversationModelState {
        let configuration = try await api.rpc("profiles.describe", params: ["name": .string(profile)])
        var resolved = snapshot
        if snapshot["info"]["provider"].string == "custom" {
            // Agent metadata names the runtime class; the picker resolves its
            // endpoint to the configured provider identity. Compare that same
            // identity when verifying a saved selection or Bot default.
            guard let session = snapshot["session_id"].string, !session.isEmpty,
                  var fields = snapshot.object, var info = snapshot["info"].object else { throw BotsError.invalidResponse }
            let inventory = try await api.rpc("model.options", params: ["profile": .string(profile), "session_id": .string(session),
                "explicit_only": .bool(true), "include_unconfigured": .bool(false), "refresh": .bool(false)])
            guard inventory["model"].string == snapshot["info"]["model"].string,
                  let provider = inventory["provider"].string, !provider.isEmpty else { throw BotsError.invalidResponse }
            info["provider"] = .string(provider); fields["info"] = .object(info); resolved = .object(fields)
        }
        return try ConversationModelState(snapshot: resolved, configuration: configuration)
    }

    public func selectModel(profile: String, session: String, state: ConversationModelState, route: ModelRoute?, requestID: String = UUID().uuidString) async throws -> ConversationModelState {
        guard !state.running else { throw BotsError.modelSelectionBusy }
        let desired = route ?? state.botDefault
        try Task.checkCancellation()
        do {
            let result = try await api.rpc("session.mutate", params: ["profile": .string(profile), "session_id": .string(session),
                "request_id": .string(requestID), "expected_revision": .number(Double(state.revision)),
                "expected_generation": .number(Double(state.generation)), "operation": .string("model"), "payload": desired.wire])
            if ["preview", "confirmation_required"].contains(result["status"].string ?? "") { throw BotsError.modelSelectionConfirmation }
            if result["status"].string == "deferred" { throw BotsError.uncertainModelSelection }
        } catch BotsError.unsupported { throw BotsError.unsupportedModelSelection }
        catch BotsError.uncertain { /* Read the committed state; never repeat the write. */ }
        catch BotsError.disconnected { /* A lost acknowledgement can follow a commit. */ }
        catch BotsError.rpc(-32603, _) { /* Internal errors can follow a committed mutation. */ }
        do {
            let saved = try await conversationModel(profile: profile, session: session)
            guard saved.current == desired else { throw BotsError.uncertainModelSelection }
            return saved
        } catch { throw BotsError.uncertainModelSelection }
    }

    public func respondToNativePrompt(_ decision: Decision, answer: String) async throws {
        guard let generation = decision.executionGeneration, generation >= 0,
              !decision.id.isEmpty, !decision.profile.isEmpty, !decision.sessionID.isEmpty,
              ["approval", "clarify"].contains(decision.kind) else { throw BotsError.invalidResponse }
        if decision.kind == "approval" {
            guard ["once", "deny"].contains(answer), decision.allowedChoices.contains(answer) else { throw BotsError.invalidResponse }
        }
        let method = decision.kind == "approval" ? "approval.respond" : "clarify.respond"
        var params: [String: JSONValue] = ["profile": .string(decision.profile), "session_id": .string(decision.sessionID),
            "execution_generation": .integer(Int64(generation)), "prompt_id": .string(decision.id)]
        params[decision.kind == "approval" ? "choice" : "answer"] = .string(answer)
        let result: JSONValue
        do { result = try await api.rpc(method, params: params) }
        catch BotsError.rpc(-32603, _) { throw BotsError.uncertain }
        guard ["resolved", "already_resolved"].contains(result["status"].string ?? ""),
              result["prompt_id"].string == decision.id else { throw BotsError.uncertain }
    }

    public func send(profile: String, session: String, text: String, queued: Bool, submissionID: String? = nil) async throws -> JSONValue {
        var params: [String: JSONValue] = ["profile": .string(profile), "session_id": .string(session), "text": .string(text)]
        if queued { params["queued"] = .bool(true) }
        if let submissionID { params["submission_id"] = .string(submissionID) }
        return try await api.rpc("prompt.submit", params: params)
    }
    public func stop(profile: String, session: String) async throws {
        var params: [String: JSONValue] = ["profile": .string(profile), "session_id": .string(session)]
        if try await nativeRuntime() {
            let state = try await api.rpc("session.resume", params: ["profile": .string(profile), "session_id": .string(session), "omit_messages": .bool(true)])
            guard state["session_id"].string == session,
                  let generation = state["execution_generation"].number.flatMap(Int.init(exactly:)), generation >= 0 else { throw BotsError.invalidResponse }
            params["execution_generation"] = .integer(Int64(generation))
        }
        // Native Hermes refuses an interruption without the current generation.
        // Never retry a refusal against a newer turn automatically.
        _ = try await api.rpc("session.interrupt", params: params)
    }
    public func details(_ bot: Bot) async throws -> BotDetails {
        try BotDetails(await api.rpc("profiles.describe", params: ["name": .string(bot.id)]), botID: bot.id)
    }
    public func attach(profile: String, session: String, name: String, mime: String, data: Data) async throws -> String {
        guard !data.isEmpty, data.count <= 12 * 1024 * 1024 else { throw BotsError.invalidAttachment }
        // Keep recognized image uploads identifiable for text labels and backup
        // exclusions even when an imported file has no useful extension.
        let imageExtensions = ["image/jpeg": "jpg", "image/png": "png", "image/gif": "gif", "image/webp": "webp",
                               "image/heic": "heic", "image/heif": "heif", "image/avif": "avif", "image/bmp": "bmp",
                               "image/tiff": "tiff", "image/svg+xml": "svg", "image/x-icon": "ico", "image/vnd.microsoft.icon": "ico"]
        let knownExtensions = Set(imageExtensions.values).union(["jpeg", "tif"])
        let suffix = imageExtensions[mime.lowercased()]
        let uploadName = suffix.map { knownExtensions.contains(URL(fileURLWithPath: name).pathExtension.lowercased()) ? name : name + "." + $0 } ?? name
        let result = try await api.rpc("file.attach", params: ["profile": .string(profile), "session_id": .string(session),
            "name": .string(uploadName), "path": .string(""), "data_url": .string("data:\(mime);base64,\(data.base64EncodedString())")])
        if let ref = result["ref_text"].string?.trimmingCharacters(in: .whitespacesAndNewlines),
           ref.hasPrefix("@file:"), ref.count > "@file:".count { return ref }
        if let path = [result["ref_path"], result["path"]].compactMap(\.string)
            .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }).first(where: { !$0.isEmpty }) {
            let delimiters = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "()[]{}<>\"'`"))
            if path.rangeOfCharacter(from: delimiters) == nil { return "@file:\(path)" }
            // Match Hermes's reference grammar: wrap the complete path in a
            // delimiter it doesn't contain, so spaces/brackets aren't split.
            for quote in ["`", "\"", "'"] where !path.contains(quote) { return "@file:\(quote)\(path)\(quote)" }
        }
        throw BotsError.invalidResponse
    }
    public func routines(profile: String) async throws -> [Routine] { try Routine.decode(await api.request(path(profile: profile), method: "GET", body: nil)) }
    public func runs(profile: String, routine: Routine) async throws -> JSONValue {
        try await api.request(path(profile: profile, id: routine.id, suffix: "/runs") + "&limit=20", method: "GET", body: nil)
    }
    private func path(profile: String, id: String? = nil, suffix: String = "") -> String {
        "/api/cron/jobs" + (id.map { "/" + AddressPolicy.segment($0) } ?? "") + suffix + "?profile=" + AddressPolicy.segment(profile)
    }
}

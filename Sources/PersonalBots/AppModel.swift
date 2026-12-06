import Foundation
import SwiftUI
import Observation
import UniformTypeIdentifiers
import ImageIO
import BotsCore

struct StagedAttachment: Identifiable {
    let id = UUID()
    let name: String
    let reference: String
    var preview: CGImage? = nil

    static func imagePreview(_ data: Data, mime: String) -> CGImage? {
        guard mime.lowercased().hasPrefix("image/"),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        // Decode only a small, orientation-correct thumbnail. Neither the
        // original image bytes nor this preview are written to the local cache.
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 256
        ] as CFDictionary)
    }
}

struct AttachmentTarget: Hashable, Identifiable {
    var id: Self { self }
    let botID: String
    let connection: UUID
    let selection: UUID
}

/// A confirmation belongs to one selected conversation and one journal entry.
struct UnconfirmedSend: Equatable {
    let botID: String
    let connection: UUID
    let selection: UUID
    let revision: UUID
    let submission: PendingSubmission

    var previewText: String {
        guard let draft = submission.draft else { return submission.text }
        guard draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return draft }
        return submission.attachmentIDs.isEmpty ? submission.text : "Message with attachments"
    }
}

@MainActor @Observable
final class AppModel {
    enum RoutineLoadState: Equatable { case notLoaded, loading, loaded, failed(String) }
    var bots: [Bot] = []
    var selected: Bot?
    var messages: [ChatMessage] = []
    var decisions: [Decision] = []
    var routines: [Routine] = []
    private(set) var routineLoadState = RoutineLoadState.notLoaded
    var working = false
    var connected = false
    var connecting = false
    var loadingChat = false
    private(set) var loadingOlder = false
    private(set) var historyIssue: String?
    var hasOlderHistory: Bool { historyWindow?.hasOlder == true && !demo }
    private var historyWindow: HistoryWindow?
    private var historyEpoch = UUID()
    private var needsSnapshotRefresh = false
    private var openingActivity: Set<String> = []
    private var openingUnscopedActivity = false
    var sending = false
    var demo = false
    var notice: String?
    private(set) var connectionIssue: String?
    private(set) var conversationIssue: String?
    var connectionSettingsLocked: Bool { connected || connecting || reconnectTask != nil }
    var connectionStatus: String? {
        if demo { return nil }
        if connecting { return "Connecting to Hermes…" }
        if !connected { return connectionIssue ?? (bots.isEmpty ? nil : "Offline · saved chats available") }
        return connectionIssue
    }
    var activity: [String] = []
    var draft = ""
    private(set) var conversationModel: ConversationModelState?
    private(set) var changingModel = false
    private(set) var modelSelectionNeedsRefresh = false
    private var modelStateEpoch = UUID()
    var selectedModel: ModelRoute? { conversationModel?.selection }
    private(set) var attachments: [StagedAttachment] = []
    var attaching = false
    var profile: ServerProfile {
        didSet {
            // An error from the previous server or account says nothing about this
            // one. Show the permission reminder instead when it's needed.
            if profile.url != oldValue.url || profile.username != oldValue.username,
               !connected, !connecting, !localCleanupNeeded, !editingConnection {
                let issue = profile.url.isEmpty || hasAISharingConsent ? nil : AISharingConsent.requiredMessage
                if connectionIssue != issue { connectionIssue = issue }
            }
        }
    }
    private(set) var aiSharingConsent: AISharingConsent?
    var hasAISharingConsent: Bool { aiSharingConsent?.covers(profile) == true }
    var canAllowAISharing: Bool {
        !connected && !connecting && !localCleanupNeeded && !profile.username.isEmpty && (try? profile.validatedURL()) != nil
    }
    private(set) var localCleanupNeeded = false
    private var pendingCredentialRemovals: Set<String> = []
    var hasUnreadableCache: Bool { local.unreadable }
    var uncertainBots: Set<String> = []
    var deciding: Set<String> = []
    var uncertainDecisions: Set<String> = []
    private let local: LocalStore
    private var persistenceFailed = false
    private let credentials: CredentialAccess
    private let makeTransport: (URL) -> any HermesConnection
    private var transport: (any HermesConnection)?
    private var service: HermesService?
    private var eventsTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var epoch = UUID()
    var connectionID: UUID { epoch }
    func isCurrentConnection(_ id: UUID?) -> Bool { connected && id == epoch }
    private var selectionEpoch = UUID()
    private var resumeEpoch = UUID()
    private var rosterEpoch = UUID()
    private var routinesEpoch = UUID()
    private var reconnectEpoch = UUID()
    private var editingConnection = false
    // Reconnect within this login session without asking Keychain on each retry.
    // This never enters LocalStore and is discarded on edit, preview or sign-out.
    private var reconnectCredential: (server: String, login: SavedCredential)?
    private var currentSessionLogin: SavedCredential? {
        guard let credential = reconnectCredential, credential.server == profile.url,
              credential.login.username == profile.username else { return nil }
        return credential.login
    }
    private var sessionID: String?
    private var sessionKey: String?
    private var replayCursor: ReplayCursor?
    private struct RunningConversation {
        let sessionID: String
        var working: Bool
        var revision = UUID()
    }
    // Transient connection state, never persisted as a claim that a bot is busy.
    private var runningConversations: [String: RunningConversation] = [:]
    var conversationReady: Bool {
        connected && !loadingChat && selected != nil && (demo || (sessionID != nil && sessionKey != nil))
    }
    var conversationRecoveryNeeded: Bool {
        // This value is also the recovery task's identity. Busy flags must not
        // turn it off while that same task is awaiting its own snapshot.
        guard connected, !demo, let selected else { return false }
        return !conversationReady || conversationIssue != nil
            || needsSnapshotRefresh || uncertainBots.contains(selected.id) || !uncertainDecisions.isEmpty
    }
    private var uncertainText: [String: PendingSubmission] = [:]
    private var uncertainRevisions: [String: UUID] = [:]
    var unconfirmedSend: UnconfirmedSend? {
        guard !demo, let selected, let submission = uncertainText[selected.id], let revision = uncertainRevisions[selected.id] else { return nil }
        return UnconfirmedSend(botID: selected.id, connection: epoch, selection: selectionEpoch, revision: revision, submission: submission)
    }
    private var inFlightDecisions: Set<PendingDecisionResponse> = []
    private(set) var streamMessageID: String?
    private var streamAdmissionID: String?
    private var streamDisplayKind: String?

    init(directory: URL? = nil, credentials: CredentialAccess? = nil, makeTransport: ((URL) -> any HermesConnection)? = nil) {
        local = LocalStore(directory: directory)
        self.credentials = credentials ?? .system
        self.makeTransport = makeTransport ?? { HermesTransport(base: $0) }
        let pendingRemovals = local.content.pendingCredentialRemovals
        let cleanupNeeded = local.content.cleanupRequested || !pendingRemovals.isEmpty
        profile = cleanupNeeded ? ServerProfile() : local.content.profile
        pendingCredentialRemovals = pendingRemovals
        localCleanupNeeded = cleanupNeeded
        bots = cleanupNeeded ? [] : presentedRoster(local.content.bots)
        aiSharingConsent = cleanupNeeded ? nil : local.content.aiSharingConsent
        if local.unreadable { notice = StoreError.unreadableCache.localizedDescription }
        for bot in bots { restorePendingSend(for: bot.id) }
    }

    func launch() async {
        guard !connected, !connecting, !demo, !editingConnection else { return }
        if ProcessInfo.processInfo.arguments.contains("--demo") { preview(); return }
        guard !localCleanupNeeded else { connectionIssue = StoreError.cleanupRequired.localizedDescription; return }
        guard hasAISharingConsent else {
            if !profile.url.isEmpty { connectionIssue = AISharingConsent.requiredMessage }
            return
        }
        guard let saved = currentSessionLogin ?? credentials.load(profile.url), saved.username == profile.username else { return }
        // Cache immediately after authorized Keychain access, including when
        // Hermes is offline, so another launch attempt does not prompt again.
        reconnectCredential = (profile.url, saved)
        await connect(password: saved.password, remember: false, automatic: true)
    }

    func allowAISharing() throws {
        guard !connected && !connecting else { return }
        guard !localCleanupNeeded else { throw StoreError.cleanupRequired }
        let consent = try AISharingConsent(profile: profile)
        let previous = local.content.aiSharingConsent
        local.content.aiSharingConsent = consent
        do { try local.save() }
        catch { local.content.aiSharingConsent = previous; throw error }
        aiSharingConsent = consent
        connectionIssue = nil
    }
    func preview() {
        reconnectCredential = nil
        saveDraft()
        reconnectEpoch = UUID(); reconnectTask?.cancel(); reconnectTask = nil
        epoch = UUID(); inFlightDecisions = []; eventsTask?.cancel(); eventsTask = nil
        let old = transport; transport = nil; service = nil
        Task { await old?.forget() }
        selectionEpoch = UUID(); resumeEpoch = UUID(); routinesEpoch = UUID()
        demo = true; connected = false; connecting = false; working = false; sending = false; loadingChat = false
        runningConversations = [:]
        routineLoadState = .notLoaded
        conversationModel = nil; changingModel = false; modelSelectionNeedsRefresh = false
        bots = Bot.samples; selected = nil; messages = []; decisions = []; notice = nil; sessionID = nil; sessionKey = nil; attachments = []; attaching = false
        connectionIssue = nil; conversationIssue = nil
    }

    #if DEBUG
    func screenshotAttachment() {
        guard demo else { return }
        attachments = [StagedAttachment(name: "Receipt.jpg", reference: "@file:sample-receipt.jpg")]
    }
    #endif

    func connect(password: String, remember: Bool, automatic: Bool = false) async {
        guard !connecting, !Task.isCancelled else { return }
        guard !automatic || !editingConnection else { return }
        guard !localCleanupNeeded else { connectionIssue = StoreError.cleanupRequired.localizedDescription; return }
        guard let consent = aiSharingConsent, consent.covers(profile) else {
            connectionIssue = AISharingConsent.requiredMessage
            return
        }
        if !automatic {
            reconnectCredential = nil
            reconnectEpoch = UUID(); reconnectTask?.cancel(); reconnectTask = nil
        }
        editingConnection = false
        if demo { selected = nil; draft = ""; messages = []; bots = local.content.bots }
        connecting = true; demo = false; connected = false
        if !automatic { notice = nil }
        connectionIssue = nil
        sessionID = nil; sessionKey = nil
        runningConversations = [:]; working = false
        sending = false; attaching = false; deciding = []; inFlightDecisions = []
        let current = UUID(); epoch = current
        let requestedProfile = profile
        selectionEpoch = UUID(); resumeEpoch = UUID(); routinesEpoch = UUID()
        routineLoadState = .notLoaded
        eventsTask?.cancel(); eventsTask = nil
        let oldTransport = transport; transport = nil; service = nil
        await oldTransport?.forget()
        defer { if epoch == current { connecting = false } }
        guard epoch == current, !Task.isCancelled else { return }
        do {
            let url = try requestedProfile.validatedURL()
            let newTransport = makeTransport(url)
            transport = newTransport
            try await newTransport.connect(username: requestedProfile.username, password: password)
            guard current == epoch else { await newTransport.forget(); return }
            let service = HermesService(api: newTransport)
            let roster = try await service.bots()
            guard current == epoch else { return }
            if !remember && !automatic { try removeCredential(requestedProfile.url) }
            if local.content.profile.url != requestedProfile.url || local.content.profile.username != requestedProfile.username {
                if !local.content.profile.url.isEmpty { try removeCredential(local.content.profile.url) }
                local.content = LocalStore.Content(); selected = nil; messages = []; draft = ""; conversationModel = nil; changingModel = false; modelSelectionNeedsRefresh = false; decisions = []; routines = []
                uncertainBots = []; uncertainText = [:]; uncertainRevisions = [:]; uncertainDecisions = []; attachments = []
            }
            if remember {
                do { try credentials.save(SavedCredential(username: requestedProfile.username, password: password), requestedProfile.url) }
                catch { notice = error.localizedDescription }
            }
            if remember || automatic {
                reconnectCredential = (requestedProfile.url, SavedCredential(username: requestedProfile.username, password: password))
            }
            self.service = service; connected = true
            local.content.profile = requestedProfile; local.content.aiSharingConsent = consent
            bots = presentedRoster(roster); local.content.bots = bots; persist()
            eventsTask = Task { [weak self] in
                for await event in newTransport.events {
                    guard let self, self.epoch == current, !Task.isCancelled else { return }
                    self.receive(event)
                }
            }
            if let selected, let fresh = bots.first(where: { $0.id == selected.id }) { await open(fresh, createIfMissing: !automatic) }
        } catch {
            guard current == epoch else { return }
            // Connection errors belong to ConnectionView. A root-level alert
            // cannot present over its sheet and otherwise appears after Done.
            if let network = error as? URLError,
               [.cannotFindHost, .cannotConnectToHost, .timedOut, .notConnectedToInternet, .networkConnectionLost].contains(network.code) {
                connectionIssue = "Could not reach Hermes. Check the server address and your network connection, then try again."
                if let settings = Self.localNetworkSettings {
                    connectionIssue! += " If the server is on your local network, also check that Troupe is allowed in \(settings)."
                }
            } else if case .http(let code) = error as? BotsError, (300...399).contains(code), requestedProfile.usesHTTP {
                connectionIssue = "This server redirected the request. If it uses HTTPS, try its https:// address."
            } else { connectionIssue = error.localizedDescription }
            let failed = transport; transport = nil
            service = nil; connected = false
            await failed?.forget()
        }
    }

    private func removeCredential(_ server: String) throws {
        do { try credentials.remove(server) }
        catch {
            pendingCredentialRemovals.insert(server)
            localCleanupNeeded = true
            local.content.pendingCredentialRemovals = pendingCredentialRemovals
            local.content.cleanupRequested = true
            do { try local.save() }
            catch { notice = "Could not save pending credential cleanup. Retry clearing local data before restarting Troupe." }
            throw error
        }
    }

    func editConnection() async {
        reconnectCredential = nil
        saveDraft()
        editingConnection = true
        epoch = UUID(); selectionEpoch = UUID(); resumeEpoch = UUID()
        rosterEpoch = UUID(); routinesEpoch = UUID(); historyEpoch = UUID(); modelStateEpoch = UUID()
        reconnectEpoch = UUID(); reconnectTask?.cancel(); reconnectTask = nil
        eventsTask?.cancel(); eventsTask = nil
        let old = transport; transport = nil; service = nil
        connected = false; connecting = false; demo = false
        sending = false; loadingChat = false; loadingOlder = false; working = false; attaching = false
        routineLoadState = .notLoaded
        runningConversations = [:]; openingActivity = []; openingUnscopedActivity = false
        sessionID = nil; sessionKey = nil; attachments = []; decisions = []; deciding = []; inFlightDecisions = []; uncertainDecisions = []
        conversationModel = nil; changingModel = false; modelSelectionNeedsRefresh = false
        streamMessageID = nil; streamAdmissionID = nil; streamDisplayKind = nil; activity = []
        connectionIssue = nil; conversationIssue = nil
        // Keep consent, credentials and durable recovery journals. Scene
        // activation must not reconnect while these fields are being edited.
        await old?.forget()
    }

    func signOut() async {
        reconnectCredential = nil
        epoch = UUID(); selectionEpoch = UUID()
        resumeEpoch = UUID(); rosterEpoch = UUID(); routinesEpoch = UUID(); reconnectEpoch = UUID()
        reconnectTask?.cancel(); reconnectTask = nil
        eventsTask?.cancel(); eventsTask = nil
        let old = transport; transport = nil; service = nil
        var cleanupIssues: [String] = []
        pendingCredentialRemovals.formUnion([local.content.profile.url, profile.url].filter { !$0.isEmpty })
        aiSharingConsent = nil
        local.content.aiSharingConsent = nil
        local.content.cleanupRequested = true
        local.content.pendingCredentialRemovals = pendingCredentialRemovals
        // Save intent before deleting credentials so an interrupted cleanup
        // cannot restore consent. Failure of both save and clear is reported.
        let savedRevocation = Result { try local.save() }
        for server in pendingCredentialRemovals {
            do { try credentials.remove(server); pendingCredentialRemovals.remove(server) }
            catch { cleanupIssues.append(error.localizedDescription) }
        }
        connected = false; connecting = false; demo = false; selected = nil; bots = []; messages = []; decisions = []
        historyWindow = nil; historyEpoch = UUID(); loadingOlder = false; historyIssue = nil
        needsSnapshotRefresh = false
        openingActivity = []
        openingUnscopedActivity = false
        runningConversations = [:]
        sending = false; loadingChat = false; working = false; routines = []; activity = []; notice = nil
        routineLoadState = .notLoaded
        connectionIssue = nil; conversationIssue = nil
        sessionID = nil; sessionKey = nil; draft = ""; conversationModel = nil; changingModel = false; modelSelectionNeedsRefresh = false; attachments = []; attaching = false; uncertainBots = []; uncertainText = [:]; uncertainRevisions = [:]; uncertainDecisions = []; deciding = []; inFlightDecisions = []
        localCleanupNeeded = !pendingCredentialRemovals.isEmpty
        do { try local.clear(pendingCredentialRemovals: pendingCredentialRemovals) }
        catch {
            localCleanupNeeded = true
            local.content = LocalStore.Content()
            local.content.cleanupRequested = true
            local.content.pendingCredentialRemovals = pendingCredentialRemovals
            cleanupIssues.append("Could not remove the local cache: \(error.localizedDescription)")
            if case .failure = savedRevocation {
                cleanupIssues.append("Saved sharing consent could not be removed. Retry clearing local data before restarting Troupe.")
            }
        }
        profile = ServerProfile()
        editingConnection = false
        if !cleanupIssues.isEmpty { notice = cleanupIssues.joined(separator: "\n") }
        await old?.forget()
    }

    func importProfile(_ data: Data) throws {
        let next = try JSONDecoder().decode(ServerProfile.self, from: data)
        _ = try next.validatedURL()
        guard !connected && !connecting else { throw BotsError.invalidAddress }
        profile = next
    }
    func refresh() async {
        guard connected, let service else { return }
        let current = epoch
        let request = UUID(); rosterEpoch = request
        do {
            let roster = try await service.bots()
            guard epoch == current, rosterEpoch == request else { return }
            bots = presentedRoster(roster); local.content.bots = bots; persist()
            connectionIssue = nil
            if let bot = selected, let fresh = bots.first(where: { $0.id == bot.id }) { selected = fresh }
            markViewedConversationRead()
        } catch { if epoch == current, rosterEpoch == request { connectionIssue = error.localizedDescription } }
    }

    /// Present this bot's bounded cache synchronously, before navigation paints.
    func showCached(_ bot: Bot) {
        saveDraft()
        rememberRunningConversation()
        cacheMessages()
        let changingBot = selected?.id != bot.id
        let selection = UUID(); selectionEpoch = selection
        resumeEpoch = UUID()
        deciding = []; uncertainDecisions = []
        // Routine reads belong to the profile, independently of the chat's
        // runtime session. Recovering the same chat must not reset its details.
        if changingBot {
            routinesEpoch = UUID(); routines = []; routineLoadState = .notLoaded
        }
        conversationIssue = nil
        selected = bot; messages = Array((local.content.transcripts[local.key(bot.id)] ?? []).filter(\.isConversationMessage).suffix(HistoryPage.cacheLimit)); decisions = []; activity = []; loadingChat = false
        historyWindow = HistoryWindow(cached: messages); historyEpoch = UUID(); loadingOlder = false; historyIssue = nil
        needsSnapshotRefresh = false
        openingActivity = []
        openingUnscopedActivity = false
        let key = local.key(bot.id)
        draft = demo ? "" : local.content.drafts[key]
            ?? local.content.pendingSends[key].map { $0.draft ?? $0.text } ?? ""
        conversationModel = nil; changingModel = false; modelSelectionNeedsRefresh = false
        attachments = []; attaching = false; sessionID = nil; sessionKey = nil; streamMessageID = nil; streamAdmissionID = nil; streamDisplayKind = nil
        replayCursor = nil
        working = runningConversations[bot.id]?.working ?? false
        if demo {
            messages = [ChatMessage(id: "sample-hello", role: "assistant", text: bot.preview), ChatMessage(id: "sample-detail", role: "assistant", text: "This is a local preview. Connect to your own Hermes to work with your bots.")]
            routines = []; return
        }
        restorePendingSend(for: bot.id)
    }
    func open(_ bot: Bot, createIfMissing: Bool = true) async {
        showCached(bot)
        if demo { return }
        let selection = selectionEpoch
        guard connected, let service else { return }
        loadingChat = true; let current = epoch
        let activityAtRequest = runningConversations[bot.id]?.revision
        defer { if selectionEpoch == selection { loadingChat = false } }
        do {
            let resumed = try await service.open(bot, createIfMissing: createIfMissing, pending: uncertainText[bot.id])
            guard current == epoch, selectionEpoch == selection else { return }
            try applyResume(resumed, bot: bot, activityAtRequest: activityAtRequest)
            await refreshModelState(snapshot: resumed, target: AttachmentTarget(botID: bot.id, connection: current, selection: selection))
            guard current == epoch, selectionEpoch == selection else { return }
            // Reconnecting reopens the selected chat even from the bot list; only a chat on screen is read.
            if viewingBotID == bot.id {
                markRead(bot.id, through: max(bot.lastActive, bots.first(where: { $0.id == bot.id })?.lastActive ?? 0))
            }
            // Events received before the runtime identity was restored could
            // not update chat text. Recover them with one fresh bounded read.
            if needsSnapshotRefresh { _ = await reconcile() }
        } catch { if current == epoch, selectionEpoch == selection { conversationIssue = error.localizedDescription } }
    }
    /// Called only after the user reaches the older-history edge or taps retry.
    @discardableResult func loadOlderHistory() async -> String? {
        guard connected, !loadingChat, !loadingOlder, !sending, let selected, let service, let sessionKey,
              let window = historyWindow, window.hasOlder, let boundary = window.olderBoundary else { return nil }
        let current = epoch; let selection = selectionEpoch; let revision = historyEpoch
        var anchor = messages.first(where: { $0.displayMessage(streaming: $0.id == streamMessageID) != nil })?.id
        loadingOlder = true; historyIssue = nil
        defer { if current == epoch, selection == selectionEpoch { loadingOlder = false } }
        do {
            let page = try await service.olderHistory(profile: selected.id, session: sessionKey, boundary: boundary, offset: window.olderOffset)
            guard !Task.isCancelled, current == epoch, selection == selectionEpoch, revision == historyEpoch else { return nil }
            var updated = window; try updated.prepend(page)
            historyWindow = updated; historyEpoch = UUID()
            // Preserve any in-flight text that is not yet in the durable page.
            let existing = Set(updated.messages.map(\.id))
            let previous = Set(window.messages.map(\.id))
            let live = messages.filter { !previous.contains($0.id) && !existing.contains($0.id) }
            let previousExecution = messages
            messages = ChatMessage.retainingExecution(in: updated.messages + live, from: previousExecution)
            if let sessionID, let question = live.first(where: { $0.id == "live-user-" + sessionID }) {
                messages.removeAll { $0.id == question.id }
                // This user row was outside the recent page. Keep its live
                // projection before the turn's replies until paging finds it.
                if let saved = updated.messages.last(where: { $0.role == "user" }),
                   saved.displayKind == question.displayKind, saved.displayMessage()?.role == question.displayMessage()?.role,
                   ChatMessage.displayText(saved.text) == ChatMessage.displayText(question.text) {
                    if anchor == question.id { anchor = saved.id }
                } else {
                    messages.insert(question, at: 0)
                }
            }
            cacheMessages()
            return anchor
        } catch {
            if current == epoch, selection == selectionEpoch, revision == historyEpoch {
                historyIssue = "Could not load earlier messages. Try again."
            }
            return nil
        }
    }
    @discardableResult func reconcile() async -> Bool {
        guard let selected, let service, let sessionKey, connected, !sending else { return false }
        let current = epoch; let selection = selectionEpoch
        let request = UUID(); resumeEpoch = request
        let activityAtRequest = runningConversations[selected.id]?.revision
        do {
            let result = try await service.resume(profile: selected.id, session: sessionKey, pending: uncertainText[selected.id])
            guard current == epoch, selection == selectionEpoch, resumeEpoch == request else { return false }
            try applyResume(result, bot: selected, activityAtRequest: activityAtRequest)
            await refreshModelState(snapshot: result, target: AttachmentTarget(botID: selected.id, connection: current, selection: selection))
            return current == epoch && selection == selectionEpoch && resumeEpoch == request
        } catch { if current == epoch, selection == selectionEpoch, resumeEpoch == request { conversationIssue = error.localizedDescription }; return false }
    }
    func refreshConversation(createIfMissing: Bool = true) async {
        guard connected, let selected, !loadingChat, !sending else { return }
        if sessionKey == nil { await open(selected, createIfMissing: createIfMissing) }
        else { await reconcile() }
    }
    private func applyResume(_ value: JSONValue, bot: Bot, activityAtRequest: UUID?) throws {
        let previousMessages = messages + (local.content.transcripts[local.key(bot.id)] ?? [])
        guard let id = value["session_id"].string, !id.isEmpty,
              let key = value["session_key"].string ?? value["stored_session_id"].string,
              !key.isEmpty else { throw BotsError.invalidResponse }
        let history = try ChatMessage.history(value)
        let pendingDecisions = try Decision.snapshot(value, profile: bot.id, session: id)
        conversationIssue = nil
        if value["history_page"] != .null {
            let page = try HistoryPage(value["history_page"])
            var window = historyWindow ?? HistoryWindow()
            window.acceptLatest(page); historyWindow = window; messages = window.messages
        } else {
            // Older gateways and offline fixtures may return embedded history.
            historyWindow = nil; messages = history
        }
        historyEpoch = UUID(); historyIssue = nil
        messages = ChatMessage.retainingExecution(in: messages, from: previousMessages)
        sessionID = id; sessionKey = key; streamMessageID = nil; streamAdmissionID = nil; streamDisplayKind = nil
        recordReplayCursor(value)
        working = value["running"].bool ?? value["snapshot"]["running"].bool ?? false
        needsSnapshotRefresh = false
        if let state = runningConversations[bot.id], state.sessionID == id, state.revision != activityAtRequest {
            working = state.working
            needsSnapshotRefresh = true
        }
        if openingActivity.contains(id) || openingUnscopedActivity { needsSnapshotRefresh = true }
        openingActivity = []
        openingUnscopedActivity = false
        let inflightUser = ChatMessage.textContent(value["inflight"]["user"])
        let liveUser = ChatMessage(id: "live-user-" + id, role: "user", text: inflightUser, displayKind: value["inflight"]["display_kind"].string)
        let hasStoredUser = messages.last(where: { $0.role == "user" }).map {
            $0.displayKind == liveUser.displayKind && $0.displayMessage()?.role == liveUser.displayMessage()?.role
                && ChatMessage.displayText($0.text) == ChatMessage.displayText(inflightUser)
        } == true
        if !inflightUser.isEmpty, liveUser.displayKind != "hidden", !hasStoredUser {
            // A tool-heavy turn can push its user row out of the recent page.
            // Display the native live snapshot, never use it to confirm a save.
            let recentIDs = Set(history.map(\.id))
            let position = messages.firstIndex(where: { recentIDs.contains($0.id) }) ?? messages.endIndex
            messages.insert(liveUser, at: position)
        }
        let partial = ChatMessage.textContent(value["inflight"]["assistant"])
        let partialAlreadyVisible = messages.last.map { $0.role == "assistant" && $0.text == partial && $0.displayMessage() != nil } == true
        if working, !partial.isEmpty, !partialAlreadyVisible {
            let live = ChatMessage(id: "live-" + id, role: "assistant", text: partial)
            messages.append(live); streamMessageID = live.id
            streamAdmissionID = value["inflight"]["admission_id"].string.flatMap { $0.isEmpty ? nil : $0 }
        }
        let queued = ChatMessage.textContent(value["queued"]["user"])
        if !queued.isEmpty { messages.append(ChatMessage(id: "queued-" + id, role: "user", text: queued, displayKind: value["queued"]["display_kind"].string)) }
        decisions = pendingDecisions
        reconcileDecisionJournal(profile: bot.id, session: id)
        let delivered: [ChatMessage]
        if uncertainText[bot.id]?.afterRowID != nil {
            delivered = try ChatMessage.history(.object(["messages": value["delivery_messages"] == .null ? .array([]) : value["delivery_messages"]]))
        } else { delivered = history }
        if let pending = uncertainText[bot.id], pending.isConfirmed(in: delivered)
            || (pending.modelOverride != nil && pending.submissionID != nil && value["delivery_submission_id"].string == pending.submissionID) {
            uncertainBots.remove(bot.id); uncertainText.removeValue(forKey: bot.id); uncertainRevisions.removeValue(forKey: bot.id)
            local.content.pendingSends.removeValue(forKey: local.key(bot.id))
            if draft == (pending.draft ?? pending.text) { draft = ""; saveDraft() }
            attachments.removeAll { pending.attachmentIDs.contains($0.id) }
        }
        rememberRunningConversation(forceRevision: true)
        cacheMessages()
    }
    func saveDraft() {
        guard let selected, !demo else { return }
        let key = local.key(selected.id)
        guard local.content.drafts[key] != draft || persistenceFailed else { return }
        local.content.drafts[key] = draft
        persist()
    }

    private func refreshModelState(snapshot: JSONValue, target: AttachmentTarget) async {
        guard isCurrent(target), !changingModel, let service,
              snapshot["revision"].number != nil, snapshot["execution_generation"].number != nil else { return }
        let read = modelStateEpoch
        do {
            let state = try await service.conversationModel(profile: target.botID, snapshot: snapshot)
            guard isCurrent(target), !changingModel, modelStateEpoch == read else { return }
            guard conversationModel.map({ state.revision >= $0.revision }) ?? true else { return }
            conversationModel = state
            if !state.running { modelSelectionNeedsRefresh = false }
        } catch { /* Keep chat readable; the picker offers an explicit refresh. */ }
    }

    func modelOptions(for target: AttachmentTarget, refresh: Bool = false) async throws -> ModelCatalog {
        guard isCurrent(target), let service, let sessionKey else { throw CancellationError() }
        let read = UUID(); modelStateEpoch = read
        let catalog = try await service.modelOptions(profile: target.botID, session: sessionKey, refresh: refresh)
        try Task.checkCancellation()
        guard isCurrent(target), !changingModel, modelStateEpoch == read else { throw CancellationError() }
        let state = try await service.conversationModel(profile: target.botID, session: sessionKey)
        try Task.checkCancellation()
        guard isCurrent(target), !changingModel, modelStateEpoch == read else { throw CancellationError() }
        conversationModel = state
        if modelSelectionNeedsRefresh && state.running { throw BotsError.modelSelectionBusy }
        modelSelectionNeedsRefresh = false
        return catalog
    }

    func selectModel(_ route: ModelRoute?, target: AttachmentTarget) async throws {
        guard isCurrent(target), !sending, !changingModel, !uncertainBots.contains(target.botID),
              let service, let sessionKey else { throw CancellationError() }
        modelStateEpoch = UUID(); changingModel = true
        defer { if isCurrent(target) { changingModel = false } }
        if let route {
            let catalog = try await service.modelOptions(profile: target.botID, session: sessionKey)
            try Task.checkCancellation()
            guard isCurrent(target) else { throw CancellationError() }
            guard catalog.contains(route) else { throw BotsError.unavailableModel }
        }
        let state = try await service.conversationModel(profile: target.botID, session: sessionKey)
        try Task.checkCancellation()
        guard isCurrent(target) else { throw CancellationError() }
        do {
            let saved = try await service.selectModel(profile: target.botID, session: sessionKey, state: state, route: route)
            guard isCurrent(target) else { throw CancellationError() }
            conversationModel = saved; modelSelectionNeedsRefresh = false
        } catch {
            if isCurrent(target), error as? BotsError == .uncertainModelSelection {
                conversationModel = nil; modelSelectionNeedsRefresh = true
            }
            throw error
        }
    }

    // SwiftUI doesn't observe LocalStore, so this tells the bot list when a bot is marked read.
    private var readThroughChanges = 0
    // The conversation on screen. Replies that arrive while it's showing count as read.
    private var viewingBotID: String?
    func conversationAppeared(_ bot: Bot) {
        viewingBotID = bot.id
        // Returning to a loaded conversation shows what arrived meanwhile.
        markViewedConversationRead()
    }
    func conversationDisappeared(_ bot: Bot) { if viewingBotID == bot.id { viewingBotID = nil } }
    private func markViewedConversationRead() {
        // Only a conversation that loaded counts: a failed open still shows the older cache.
        guard !demo, sessionKey != nil, let id = viewingBotID, selected?.id == id, let bot = bots.first(where: { $0.id == id }) else { return }
        markRead(id, through: bot.lastActive)
    }
    /// A reply that lands while its chat isn't on screen leaves the bot unread. Hermes's roster time
    /// comes from a heartbeat that can lag the reply, so it can't be relied on for this.
    private func noteReplyArrived(_ params: JSONValue, type: String) {
        guard !demo, type == "message.complete",
              (params["payload"]["role"].string ?? params["role"].string ?? "assistant") == "assistant",
              let session = params["session_id"].string else { return }
        let bot = params["profile"].string
            ?? (session == sessionID ? selected?.id : runningConversations.first { $0.value.sessionID == session }?.key)
        guard let bot, bot != viewingBotID, local.content.readThrough[local.key(bot)] != nil else { return }
        // A replay of a reply that's already saved isn't new.
        let saved = params["payload"]["persisted_turn"]["final_assistant_row_id"]
        if let row = saved.numericIdentifier ?? saved.string {
            let known = bot == selected?.id ? messages : (local.content.transcripts[local.key(bot)] ?? [])
            if known.contains(where: { $0.id == row }) { return }
        }
        // Without a read mark, any activity counts as unread until the chat is opened.
        local.content.readThrough[local.key(bot)] = nil; readThroughChanges &+= 1; persist()
    }
    /// Only moves forward, so a slow conversation load can't undo a newer mark.
    private func markRead(_ id: String, through lastActive: Double) {
        let key = local.key(id)
        guard lastActive > (local.content.readThrough[key] ?? 0) else { return }
        local.content.readThrough[key] = lastActive; readThroughChanges &+= 1; persist()
    }
    /// Whether a bot is replying. Hermes only reports this for chats opened since connecting.
    func isWorking(_ bot: Bot) -> Bool {
        guard connected, !demo else { return false }
        if bot.id == selected?.id, sessionID != nil { return working }
        return runningConversations[bot.id]?.working == true
    }
    func unread(_ bot: Bot) -> Bool {
        _ = readThroughChanges
        return !demo && bot.lastActive > (local.content.readThrough[local.key(bot.id)] ?? 0)
    }

    func send() async {
        guard !sending, !changingModel, !modelSelectionNeedsRefresh, !attaching, !loadingChat, connected, let selected, let sessionID, let service else { return }
        restorePendingSend(for: selected.id)
        guard !uncertainBots.contains(selected.id) else { return }
        let entered = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let submittedDraft = draft
        guard !entered.isEmpty || !attachments.isEmpty else { return }
        let text = ([entered] + attachments.map(\.reference)).filter { !$0.isEmpty }.joined(separator: "\n")
        let current = epoch; let selection = selectionEpoch
        let target = AttachmentTarget(botID: selected.id, connection: current, selection: selection)
        sending = true
        resumeEpoch = UUID()
        let activityAtSend = runningConversations[selected.id]?.revision
        let previous = Set(messages.map(\.id))
        let pending = PendingSubmission(text: text, previousMessageIDs: previous,
            previousMatchingUserCount: messages.filter { $0.role == "user" && $0.text == text }.count,
            draft: submittedDraft, attachmentIDs: Set(attachments.map(\.id)), afterRowID: historyWindow?.latestRowID,
            submissionID: UUID().uuidString, sessionKey: sessionKey, replayCursor: replayCursor)
        let optimistic = ChatMessage(role: "user", text: text)
        var submitted = false
        defer { if current == epoch { sending = false } }
        do {
            try Task.checkCancellation()
            guard isCurrent(target), self.sessionID == sessionID else { throw CancellationError() }
            local.content.pendingSends[local.key(selected.id)] = pending
            // Do not send if the crash-recovery record cannot be persisted.
            try local.save()
            messages.append(optimistic); cacheMessages()
            submitted = true
            _ = try await service.send(profile: selected.id, session: sessionID, text: text, queued: working,
                submissionID: pending.submissionID)
            guard current == epoch else { return }
            local.content.pendingSends.removeValue(forKey: local.key(selected.id))
            uncertainBots.remove(selected.id); uncertainText.removeValue(forKey: selected.id); uncertainRevisions.removeValue(forKey: selected.id)
            // Acknowledgements can arrive while another bot is selected. Do
            // not resurrect activity after a newer idle event or snapshot.
            if var state = runningConversations[selected.id], state.sessionID == sessionID, state.revision == activityAtSend {
                state.working = true; state.revision = UUID()
                runningConversations[selected.id] = state
                if self.selected?.id == selected.id { working = true }
            }
            if local.content.drafts[local.key(selected.id)] == submittedDraft { local.content.drafts[local.key(selected.id)] = "" }
            persist()
            guard self.selected?.id == selected.id else { return }
            if draft == submittedDraft { draft = "" }
            attachments.removeAll { pending.attachmentIDs.contains($0.id) }
            saveDraft(); cacheMessages()
        } catch {
            guard current == epoch else { return }
            if submitted, let problem = error as? BotsError, problem == .uncertain || problem == .disconnected {
                // An authoritative resume may already have confirmed this send.
                guard local.content.pendingSends[local.key(selected.id)] == pending else { return }
                restorePendingSend(for: selected.id)
            } else {
                local.content.pendingSends.removeValue(forKey: local.key(selected.id))
                local.content.transcripts[local.key(selected.id)]?.removeAll { $0.id == optimistic.id }
                if selection == selectionEpoch { messages.removeAll { $0.id == optimistic.id } }
                persist()
            }
            if selection == selectionEpoch { notice = error.localizedDescription }
        }
    }
    private func restorePendingSend(for botID: String) {
        if let pending = local.content.pendingSends[local.key(botID)] {
            if uncertainText[botID] != pending || uncertainRevisions[botID] == nil { uncertainRevisions[botID] = UUID() }
            uncertainText[botID] = pending; uncertainBots.insert(botID)
        } else {
            uncertainText.removeValue(forKey: botID); uncertainBots.remove(botID)
            uncertainRevisions.removeValue(forKey: botID)
        }
    }

    /// Forget only the delivery check the user explicitly released. This never
    /// submits a prompt, and a failed disk write must leave sending blocked.
    func allowNewMessages(after receipt: UnconfirmedSend) {
        guard !sending, !loadingChat, unconfirmedSend == receipt else { return }
        let key = local.key(receipt.botID)
        guard local.content.pendingSends[key] == receipt.submission else { return }
        let savedDraft = local.content.drafts[key]
        local.content.drafts[key] = draft
        local.content.pendingSends.removeValue(forKey: key)
        do { try local.save() }
        catch {
            local.content.pendingSends[key] = receipt.submission
            local.content.drafts[key] = savedDraft
            notice = "Could not save delivery recovery: \(error.localizedDescription)"
            return
        }
        // Fence a snapshot already checking the released submission. It must
        // not reconcile a newer submission when its response finally arrives.
        resumeEpoch = UUID()
        uncertainText.removeValue(forKey: receipt.botID)
        uncertainRevisions.removeValue(forKey: receipt.botID)
        uncertainBots.remove(receipt.botID)
    }
    func stop() async {
        guard let selected, let sessionID, let service else { return }
        let current = epoch; let selection = selectionEpoch
        do { try await service.stop(profile: selected.id, session: sessionID); if current == epoch, selection == selectionEpoch { await reconcile() } }
        catch { if current == epoch, selection == selectionEpoch { notice = error.localizedDescription } }
    }
    func answerCredential(_ decision: Decision, value: String, target: AttachmentTarget) async {
        guard decision.isSensitive, isCurrent(target) else { return }
        await decide(decision, answer: value)
    }
    func answerChoices(_ decision: Decision, answer: ClarificationAnswer, target: AttachmentTarget) async {
        guard isCurrent(target), let value = try? answer.wireAnswer(for: decision) else { return }
        await decide(decision, answer: value)
    }
    func decide(_ decision: Decision, answer: String) async {
        let receipt = PendingDecisionResponse(decision)
        guard !decision.isSensitive || (decision.isServerRequest && decision.questionID == nil) else { return }
        guard connected, !inFlightDecisions.contains(receipt), !local.content.pendingDecisionResponses.contains(receipt), let transport, let selected, selected.id == decision.profile, sessionID == decision.sessionID else { return }
        let current = epoch; let selection = selectionEpoch
        inFlightDecisions.insert(receipt)
        deciding.insert(decision.id)
        defer {
            if current == epoch { inFlightDecisions.remove(receipt); updateDecisionLocks() }
        }
        // Refresh from Hermes first: a stale card is not authority to act.
        let refreshed = await reconcile()
        guard !Task.isCancelled, current == epoch, selection == selectionEpoch,
              refreshed, decisions.contains(decision), connected else { return }
        if decision.kind.contains("approval") {
            guard ["once", "deny"].contains(answer), decision.allowedChoices.contains(answer) else { return }
        }
        var credentialTransmissionStarted = false
        do {
            // Persist before transmission so a lost acknowledgement stays
            // blocked across bot switches, reconnects, and process restarts.
            local.content.pendingDecisionResponses.insert(receipt)
            try local.save()
            if decision.executionGeneration != nil {
                try await HermesService(api: transport).respondToNativePrompt(decision, answer: answer)
            } else if decision.kind.contains("approval") {
                let result = try await transport.rpc("approval.respond", params: ["profile": .string(decision.profile), "session_id": .string(decision.sessionID), "request_id": .string(decision.queueID ?? decision.id), "choice": .string(answer)])
                guard let raw = result["resolved"].number, let resolved = Int(exactly: raw), resolved >= 0 else { throw BotsError.uncertain }
                guard resolved > 0 else { throw BotsError.canonicalConflict }
            } else if decision.isSensitive {
                // The journal contains identity only. Never put this value in
                // drafts, transcripts, an RPC call's params, or an error message.
                credentialTransmissionStarted = true
                try await transport.answerServerRequest(id: decision.id, result: .object(["value": .string(answer)]))
            } else if decision.isServerRequest && decision.questionID == nil {
                try await transport.answerServerRequest(id: decision.id, result: .object(["answer": .string(answer)]))
            } else {
                var params: [String: JSONValue] = ["profile": .string(decision.profile), "request_id": .string(decision.id), "answer": .string(answer)]
                // clarify.lock is scoped by request/question and profile. Its
                // closed wire contract rejects session_id; legacy replies need it.
                if !decision.isServerRequest { params["session_id"] = .string(decision.sessionID) }
                if let id = decision.questionID { params["question_id"] = .string(id) }
                _ = try await transport.rpc(decision.isServerRequest ? "clarify.lock" : "clarify.respond", params: params)
            }
            guard current == epoch else { return }
            // Keep the journal until authoritative pending state confirms
            // resolution, even if this reply arrived successfully.
            if selection == selectionEpoch { await reconcile() }
        } catch {
            if current == epoch {
                let issue = error as? BotsError
                if credentialTransmissionStarted || issue == .uncertain || issue == .disconnected {
                    guard local.content.pendingDecisionResponses.contains(receipt) else { return }
                } else {
                    local.content.pendingDecisionResponses.remove(receipt); persist()
                }
                if selection == selectionEpoch {
                    notice = decision.isSensitive ? "Could not confirm the credential response. Refresh to check its status; it will not be sent again automatically." : error.localizedDescription
                }
            }
        }
    }
    private func updateDecisionLocks() {
        deciding = Set(decisions.filter { inFlightDecisions.contains(PendingDecisionResponse($0)) }.map(\.id))
        uncertainDecisions = Set(decisions.filter {
            let receipt = PendingDecisionResponse($0)
            return local.content.pendingDecisionResponses.contains(receipt) && !inFlightDecisions.contains(receipt)
        }.map(\.id))
    }
    private func reconcileDecisionJournal(profile: String, session: String) {
        let pending = Set(decisions.map(PendingDecisionResponse.init))
        local.content.pendingDecisionResponses = local.content.pendingDecisionResponses.filter {
            $0.profile != profile || $0.sessionID != session || pending.contains($0)
        }
        updateDecisionLocks()
    }
    func attachmentTarget(for botID: String) -> AttachmentTarget? {
        guard connected, selected?.id == botID, sessionID != nil else { return nil }
        return AttachmentTarget(botID: botID, connection: epoch, selection: selectionEpoch)
    }
    func isCurrent(_ target: AttachmentTarget) -> Bool {
        connected && target.connection == epoch && target.selection == selectionEpoch && selected?.id == target.botID
    }
    func addFile(_ url: URL, target: AttachmentTarget) async {
        guard !attaching, !sending, isCurrent(target) else { return }
        let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard size.isRegularFile == true, let bytes = size.fileSize, bytes > 0, bytes <= 12 * 1024 * 1024 else { throw BotsError.invalidAttachment }
            let data = try Data(contentsOf: url)
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            await addAttachment(data, name: url.lastPathComponent, mime: mime, target: target)
        } catch { if isCurrent(target) { notice = error.localizedDescription } }
    }
    func addAttachment(_ data: Data, name: String, mime: String, target: AttachmentTarget) async {
        guard !attaching, !sending, isCurrent(target), let sessionID, let service else { return }
        let current = epoch; let selection = selectionEpoch
        attaching = true
        defer { if current == epoch, selection == selectionEpoch { attaching = false } }
        do {
            let reference = try await service.attach(profile: target.botID, session: sessionID, name: name, mime: mime, data: data)
            guard current == epoch, selection == selectionEpoch else { return }
            attachments.append(StagedAttachment(name: name, reference: reference,
                                                preview: StagedAttachment.imagePreview(data, mime: mime)))
        } catch { if current == epoch, selection == selectionEpoch { notice = error.localizedDescription } }
    }
    func removeAttachment(_ id: UUID) {
        guard !sending else { return }
        attachments.removeAll { $0.id == id }
    }
    func botDetails(_ bot: Bot, connection: UUID?) async throws -> BotDetails {
        guard isCurrentConnection(connection), let service else { throw BotsError.disconnected }
        let result = try await service.details(bot)
        guard isCurrentConnection(connection) else { throw CancellationError() }
        return result
    }
    private func presentedRoster(_ roster: [Bot]) -> [Bot] {
        roster.map { bot in local.content.botListPreferences[local.key(bot.id)]?.applying(to: bot) ?? bot }
            .sorted { a, b in a.isPinned != b.isPinned ? a.isPinned : a.lastActive != b.lastActive ? a.lastActive > b.lastActive : a.id < b.id }
    }

    func saveAppearance(_ change: BotAppearanceChange, botID: String, connection: UUID) async throws {
        guard connection == epoch, let bot = bots.first(where: { $0.id == botID }) else { throw BotsError.disconnected }
        if demo {
            applyAppearance(try change.applying(to: bot))
            return
        }
        guard connected, let service else { throw BotsError.disconnected }
        // Retry only an explicit rejected revision. A lost acknowledgement is
        // never replayed; the picker tells the user to refresh and check.
        for attempt in 0..<3 {
            let fresh = try await service.appearanceBot(profile: botID)
            try Task.checkCancellation()
            guard isCurrentConnection(connection), bots.contains(where: { $0.id == botID }) else { throw BotsError.disconnected }
            do {
                let updated = try await service.saveAppearance(change, for: fresh)
                guard isCurrentConnection(connection) else { throw BotsError.disconnected }
                applyAppearance(updated)
                return
            } catch BotAppearanceError.conflict where attempt < 2 { continue }
        }
    }

    private func applyAppearance(_ bot: Bot) {
        // Invalidate roster reads started before this confirmed write.
        rosterEpoch = UUID()
        let updated = bots.map { current in
            guard current.id == bot.id else { return current }
            // The acknowledgement can arrive after another refresh or save.
            // Preserve newer metadata and keep independently refreshed chat
            // activity, descriptions and canonical conversation identities.
            if let revision = current.metadataRevision, revision > (bot.metadataRevision ?? -1) { return current }
            var result = current
            if bot.metadata["title"] != current.metadata["title"] { result.name = bot.name }
            result.metadata = bot.metadata
            result.metadataRevision = bot.metadataRevision
            return result
        }
        bots = demo ? updated : presentedRoster(updated)
        if selected?.id == bot.id { selected = bots.first { $0.id == bot.id } }
        if !demo { local.content.bots = bots; persist() }
    }

    func setLocalFlag(_ bot: Bot, key: String, value: Bool) {
        guard ["pinned", "hidden"].contains(key), bots.contains(where: { $0.id == bot.id }) else { return }
        if demo {
            bots = bots.map { item in
                var updated = item
                if item.id == bot.id { updated.metadata[key] = .bool(value) }
                return updated
            }.sorted { a, b in a.isPinned != b.isPinned ? a.isPinned : a.lastActive != b.lastActive ? a.lastActive > b.lastActive : a.id < b.id }
        } else {
            let identity = local.key(bot.id)
            var preference = local.content.botListPreferences[identity] ?? BotListPreference()
            if key == "pinned" { preference.pinned = value } else { preference.hidden = value }
            local.content.botListPreferences[identity] = preference
            bots = presentedRoster(bots)
            local.content.bots = bots
            persist()
        }
        if selected?.id == bot.id { selected = bots.first { $0.id == bot.id } }
    }

    func loadRoutines(_ bot: Bot) async {
        guard connected, selected?.id == bot.id, let service else { return }
        let current = epoch
        let request = UUID(); routinesEpoch = request
        routineLoadState = .loading
        defer {
            if epoch == current, selected?.id == bot.id, routinesEpoch == request, routineLoadState == .loading {
                routineLoadState = .notLoaded
            }
        }
        do {
            let result = try await service.routines(profile: bot.id)
            guard !Task.isCancelled, epoch == current, selected?.id == bot.id, routinesEpoch == request else { return }
            routines = result; routineLoadState = .loaded
        } catch {
            if !Task.isCancelled, !(error is CancellationError), epoch == current, selected?.id == bot.id, routinesEpoch == request {
                routineLoadState = .failed(error.localizedDescription)
            }
        }
    }
    func routineRuns(_ routine: Routine, bot: Bot, connection: UUID?) async throws -> String {
        guard isCurrentConnection(connection), let service else { throw BotsError.disconnected }
        let current = epoch
        let result = try await service.runs(profile: bot.id, routine: routine)
        guard current == epoch else { throw CancellationError() }
        return String(data: try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: result.data()), options: [.prettyPrinted, .sortedKeys]), encoding: .utf8) ?? "No runs"
    }
    private func cacheMessages() {
        guard !demo, let selected else { return }
        local.content.transcripts[local.key(selected.id)] = Array(messages.suffix(HistoryPage.cacheLimit)); persist()
    }
    private func persist() {
        do { try local.save(); persistenceFailed = false }
        catch { persistenceFailed = true; notice = "Could not save local drafts/cache: \(error.localizedDescription)" }
    }

    private func rememberRunningConversation(forceRevision: Bool = false) {
        guard !demo, let selected, let sessionID else { return }
        let old = runningConversations[selected.id]
        if forceRevision || old?.sessionID != sessionID || old?.working != working {
            runningConversations[selected.id] = RunningConversation(sessionID: sessionID, working: working)
        }
    }

    private func noteOpeningActivity(_ params: JSONValue) {
        guard loadingChat, sessionID == nil, let selected,
              params["profile"].string == nil || params["profile"].string == selected.id else { return }
        if let session = params["session_id"].string { openingActivity.insert(session) }
        else { openingUnscopedActivity = true }
    }

    private func receiveRunningState(_ params: JSONValue, type: String) {
        guard let session = params["session_id"].string else { return }
        let bot = runningConversations.first(where: {
                  $0.value.sessionID == session && (params["profile"].string == nil || params["profile"].string == $0.key)
              })?.key
        let payload = params["payload"]
        let busy: Bool?
        switch type {
        case "session.busy": busy = payload["busy"].bool
        case "session.info": busy = payload["running"].bool
        case "error", "message.interrupted", "session.interrupted", "session.idle", "session.complete", "agent.end": busy = false
        case "message.start", "message.delta":
            busy = ChatMessage.isConversationRole(payload["role"].string ?? params["role"].string ?? "assistant") ? true : nil
        case "message.complete":
            busy = ChatMessage.isConversationRole(payload["role"].string ?? params["role"].string ?? "assistant") ? (bot.flatMap { runningConversations[$0]?.working } ?? false) : nil
        case "tool.start", "tool_call": busy = true
        case "status.update":
            busy = ["idle", "complete", "done", "error", "interrupted"].contains(payload["status"].string ?? payload["kind"].string ?? "") ? false : nil
        default: busy = nil
        }
        guard let busy else { return }
        // On a first visit the runtime ID is not known until resume returns.
        // Keep only event identities, then match the returned runtime exactly.
        noteOpeningActivity(params)
        guard let bot else { return }
        runningConversations[bot] = RunningConversation(sessionID: session, working: busy)
        // The selected chat may still be waiting for its resume response.
        if selected?.id == bot, sessionID == nil { working = busy }
    }

    private func receive(_ frame: JSONValue) {
        if frame["method"].string == "connection.closed" {
            connected = false; startReconnect(); return
        }
        let method = frame["method"].string ?? ""
        let params = frame["params"]
        if let id = frame["id"].string, method != "event", !Decision.serverMethods.contains(method) {
            let transport = transport; Task { await transport?.declineServerRequest(id: id, method: method) }; return
        }
        if Decision.serverMethods.contains(method), let id = frame["id"].string {
            noteOpeningActivity(params)
            guard let selected, params["session_id"].string == sessionID,
                  params["profile"].string == nil || params["profile"].string == selected.id else { return }
            resumeEpoch = UUID()
            if let d = Decision.parse(frame, profile: selected.id, session: sessionID ?? "", serverID: id), !decisions.contains(where: { $0.id == d.id }) { decisions.append(d) }
            return
        }
        guard method == "event", let type = params["type"].string else { return }
        if type == "gateway.ready" { return }
        if type == "request.cancel" { noteOpeningActivity(params); cancelDecision(params); return }
        if type == "sessions.changed" { Task { await refresh() }; return }
        if ["approval.request", "clarify.request"].contains(type) { noteOpeningActivity(params) }
        receiveRunningState(params, type: type)
        noteReplyArrived(params, type: type)
        guard params["session_id"].string == sessionID, sessionID != nil else { return }
        if let owner = params["profile"].string, owner != selected?.id { return }
        recordReplayCursor(params)
        let payload = params["payload"]
        let admissionID = [params["admission_id"], payload["admission_id"]].compactMap(\.string).first { !$0.isEmpty }
        switch type {
        case "session.busy":
            resumeEpoch = UUID()
            working = payload["busy"].bool ?? working
            if !working { Task { await reconcile(); await refresh() } }
        case "session.info":
            if let model = payload["model"].string, let current = conversationModel,
               (model != current.current.model || (payload["provider"].string.map { $0 != "custom" && $0 != current.current.provider } ?? false)),
               !changingModel {
                Task { await reconcile() }
            }
            if let running = payload["running"].bool {
                resumeEpoch = UUID()
                let finished = working && !running
                working = running
                if finished { Task { await reconcile(); await refresh() } }
            }
        case "error":
            resumeEpoch = UUID()
            // Provider failures can be transient synthetic replies that are
            // absent from durable history. Keep a notice through reconciliation.
            notice = "Hermes could not complete this request. Check the bot's model provider and server connection, then try again."
            working = false; Task { await reconcile() }
        case "message.interrupted", "session.interrupted":
            resumeEpoch = UUID()
            working = false; Task { await reconcile() }
        case "message.start":
            guard ChatMessage.isConversationRole(payload["role"].string ?? params["role"].string ?? "assistant") else { return }
            resumeEpoch = UUID(); working = true; streamMessageID = nil; streamAdmissionID = admissionID
            streamDisplayKind = payload["display_kind"].string ?? params["display_kind"].string
        case "message.delta":
            let role = payload["role"].string ?? params["role"].string ?? "assistant"
            guard ChatMessage.isConversationRole(role) else { return }
            resumeEpoch = UUID()
            let text = payload["text"].string ?? params["text"].string ?? ""
            guard !text.isEmpty else { return }
            working = true
            if streamAdmissionID == nil { streamAdmissionID = admissionID }
            if let kind = payload["display_kind"].string ?? params["display_kind"].string { streamDisplayKind = kind }
            if let id = streamMessageID, let index = messages.firstIndex(where: { $0.id == id }) {
                messages[index].text += text; messages[index].displayKind = streamDisplayKind
            } else {
                let message = ChatMessage(role: role, text: text, displayKind: streamDisplayKind)
                streamMessageID = message.id; messages.append(message)
            }
        case "message.complete":
            let role = payload["role"].string ?? params["role"].string ?? "assistant"
            guard ChatMessage.isConversationRole(role) else { return }
            resumeEpoch = UUID()
            let content = ChatMessage.textContent(payload["content"] == .null ? payload["text"] : payload["content"])
            let executedModel = payload["usage"]["model"].string
            let executedProvider = payload["usage"]["provider"].string
            let durableID = payload["persisted_turn"]["final_assistant_row_id"].numericIdentifier
                ?? payload["persisted_turn"]["final_assistant_row_id"].string
            let sameAdmission = admissionID != nil && admissionID == streamAdmissionID
            let differentAdmission = admissionID != nil && streamAdmissionID != nil && !sameAdmission
            let alreadyPersisted = durableID.map { id in messages.contains { $0.id == id } } ?? false
            // A replay can arrive while another admission is streaming. Only
            // fold a durable duplicate into a partial when their identities
            // match; common opening words are not delivery evidence.
            let preservesNewerStream = differentAdmission || (streamMessageID != nil && alreadyPersisted && !sameAdmission)
            if !content.isEmpty {
                let id = durableID ?? (preservesNewerStream ? nil : streamMessageID) ?? UUID().uuidString
                let kind = payload["display_kind"].string ?? params["display_kind"].string
                    ?? (preservesNewerStream ? nil : streamDisplayKind)
                    ?? messages.first(where: { $0.id == id })?.displayKind
                // A replayed reply keeps its known time. A new one uses the time it arrived
                // until history supplies the server's time.
                let sentAt = messages.first(where: { $0.id == id })?.sentAt ?? Date().timeIntervalSince1970
                let completed = ChatMessage(id: id, role: role, text: content, executedModel: executedModel, executedProvider: executedProvider, displayKind: kind, sentAt: sentAt)
                    .retainingExecution(from: messages)
                if let index = messages.firstIndex(where: { $0.id == id }) {
                    messages[index] = completed
                    if !preservesNewerStream, let streamed = streamMessageID, streamed != id {
                        messages.removeAll { $0.id == streamed }
                    }
                } else if !preservesNewerStream, let streamed = streamMessageID, let index = messages.firstIndex(where: { $0.id == streamed }) {
                    messages[index] = completed
                } else { messages.append(completed) }
            }
            if !preservesNewerStream { streamMessageID = nil; streamAdmissionID = nil; streamDisplayKind = nil }
            cacheMessages()
            Task { await reconcile(); await refresh() }
        case "session.idle", "session.complete", "agent.end": resumeEpoch = UUID(); working = false; Task { await reconcile(); await refresh() }
        case "status.update":
            resumeEpoch = UUID()
            if ["idle", "complete", "done", "error", "interrupted"].contains(payload["status"].string ?? payload["kind"].string ?? "") { working = false; Task { await reconcile() } }
        case "tool.start", "tool_call":
            resumeEpoch = UUID()
            let name = payload["name"].string ?? payload["tool_name"].string ?? "Using a tool"
            activity.append(name); activity = Array(activity.suffix(30)); working = true
        case "approval.request", "clarify.request":
            resumeEpoch = UUID()
            if payload["prompt_id"] != .null {
                // Native events name a generation-fenced prompt. Re-read the
                // authoritative queue so stale/replayed events cannot open a card.
                Task { await reconcile() }
            } else if let selected {
                var body = payload.object ?? [:]; body["type"] = .string(type.contains("approval") ? "approval" : "clarify")
                if let decision = Decision.parse(.object(body), profile: selected.id, session: sessionID ?? ""), !decisions.contains(where: { $0.id == decision.id }) { decisions.append(decision) }
            }
        case "approval.settled", "clarify.settled":
            resumeEpoch = UUID(); Task { await reconcile() }
        default: break
        }
    }
    private func recordReplayCursor(_ value: JSONValue) {
        guard let cursor = ReplayCursor(value) else { return }
        if cursor.epoch != replayCursor?.epoch || cursor.sequence > (replayCursor?.sequence ?? -1) { replayCursor = cursor }
    }
    private func cancelDecision(_ params: JSONValue) {
        guard let id = params["payload"]["id"].string else { return }
        let canceled = decisions.filter {
            ($0.id == id || $0.queueID == id)
                && (params["profile"].string == nil || params["profile"].string == $0.profile)
                && (params["session_id"].string == nil || params["session_id"].string == $0.sessionID)
        }
        guard !canceled.isEmpty else { return }
        resumeEpoch = UUID()
        decisions.removeAll { canceled.contains($0) }
        let receipts = canceled.map(PendingDecisionResponse.init)
        local.content.pendingDecisionResponses = local.content.pendingDecisionResponses.filter { pending in
            !receipts.contains { $0.profile == pending.profile && $0.sessionID == pending.sessionID && $0.requestID == pending.requestID }
        }
        updateDecisionLocks(); persist()
    }
    private static var localNetworkSettings: String? {
        #if os(macOS)
        if #available(macOS 15, *) { return "System Settings › Privacy & Security › Local Network" }
        return nil
        #else
        // The iPad app on a Mac can't tell which macOS settings exist.
        return ProcessInfo.processInfo.isiOSAppOnMac ? nil : "Settings › Privacy & Security › Local Network"
        #endif
    }
    private func startReconnect() {
        guard reconnectTask == nil else { return }
        let reconnect = UUID(); reconnectEpoch = reconnect
        reconnectTask = Task { [weak self] in
            defer { if self?.reconnectEpoch == reconnect { self?.reconnectTask = nil } }
            for delay in [1, 2, 4, 8, 16, 30] {
                try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
                guard let self, !Task.isCancelled, self.reconnectEpoch == reconnect, !self.connected,
                      let saved = self.currentSessionLogin, !self.demo,
                      self.hasAISharingConsent else { return }
                await self.connect(password: saved.password, remember: false, automatic: true)
                if self.connected { return }
            }
        }
    }
}

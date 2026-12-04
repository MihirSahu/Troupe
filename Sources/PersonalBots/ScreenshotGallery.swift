#if DEBUG
import SwiftUI
import BotsCore

/// Deterministic screen routing for actual simulator captures. This path skips
/// launch/sign-in, uses no transport, and never sends a bot or routine request.
enum ScreenshotScreen: String, CaseIterable {
    case roster, search
    case searchEmpty = "search-empty", fleetEmpty = "fleet-empty", fleetHidden = "fleet-hidden", offline
    case conversation, markdown, conversationEmpty = "conversation-empty", working, approval, clarification
    case attachmentMenu = "attachment-menu", attachments, details
    case botList = "bot-list"
    case connection, connectionSignedIn = "connection-signed-in"
    case routineHistory = "routine-history"

    static var requested: Self? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "--screenshot-screen"), args.indices.contains(index + 1) else { return nil }
        return Self(rawValue: args[index + 1])
    }

    var conversationScreen: Bool {
        [.conversation, .markdown, .conversationEmpty, .working, .approval, .clarification, .attachmentMenu, .attachments].contains(self)
    }
    var modal: Bool {
        [.details, .botList, .connection, .connectionSignedIn, .routineHistory].contains(self)
    }
}

struct ScreenshotRoot: View {
    let screen: ScreenshotScreen
    @State private var model: AppModel
    @State private var presented = false
    @State private var path: [String]

    init(screen: ScreenshotScreen) {
        self.screen = screen
        let preview = AppModel(directory: FileManager.default.temporaryDirectory.appendingPathComponent("troupe-screenshot-" + UUID().uuidString))
        preview.preview()
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--screenshot-long-names") {
            preview.bots = preview.bots.map { bot in
                var value = bot
                if value.isPinned { value.name = "Saturday neighborhood events" }
                return value
            }
        }
        preview.profile = ServerProfile(name: "My Hermes", url: "https://hermes.example.com", username: "demo")
        do { try preview.allowAISharing() }
        catch { preconditionFailure("Could not seed isolated sharing consent: \(error)") }
        preview.connected = true
        let bot = preview.bots.first { $0.id == "health" }!
        preview.selected = bot
        preview.messages = [
            ChatMessage(id: "sample-user", role: "user", text: "Any ideas for dinner tonight?"),
            ChatMessage(id: "sample-reply", role: "assistant", text: "A simple dinner for tonight:\n\n**Lemon chickpea bowls**\n\n- Warm chickpeas with olive oil and smoked paprika.\n- Add rice, cucumber, and a spoonful of yogurt.\n- Finish with lemon and any herbs you have.\n\nAbout 20 minutes. Want me to adapt it to what’s in your pantry?")
        ]
        preview.routines = Self.routines
        if args.contains("--screenshot-long-chat") {
            preview.messages = (0..<30).map { index in
                ChatMessage(id: "history-\(index)", role: index.isMultiple(of: 2) ? "user" : "assistant", text: "Message \(index + 1). Planning a simple dinner and reviewing the week's confirmed habits.")
            }
        }
        switch screen {
        case .markdown:
            preview.messages = [ChatMessage(id: "sample-markdown", role: "assistant", text: InteractionPreview.markdown)]
        case .connection: preview.connected = false
        case .offline: preview.demo = false; preview.connected = false
        case .fleetEmpty: preview.bots = []
        case .fleetHidden:
            preview.bots = preview.bots.map { bot in var value = bot; value.metadata["hidden"] = .bool(true); return value }
        case .conversationEmpty: preview.messages = []
        case .working:
            preview.messages = [ChatMessage(id: "sample-working", role: "user", text: "Review my habits for this week.")]
            preview.working = true
            preview.activity = ["Reading confirmed habit logs", "Preparing your weekly review"]
            preview.draft = "Include ideas for next week too."
        case .approval:
            preview.messages = [ChatMessage(id: "sample-approval", role: "assistant", text: "I’ve prepared a calendar reminder. Please review the action before I create it.")]
            preview.decisions = [Self.decision(kind: "approval", prompt: "Create a Google Calendar reminder: Saturday health review, Saturday at 10:00 AM, 15 minutes.")]
        case .clarification:
            preview.messages = [ChatMessage(id: "sample-question", role: "assistant", text: "I can help plan dinner. One quick question first.")]
            preview.decisions = [Self.decision(kind: "clarify", prompt: "How many people are you cooking for tonight?")]
        case .attachments:
            preview.messages = [ChatMessage(id: "sample-receipt", role: "assistant", text: "Attach your receipt and I can help update your pantry.")]
            preview.screenshotAttachment()
            preview.draft = "Please add these groceries to my pantry."
        default: break
        }
        _model = State(initialValue: preview)
        _path = State(initialValue: screen.conversationScreen ? ["conversation"] : [])
    }

    private var bot: Bot { model.bots.first { $0.id == "health" } ?? Bot.samples[2] }
    private var search: String { screen == .search ? "mail" : screen == .searchEmpty ? "gardening" : "" }

    var body: some View {
        NavigationStack(path: $path) {
            RosterView(model: model, select: { _ in }, settings: {}, preferences: {}, initialSearch: search)
                .navigationDestination(for: String.self) { _ in
                    ConversationView(model: model, bot: bot, previewAttachmentMenu: screen == .attachmentMenu)
                }
        }.botNavigationChrome()
        .sheet(isPresented: $presented) { modalContent }
        .task { presented = screen.modal }
        .allowsHitTesting(false)
        .environment(\.dynamicTypeSize, ProcessInfo.processInfo.arguments.contains("--screenshot-large-type") ? .accessibility3 : .large)
    }

    @ViewBuilder private var modalContent: some View {
        switch screen {
        case .connection, .connectionSignedIn: ConnectionView(model: model)
        case .botList: BotListPreferencesView(model: model)
        case .routineHistory: RoutineHistoryView(history: Self.history)
        default: BotDetailsView(model: model, bot: bot)
        }
    }

    // Static, schema-valid fixtures. Failure here is a broken development fixture.
    private static var routines: [Routine] {
        do {
            return try Routine.decode(.array([
                .object(["id": .string("weekly-review"), "name": .string("Saturday health review"), "prompt": .string("Review my confirmed food and habit logs. Summarize the week and suggest one small change."), "schedule": .string("0 10 * * 6"), "enabled": .bool(true)]),
                .object(["id": .string("evening-check-in"), "name": .string("Evening check-in"), "prompt": .string("Ask which habits I completed today."), "schedule": .string("0 20 * * *"), "enabled": .bool(false)])
            ]))
        } catch { preconditionFailure("Invalid screenshot routine fixtures") }
    }
    private static func decision(kind: String, prompt: String) -> Decision {
        guard let value = Decision.parse(.object(["type": .string(kind), "request_id": .string("sample-request"), "question": .string(prompt), "choices": .array([.string("once"), .string("deny")])]), profile: "health", session: "sample-session") else { preconditionFailure("Invalid screenshot decision fixture") }
        return value
    }
    private static let history = """
    {
      "runs": [
        {
          "job_id": "weekly-review",
          "started_at": "2026-10-17T15:00:00Z",
          "status": "completed",
          "summary": "Weekly review ready in Bot Chat."
        },
        {
          "job_id": "weekly-review",
          "started_at": "2026-10-10T15:00:00Z",
          "status": "completed",
          "summary": "Weekly review ready in Bot Chat."
        }
      ]
    }
    """
}
#endif

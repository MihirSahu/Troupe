import SwiftUI
import BotsCore
#if os(macOS)
import AppKit
#endif

@main
struct PersonalBotsApp: App {
    @State private var model = AppModel()
    init() {
        #if os(macOS) && DEBUG
        // Export our own fixture view, not a screen capture of another app.
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "--render-preview"), args.indices.contains(index + 1) {
            let preview = AppModel(); preview.preview()
            let view = RosterFixtureRender(bots: preview.bots)
                .frame(width: args.contains("--compact") ? 320 : 393, height: args.contains("--compact") ? 740 : 853)
                .environment(\.dynamicTypeSize, args.contains("--large-type") ? .accessibility3 : .large)
                .preferredColorScheme(.dark).foregroundStyle(Palette.primary)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            if let image = renderer.cgImage {
                let representation = NSBitmapImageRep(cgImage: image)
                if let png = representation.representation(using: .png, properties: [:]) {
                    do { try png.write(to: URL(fileURLWithPath: args[index + 1])); exit(0) }
                    catch { fputs("Could not export preview.\n", stderr); exit(1) }
                }
            }
            fputs("Could not render preview.\n", stderr); exit(1)
        }
        // Log main-thread stalls in Debug Mac builds; Release and iOS exclude it.
        MainThreadStallWatchdog.shared.start()
        #endif
    }
    var body: some Scene {
        #if os(macOS)
        Window("Troupe", id: "personal-bots") { windowContent }
        .defaultSize(width: 1100, height: 780)
        .windowToolbarStyle(.unified)
        .commands {
            SidebarCommands()
            CommandGroup(replacing: .newItem) { }
            CommandGroup(after: .textEditing) {
                Button("Find bot") { NotificationCenter.default.post(name: .focusBotsSearch, object: nil) }.keyboardShortcut("f", modifiers: .command)
            }
        }
        #else
        WindowGroup { windowContent }
        #endif
    }

    private var windowContent: some View {
        Group {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--interaction-test") { InteractionPreview() }
            else if let screen = ScreenshotScreen.requested { ScreenshotRoot(screen: screen) }
            else { client }
            #else
            client
            #endif
        }.preferredColorScheme(.dark).tint(.white)
    }

    private var client: some View {
        FirstLaunchView {
            RootView(model: model).task { await model.launch() }
        }
    }
}

struct RootView: View {
    @Bindable var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var settings = false
    @State private var preferences = false
    @State private var path: [String] = []
    @State private var sidebarVisibility = NavigationSplitViewVisibility.all
    @State private var desktopSearchRequest = 0

    var body: some View {
        Group {
            #if os(macOS)
            NavigationSplitView(columnVisibility: $sidebarVisibility) {
                DesktopRosterView(model: model, select: { bot in Task { await model.open(bot) } }, settings: { settings = true }, searchRequest: desktopSearchRequest)
                    .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 380)
            } detail: {
                Group {
                    if let bot = model.selected {
                        ConversationView(model: model, bot: bot).id(bot.id)
                    } else {
                        ContentUnavailableView("Your bots, at home", systemImage: "bubble.left.and.bubble.right", description: Text("Choose a bot to pick up the conversation."))
                            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Palette.canvas)
                    }
                }.frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
            }.navigationSplitViewStyle(.balanced)
                .botWindowChrome()
            #else
            NavigationStack(path: $path) {
                roster { bot in model.showCached(bot); path.append(bot.id) }
                    .navigationDestination(for: String.self) { id in
                        if let bot = model.bots.first(where: { $0.id == id }) {
                            ConversationView(model: model, bot: bot).id(bot.id).task {
                                if model.selected?.id == bot.id { await model.refreshConversation() }
                                else { await model.open(bot) }
                            }
                        }
                    }
            }.botNavigationChrome()
            #endif
        }
        .foregroundStyle(Palette.primary)
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: .focusBotsSearch)) { _ in
            sidebarVisibility = .all
            desktopSearchRequest &+= 1
        }
        #endif
        .sheet(isPresented: $settings) { ConnectionView(model: model) }
        .sheet(isPresented: $preferences) { BotListPreferencesView(model: model) }
        .onChange(of: model.selected?.id) { _, id in if id == nil { path = [] } }
        .alert("Troupe", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) { Button("OK") { model.notice = nil } } message: { Text(model.notice ?? "") }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task {
                    if model.connected { await model.refresh(); await model.reconcile() }
                    else { await model.launch() }
                }
            }
            if phase != .active { model.saveDraft() }
        }
    }

    private func roster(select: @escaping (BotsCore.Bot) -> Void) -> some View {
        RosterView(model: model, select: select, settings: { settings = true }, preferences: { preferences = true })
    }
}

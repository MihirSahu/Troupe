import SwiftUI
import BotsCore

struct RosterView: View {
    @Bindable var model: AppModel
    let select: (Bot) -> Void
    let settings: () -> Void
    let preferences: () -> Void
    var initialSearch = ""
    @State private var search = ""
    @FocusState private var searching: Bool

    private var visible: [Bot] { model.bots.filter { !$0.isHidden && (search.isEmpty || ($0.name + " " + $0.description).localizedCaseInsensitiveContains(search)) } }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if search.isEmpty && !visible.filter(\.isPinned).isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 30) {
                            ForEach(visible.filter(\.isPinned)) { bot in
                                Button { open(bot) } label: {
                                    PinnedBotLabel(bot: bot, unread: model.unread(bot), working: model.isWorking(bot))
                                }.buttonStyle(BotPressStyle()).accessibilityLabel("Open \(bot.name)")
                                    .accessibilityIdentifier("bot-\(bot.id)")
                                    .accessibilityValue(botListStatus(unread: model.unread(bot), working: model.isWorking(bot)))
                                    .contextMenu { botActions(bot) }
                            }
                        }.padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 15)
                    }
                }
                if model.bots.isEmpty {
                    ContentUnavailableView {
                        Label(model.connecting ? "Connecting…" : "Your bots live here", systemImage: "bubble.left.and.bubble.right")
                    } description: { Text(model.connected ? "Connected to Hermes. Create a bot in Hermes Bot Mode, then refresh this list." : "A quiet place for your own team of bots.") } actions: {
                        if model.connected { Button("Refresh bots") { Task { await model.refresh() } } }
                        else { Button("Connect to Hermes", action: openSettings).buttonStyle(.borderedProminent).tint(.blue) }
                    }.padding(.top, 80)
                } else if visible.isEmpty && search.isEmpty {
                    ContentUnavailableView {
                        Label("Your bots are hidden", systemImage: "eye.slash")
                    } description: { Text("Show them again from Your bot list. Their routines keep running.") } actions: {
                        Button("Your bot list", action: openPreferences)
                    }.padding(.top, 40)
                } else if visible.isEmpty { ContentUnavailableView.search(text: search).padding(.top, 40) }
                ForEach(visible.filter { !search.isEmpty || !$0.isPinned }) { bot in
                    Button { open(bot) } label: { BotRow(bot: bot, unread: model.unread(bot), working: model.isWorking(bot)) }
                        .buttonStyle(BotPressStyle()).padding(.horizontal, 20)
                        .accessibilityIdentifier("bot-\(bot.id)")
                        .contextMenu { botActions(bot) }
                }
            }.padding(.bottom, 12)
        }
        .background(Palette.canvas)
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await model.refresh() }
        #if os(macOS)
        .safeAreaInset(edge: .top, spacing: 0) {
            BotChromeGroup {
                HStack {
                    RoundControl(icon: "person.crop.circle", label: "Connection and settings", action: openSettings)
                    Spacer()
                    if model.connecting { ProgressView().controlSize(.small) }
                    else if model.demo { Text("Preview").font(.caption).foregroundStyle(Palette.secondary) }
                    else if !model.connected && !model.bots.isEmpty { Button("Reconnect", action: openSettings).font(.caption).foregroundStyle(.blue) }
                    Spacer()
                }
            }.padding(.horizontal, 20).padding(.vertical, 8).background { ChromeSurface() }
        }
        #endif
        .safeAreaInset(edge: .bottom, spacing: 0) {
            BotChromeGroup {
                HStack(alignment: .center, spacing: 12) {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").font(.title3)
                        TextField("Search", text: $search).textFieldStyle(.plain).focused($searching).submitLabel(.search).accessibilityLabel("Search bots")
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .onSubmit { searching = false }
                        if !search.isEmpty {
                            Button { search = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }.buttonStyle(BotPressStyle()).accessibilityLabel("Clear search")
                        }
                    }.foregroundStyle(Palette.secondary).padding(.horizontal, 16).padding(.vertical, 2).frame(minHeight: 48)
                        // Let the icon and padding focus search without taking
                        // taps away from the editor or its clear button.
                        .background {
                            Capsule().fill(.clear).contentShape(Capsule())
                                .onTapGesture { searching = true }
                        }
                        .botControlSurface(in: Capsule())
                        .accessibilityIdentifier("bot-search-bar")
                }
            }.padding(.horizontal, 20).padding(.top, 18).padding(.bottom, searchBottomPadding).background { ChromeSurface() }
        }
        #if os(iOS)
        // NavigationStack retains the roster behind a chat. Its floating bar
        // must only avoid the keyboard owned by this screen's search editor;
        // a chat keyboard can otherwise leave a cached inset after a back swipe.
        .ignoresSafeArea(searching ? [] : .keyboard, edges: .bottom)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if #available(iOS 26, *) {
                ToolbarItem(placement: .topBarLeading) { profileControl }
                    // RoundControl already owns a circular glass surface. A
                    // second toolbar plate stacks another pressed highlight.
                    .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .topBarLeading) { profileControl }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if model.connecting {
                    ProgressView().controlSize(.small).accessibilityLabel("Connecting to Hermes")
                } else if let status = model.connectionStatus {
                    Button(action: openSettings) {
                        Text(status).font(.caption).lineLimit(1)
                    }.accessibilityLabel(status + ". Connection and settings")
                } else if model.demo {
                    Text("Preview").font(.caption).foregroundStyle(Palette.secondary)
                }
            }
        }
        #endif
        .onReceive(NotificationCenter.default.publisher(for: .focusBotsSearch)) { _ in searching = true }
        .onAppear { if !initialSearch.isEmpty { search = initialSearch } }
        .onDisappear { searching = false }
    }

    private func open(_ bot: Bot) {
        // Resign before pushing, including when opening a filtered result
        // while the search keyboard is still on screen. Keep the query intact.
        searching = false
        select(bot)
    }

    private func openSettings() {
        // A sheet keeps its presenting roster alive, so onDisappear does not
        // release search focus before the sheet's keyboard takes over.
        searching = false
        settings()
    }

    private func openPreferences() {
        searching = false
        preferences()
    }

    private var profileControl: some View {
        RoundControl(icon: "person.crop.circle", label: "Connection and settings", action: openSettings)
            .accessibilityIdentifier("connection-settings")
    }

    private var searchBottomPadding: CGFloat {
        #if os(iOS)
        // Match Messages' lower resting position, but keep the control clear
        // of the keyboard while editing. The home-indicator safe area remains.
        InputBarLayout.bottomPadding(isFocused: searching)
        #else
        6
        #endif
    }

    @ViewBuilder private func botActions(_ bot: Bot) -> some View {
        Button(bot.isPinned ? "Unpin" : "Pin", systemImage: bot.isPinned ? "pin.slash" : "pin") { model.setLocalFlag(bot, key: "pinned", value: !bot.isPinned) }
        Button("Hide bot", systemImage: "eye.slash") { model.setLocalFlag(bot, key: "hidden", value: true) }
    }
}

extension Notification.Name { static let focusBotsSearch = Notification.Name("PersonalBots.focusSearch") }

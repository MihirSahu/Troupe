#if os(macOS)
import AppKit
import SwiftUI
import BotsCore

/// A native, keyboard-navigable sidebar for the same persistent bot chats.
struct DesktopRosterView: View {
    @Bindable var model: AppModel
    let select: (Bot) -> Void
    let settings: () -> Void
    var searchRequest = 0
    @State private var search = ""
    @FocusState private var searching: Bool

    private var visible: [Bot] {
        model.bots.filter { !$0.isHidden && (search.isEmpty || ($0.name + " " + $0.description).localizedCaseInsensitiveContains(search)) }
    }

    private var selection: Binding<String?> {
        Binding(get: { model.selected?.id }, set: { id in
            guard let bot = visible.first(where: { $0.id == id }) else { return }
            // Opening a chat hands focus to its composer. On a click, release the
            // list's focus in the same event, so the row draws only the unfocused
            // selection instead of flashing the focused blue first.
            if id != model.selected?.id, let event = NSApp.currentEvent,
               [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type),
               let window = event.window ?? NSApp.keyWindow, window.firstResponder is NSTableView {
                window.makeFirstResponder(nil)
            }
            select(bot)
        })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.secondary)
                TextField("Search bots", text: $search)
                    .textFieldStyle(.plain).focused($searching).autocorrectionDisabled()
                    .accessibilityIdentifier("bot-search")
                    .onSubmit { searching = false }
                    .onExitCommand { search = ""; searching = false }
                if !search.isEmpty {
                    Button { search = ""; searching = true } label: {
                        Image(systemName: "xmark.circle.fill")
                    }.buttonStyle(.plain).foregroundStyle(Palette.secondary)
                        .accessibilityLabel("Clear search").help("Clear search")
                }
            }
            .font(.body).padding(10)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 6)
            .task(id: searchRequest) {
                guard searchRequest > 0 else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                searching = true
            }

            List(selection: selection) {
                ForEach(visible) { bot in
                    DesktopBotRow(bot: bot, unread: model.unread(bot), working: model.isWorking(bot))
                        .tag(bot.id)
                        .accessibilityIdentifier("bot-\(bot.id)")
                        .contextMenu { botActions(bot) }
                }
            }
            .listStyle(.sidebar)
            .accessibilityIdentifier("desktop-bot-list")
            .overlay {
                if visible.isEmpty {
                    ContentUnavailableView {
                        Label(model.bots.isEmpty ? "Your bots live here" : search.isEmpty ? "Your bots are hidden" : "No matching bots",
                              systemImage: search.isEmpty ? "bubble.left.and.bubble.right" : "magnifyingglass")
                    } description: {
                        Text(model.bots.isEmpty ? (model.connected ? "No bots are available on this server yet." : "Connect to your Hermes server to see your bots.") : search.isEmpty ? "Show bots from Connection → Your bot list." : "Try another name or description.")
                    }
                }
            }

            Button(action: settings) {
                HStack(spacing: 10) {
                    Image(systemName: "person.crop.circle").font(.title2)
                        .frame(width: 36, height: 36).contentShape(Circle())
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Troupe").font(.callout.weight(.medium))
                        Text(status).font(.caption).foregroundStyle(Palette.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    // The status value already says it is connecting. An exposed
                    // spinner turns this whole button into a progress indicator.
                    if model.connecting { ProgressView().controlSize(.small).accessibilityHidden(true) }
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(BotPressStyle())
            .accessibilityLabel("Connection and settings").accessibilityValue(status)
            .accessibilityIdentifier("connection-settings")
            .help("Connection and settings")
        }
        .navigationTitle("Troupe")
    }

    private var status: String {
        if model.demo { return "Preview" }
        return model.connectionStatus ?? (model.connected ? model.profile.name : "Connect to Hermes")
    }

    @ViewBuilder private func botActions(_ bot: Bot) -> some View {
        Button(bot.isPinned ? "Unpin" : "Pin", systemImage: bot.isPinned ? "pin.slash" : "pin") {
            model.setLocalFlag(bot, key: "pinned", value: !bot.isPinned)
        }
        Button("Hide bot", systemImage: "eye.slash") {
            model.setLocalFlag(bot, key: "hidden", value: true)
        }
    }
}

private struct DesktopBotRow: View {
    let bot: Bot
    let unread: Bool
    let working: Bool

    var body: some View {
        HStack(spacing: 10) {
            IdentityFace(bot: bot, size: 36).thinking(working)
            VStack(alignment: .leading, spacing: 4) {
                Text(bot.name).font(.body.weight(.medium)).lineLimit(1)
                    .help(bot.name)
                Text(working ? "Thinking…" : bot.displayPreview).font(.callout).foregroundStyle(Palette.secondary).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if bot.isPinned {
                Image(systemName: "pin.fill").font(.caption2).foregroundStyle(Palette.secondary)
                    .accessibilityLabel("Pinned")
            }
            if unread { Circle().fill(.blue).frame(width: 6, height: 6).accessibilityHidden(true) }
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
        .accessibilityValue(botListStatus(unread: unread, working: working))
    }
}
#endif

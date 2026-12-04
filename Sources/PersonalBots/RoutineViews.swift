import SwiftUI
import BotsCore

struct BotDetailsView: View {
    @Bindable var model: AppModel
    let bot: Bot
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var history: String?
    @State private var details: BotDetails?
    @State private var detailsError: String?
    @State private var connection: UUID?
    @State private var choosingAvatar = false
    private var currentBot: Bot { model.bots.first { $0.id == bot.id } ?? bot }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 16) {
                            IdentityFace(bot: currentBot, size: 58)
                            identityText
                        }.padding(.vertical, 8)
                    } else {
                        HStack(spacing: 16) {
                            IdentityFace(bot: currentBot, size: 58)
                            identityText
                        }.padding(.vertical, 8)
                    }
                    Button("Change avatar") { choosingAvatar = true }
                        .accessibilityIdentifier("change-avatar")
                        .disabled(!model.connected && !model.demo)
                    DisclosureGroup("Standing instructions") {
                        if let details { Text(details.soul.isEmpty ? "No standing instructions." : details.soul).textSelection(.enabled) }
                        else if let detailsError { Text(detailsError).foregroundStyle(.secondary) }
                        else { ProgressView("Loading instructions…") }
                    }
                }
                Section {
                    routineStatus
                    ForEach(model.routines) { routine in
                        VStack(alignment: .leading, spacing: 8) {
                            if typeSize.isAccessibilitySize {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(routine.name).font(.headline)
                                    routineBadge(routine)
                                }
                            } else {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(routine.name).font(.headline)
                                    Spacer()
                                    routineBadge(routine)
                                }
                            }
                            Text(routine.schedule).font(.subheadline).foregroundStyle(.secondary)
                            if !routine.prompt.isEmpty { Text(routine.prompt).font(.footnote).foregroundStyle(.secondary) }
                            Button("Run history") {
                                if model.demo { history = "Preview only. Connect to Hermes to read this routine's run history." }
                                else { Task {
                                    do {
                                        let result = try await model.routineRuns(routine, bot: bot, connection: connection)
                                        guard !Task.isCancelled, model.isCurrentConnection(connection) else { return }
                                        history = result
                                    } catch { if model.isCurrentConnection(connection) { model.notice = error.localizedDescription } }
                                } }
                            }.font(.caption).frame(minHeight: 44, alignment: .leading)
                                .buttonStyle(.borderless).disabled(!model.connected && !model.demo)
                        }.padding(.vertical, 6)
                    }
                } header: { Text("Routines") } footer: {
                    Text("Ask \(bot.name) in chat to create, change, pause or remove routines. Schedules run on the server, even when the app is closed.")
                }
            }.navigationTitle("Bot details")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
                .onChange(of: model.connectionID) { _, _ in dismiss() }
                .task(id: bot.id) {
                    connection = model.connectionID
                    if model.demo {
                        details = try? BotDetails(.object(["description": .string(bot.description), "soul": .string("Follow this bot's role and keep its durable instructions and records on the server.")]), botID: bot.id)
                    } else {
                        do {
                            let value = try await model.botDetails(bot, connection: connection)
                            guard !Task.isCancelled, model.isCurrentConnection(connection) else { return }
                            details = value
                        } catch { if !Task.isCancelled { detailsError = error.localizedDescription } }
                    }
                }
                .task(id: bot.id) {
                    // Instructions and routines are independent reads. A slow
                    // scheduler must not block the bot's standing instructions.
                    if !model.demo { await model.loadRoutines(bot) }
                }
                .sheet(isPresented: Binding(get: { history != nil }, set: { if !$0 { history = nil } })) {
                    RoutineHistoryView(history: history ?? "")
                }
                .sheet(isPresented: $choosingAvatar) { AvatarPickerView(model: model, bot: currentBot) }
        }
        #if os(macOS)
        .frame(width: 570, height: 650)
        #endif
    }

    private var identityText: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(bot.name).font(.title2)
            Text(details?.description ?? bot.description).foregroundStyle(.secondary)
        }
    }

    private func routineBadge(_ routine: Routine) -> some View {
        Text(routine.enabled ? "Active" : "Paused")
            .font(.caption.weight(.medium))
            .foregroundStyle(routine.enabled ? Color.green : Color.orange)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background((routine.enabled ? Color.green : Color.orange).opacity(0.12), in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder private var routineStatus: some View {
        switch model.routineLoadState {
        case .notLoaded:
            if model.demo {
                if model.routines.isEmpty { Text("No routines yet.").foregroundStyle(.secondary) }
            } else if model.connected {
                ProgressView("Loading routines…")
            } else {
                Text("Connect to Hermes to view routines.").foregroundStyle(.secondary)
            }
        case .loading:
            ProgressView(model.routines.isEmpty ? "Loading routines…" : "Refreshing routines…")
        case .loaded:
            if model.routines.isEmpty { Text("No routines yet.").foregroundStyle(.secondary) }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text(model.routines.isEmpty ? "Couldn’t load routines." : "Couldn’t refresh routines. Showing the previous list.")
                    .font(.callout.weight(.medium))
                Text(message).font(.footnote).foregroundStyle(.secondary)
                Button("Try again") { Task { await model.loadRoutines(bot) } }
                    .frame(minHeight: 44).disabled(!model.connected)
            }
        }
    }
}

struct RoutineHistoryView: View {
    let history: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView { Text(history).font(.system(.caption, design: .monospaced)).textSelection(.enabled).padding() }
                .navigationTitle("Run history")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

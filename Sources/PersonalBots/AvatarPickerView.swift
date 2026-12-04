import SwiftUI
import BotsCore

struct AvatarPickerView: View {
    @Bindable var model: AppModel
    // Keep the opening snapshot stable when a background roster refresh
    // redraws the sheet, so untouched components do not become stale edits.
    @State private var bot: Bot
    @State private var connection: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var color: String
    @State private var shape: Int
    @State private var automatic = false
    @State private var saving = false
    @State private var error: String?

    init(model: AppModel, bot: Bot) {
        self.model = model
        _bot = State(initialValue: bot)
        _connection = State(initialValue: model.connectionID)
        _color = State(initialValue: bot.color)
        _shape = State(initialValue: bot.shape)
    }

    private var canSave: Bool {
        if automatic { return bot.metadata["color"] != nil || bot.metadata["personal_bots_shape"] != nil }
        return color != bot.color || shape != bot.shape
    }

    private var colorName: String {
        Bot.palette.firstIndex(of: color).map { Bot.colorNames[$0] } ?? "Custom color"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 12) {
                        BotFace(color: color, shape: shape, size: 96)
                        Text(bot.name).font(.title2)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 16)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Avatar preview for \(bot.name)")
                    .accessibilityValue("\(colorName), \(Bot.shapeNames[shape])")
                    .accessibilityIdentifier("avatar-preview")
                }
                Section("Shape") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 12)], spacing: 12) {
                        ForEach(Bot.shapeNames.indices, id: \.self) { option in
                            Button { shape = option; automatic = false; error = nil } label: {
                                BotFace(color: color, shape: option, size: 44)
                                    .frame(maxWidth: .infinity, minHeight: 64)
                                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 14))
                                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(shape == option ? Palette.primary : Palette.outline, lineWidth: shape == option ? 2 : 1))
                                    .overlay(alignment: .topTrailing) {
                                        if shape == option {
                                            Image(systemName: "checkmark.circle.fill")
                                                // This decorative badge shares a fixed-size
                                                // portrait tile; scaling it hides the shape.
                                                .font(.system(size: 17)).foregroundStyle(Palette.canvas, Palette.primary)
                                                .padding(5).accessibilityHidden(true)
                                        }
                                    }
                            }
                            .buttonStyle(BotPressStyle())
                            .accessibilityLabel("\(Bot.shapeNames[option]) shape")
                            .accessibilityAddTraits(shape == option ? .isSelected : [])
                            .accessibilityIdentifier("avatar-shape-\(option)")
                        }
                    }.padding(.vertical, 8)
                }
                Section("Color") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 56), spacing: 12)], spacing: 12) {
                        ForEach(Array(Bot.palette.enumerated()), id: \.offset) { index, option in
                            Button { color = option; automatic = false; error = nil } label: {
                                Circle().fill(Color(hex: option)).frame(width: 38, height: 38)
                                    .overlay {
                                        if color == option {
                                            Image(systemName: "checkmark").font(.body.bold()).foregroundStyle(.black)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 56)
                                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(color == option ? Palette.primary : Palette.outline, lineWidth: color == option ? 2 : 1))
                            }
                            .buttonStyle(BotPressStyle())
                            .accessibilityLabel("\(Bot.colorNames[index]) color")
                            .accessibilityAddTraits(color == option ? .isSelected : [])
                            .accessibilityIdentifier("avatar-color-\(index)")
                        }
                    }.padding(.vertical, 8)
                }
                Section {
                    Button("Reset to automatic") {
                        var defaults = bot
                        defaults.metadata.removeValue(forKey: "color")
                        defaults.metadata.removeValue(forKey: "personal_bots_shape")
                        color = defaults.color; shape = defaults.shape; automatic = true; error = nil
                    }.accessibilityIdentifier("avatar-reset")
                } footer: {
                    Text(model.demo ? "Preview only. Changes apply to sample bots." : "Your avatar is saved on Hermes and appears on your other devices when they refresh.")
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .accessibilityIdentifier("avatar-options")
            #if os(iOS)
            .sensoryFeedback(.selection, trigger: shape)
            .sensoryFeedback(.selection, trigger: color)
            #endif
            .disabled(saving)
            .navigationTitle("Choose avatar")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        let change: BotAppearanceChange = automatic ? .automatic : .presets(
                            color: color == bot.color ? nil : color, shape: shape == bot.shape ? nil : shape)
                        saving = true; error = nil
                        Task {
                            defer { saving = false }
                            do {
                                try await model.saveAppearance(change, botID: bot.id, connection: connection)
                                guard !Task.isCancelled, model.connectionID == connection else { return }
                                dismiss()
                            } catch {
                                if model.connectionID == connection { self.error = error.localizedDescription }
                            }
                        }
                    } label: {
                        if saving { ProgressView().accessibilityLabel("Saving avatar") }
                        else { Text("Save") }
                    }
                    .disabled(saving || !canSave || (!model.connected && !model.demo))
                    .accessibilityIdentifier("avatar-save")
                }
            }
            .interactiveDismissDisabled(saving)
            .alert("Couldn’t save avatar", isPresented: Binding(
                get: { error != nil }, set: { if !$0 { error = nil } }
            )) {
                Button("OK", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
            .onChange(of: model.connectionID) { _, _ in dismiss() }
        }
        #if os(macOS)
        .frame(width: 440, height: 630)
        #endif
    }
}

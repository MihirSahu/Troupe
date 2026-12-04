import SwiftUI
import BotsCore

struct ClarificationChoiceView: View {
    @Bindable var model: AppModel
    let decision: Decision
    let target: AttachmentTarget?
    @Environment(\.scenePhase) private var scenePhase
    @State private var answer = ClarificationAnswer()
    @FocusState private var focused: Bool

    private var available: Bool {
        scenePhase == .active && model.conversationReady && target.map(model.isCurrent) == true
            && model.decisions.contains(decision)
            && !model.deciding.contains(decision.id) && !model.uncertainDecisions.contains(decision.id)
    }
    private var canSubmit: Bool { available && (try? answer.wireAnswer(for: decision)) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(decision.multiSelect ? "Select one or more options." : "Select one option.")
                .font(.caption).foregroundStyle(Palette.secondary)
            ForEach(decision.choices.indices, id: \.self) { index in
                choiceRow(decision.choices[index], selected: answer.selectedIndices.contains(index)) {
                    answer.toggleChoice(index, for: decision)
                }
                .accessibilityIdentifier("choice-option-\(index)")
            }
            choiceRow("Other…", selected: answer.otherSelected) { answer.toggleOther(for: decision) }
                .accessibilityLabel("Other, type your answer")
                .accessibilityIdentifier("choice-other")
            if answer.otherSelected {
                TextField("Your answer", text: $answer.otherText)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .accessibilityLabel("Other answer")
                    .accessibilityIdentifier("choice-other-input")
                    .onSubmit { submit() }
            }
            Button("Answer") { submit() }
                .buttonStyle(.borderedProminent).tint(Palette.sendAction)
                .disabled(!canSubmit)
                .accessibilityIdentifier("choice-answer-submit")
        }
        .disabled(!available)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("choice-question")
        .preference(key: ConversationRequestFocusKey.self, value: focused)
        .onChange(of: decision) { _, _ in answer = ClarificationAnswer(); focused = false }
        .onChange(of: target) { _, _ in answer = ClarificationAnswer(); focused = false }
        .onDisappear { answer = ClarificationAnswer(); focused = false }
    }

    private func choiceRow(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: decision.multiSelect
                      ? (selected ? "checkmark.square.fill" : "square")
                      : (selected ? "largecircle.fill.circle" : "circle"))
                    .accessibilityHidden(true)
                Text(label).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .foregroundStyle(Palette.primary)
            .background(selected ? Palette.outline : Palette.canvas, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? Palette.primary : Palette.outline))
            .contentShape(Rectangle())
        }
        .buttonStyle(BotPressStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func submit() {
        guard canSubmit, let target else { return }
        let submitted = answer
        Task { await model.answerChoices(decision, answer: submitted, target: target) }
    }
}

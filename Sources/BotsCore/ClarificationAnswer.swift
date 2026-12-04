import Foundation

/// A local, unsubmitted selection. Answers follow the server's option order,
/// regardless of tap order; indices also distinguish repeated option labels.
public struct ClarificationAnswer: Equatable, Sendable {
    public var selectedIndices: Set<Int> = []
    public var otherSelected = false
    public var otherText = ""

    public init() { }

    public mutating func toggleChoice(_ index: Int, for decision: Decision) {
        guard decision.kind == "clarify", decision.choices.indices.contains(index) else { return }
        if decision.multiSelect {
            if !selectedIndices.insert(index).inserted { selectedIndices.remove(index) }
        } else {
            selectedIndices = [index]
            otherSelected = false
        }
    }

    public mutating func toggleOther(for decision: Decision) {
        guard decision.kind == "clarify", !decision.choices.isEmpty else { return }
        otherSelected.toggle()
        if !decision.multiSelect { selectedIndices = [] }
    }

    public func wireAnswer(for decision: Decision) throws -> String? {
        guard decision.kind == "clarify", !decision.choices.isEmpty,
              selectedIndices.allSatisfy({ decision.choices.indices.contains($0) }) else { return nil }
        var values = decision.choices.indices.filter(selectedIndices.contains).map { decision.choices[$0] }
        if otherSelected {
            let text = otherText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            values.append(text)
        }
        guard !values.isEmpty else { return nil }
        if !decision.multiSelect { return values.count == 1 ? values[0] : nil }
        // Hermes clarify.lock accepts one string. Its clarify tool decodes a
        // JSON array string for multi-select, including an optional Other item.
        return String(decoding: try JSONValue.array(values.map(JSONValue.string)).data(), as: UTF8.self)
    }
}

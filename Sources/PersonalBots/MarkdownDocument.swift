import Foundation

/// Foundation handles Markdown syntax and inline attributes. Keep its block
/// hierarchy too: Text alone flattens table cells and loses list structure.
struct MarkdownDocument {
    struct Block: Identifiable {
        enum ColumnAlignment { case leading, center, trailing }
        enum Kind {
            case paragraph, heading(Int), orderedList, unorderedList, listItem(Int)
            case code(String?), quote, table([ColumnAlignment]), row(header: Bool), cell(Int)
        }
        let id: Int
        let kind: Kind
        var text = AttributedString()
        var children: [Block] = []

        var plainText: String { String(text.characters) + children.map(\.plainText).joined() }
    }

    let blocks: [Block]

    init(_ source: String) {
        guard let parsed = try? AttributedString(markdown: source), !parsed.characters.isEmpty else {
            blocks = source.isEmpty ? [] : [Block(id: 0, kind: .paragraph, text: AttributedString(source))]
            return
        }
        var result: [Block] = []
        for run in parsed.runs {
            var text = AttributedString(parsed[run.range])
            text[AttributeScopes.FoundationAttributes.PresentationIntentAttribute.self] = nil
            let path = run[AttributeScopes.FoundationAttributes.PresentationIntentAttribute.self]?.components.reversed().map { component in
                Block(id: component.identity, kind: Self.kind(component.kind))
            } ?? [Block(id: 0, kind: .paragraph)]
            Self.append(text, along: path[...], to: &result)
        }
        blocks = result
    }

    private static func append(_ text: AttributedString, along path: ArraySlice<Block>, to blocks: inout [Block]) {
        guard let next = path.first else { return }
        if blocks.last?.id != next.id { blocks.append(next) }
        let index = blocks.count - 1
        if path.count == 1 { blocks[index].text.append(text) }
        else { append(text, along: path.dropFirst(), to: &blocks[index].children) }
    }

    private static func kind(_ intent: PresentationIntent.Kind) -> Block.Kind {
        switch intent {
        case .header(let level): return .heading(level)
        case .orderedList: return .orderedList
        case .unorderedList: return .unorderedList
        case .listItem(let ordinal): return .listItem(ordinal)
        case .codeBlock(let hint): return .code(hint)
        case .blockQuote: return .quote
        case .table(let columns):
            return .table(columns.map { column in
                switch column.alignment {
                case .center: return .center
                case .right: return .trailing
                default: return .leading
                }
            })
        case .tableHeaderRow: return .row(header: true)
        case .tableRow: return .row(header: false)
        case .tableCell(let index): return .cell(index)
        default: return .paragraph
        }
    }
}

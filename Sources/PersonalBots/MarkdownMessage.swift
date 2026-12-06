import SwiftUI

struct MarkdownMessage: View, Equatable {
    let text: String
    var body: some View {
        MarkdownBlocks(blocks: MarkdownDocument(text).blocks)
            .tint(Palette.link)
            // No text selection: long-press (right-click on a Mac) opens the reply's details,
            // and a Mac's text menu would replace that menu.
    }
}

/// Keep links recognizable even inside bold titles, quotes and tables, and
/// when the surrounding app uses a white control tint. Preserve native URL
/// handling and inline emphasis instead of replacing links with gestures.
enum MarkdownLinkStyle {
    static func apply(to source: AttributedString) -> AttributedString {
        var styled = source
        for run in source.runs where run[AttributeScopes.FoundationAttributes.LinkAttribute.self] != nil {
            styled[run.range][AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = Palette.link
            styled[run.range][AttributeScopes.SwiftUIAttributes.UnderlineStyleAttribute.self] = Text.LineStyle(pattern: .solid)
        }
        return styled
    }
}

private struct MarkdownBlocks: View {
    let blocks: [MarkdownDocument.Block]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(blocks) { MarkdownBlock(block: $0) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MarkdownBlock: View {
    typealias Block = MarkdownDocument.Block
    let block: Block

    @ViewBuilder var body: some View {
        switch block.kind {
        case .heading(let level):
            Text(MarkdownLinkStyle.apply(to: block.text)).font(level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
                .accessibilityAddTraits(.isHeader)
        case .code(let language):
            VStack(alignment: .leading, spacing: 6) {
                if let language, !language.isEmpty {
                    Text(language).font(.caption).foregroundStyle(Palette.secondary)
                }
                ScrollView(.horizontal) {
                    Text(block.text).font(.system(.callout, design: .monospaced))
                        .fixedSize(horizontal: true, vertical: false)
                }
            }.padding(12).background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
        case .quote:
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(Palette.secondary).frame(width: 3)
                MarkdownBlocks(blocks: block.children)
            }.fixedSize(horizontal: false, vertical: true).foregroundStyle(Palette.secondary)
        case .orderedList, .unorderedList:
            VStack(alignment: .leading, spacing: 8) {
                ForEach(block.children) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(marker(for: item)).foregroundStyle(Palette.secondary)
                            .frame(minWidth: 18, alignment: .trailing)
                        MarkdownBlocks(blocks: item.children)
                    }
                }
            }
        case .table(let columns):
            MarkdownTable(rows: block.children, columns: columns)
        default:
            if block.children.isEmpty { Text(MarkdownLinkStyle.apply(to: block.text)).fixedSize(horizontal: false, vertical: true) }
            else { MarkdownBlocks(blocks: block.children) }
        }
    }

    private func marker(for item: Block) -> String {
        if case .orderedList = block.kind, case .listItem(let ordinal) = item.kind { return "\(ordinal)." }
        return "•"
    }
}

private struct MarkdownTable: View {
    typealias Block = MarkdownDocument.Block
    let rows: [Block]
    let columns: [Block.ColumnAlignment]
    @State private var contentWidth: CGFloat?

    var body: some View {
        ScrollView(.horizontal) {
            MarkdownTableLayout(columnCount: columns.count) {
                ForEach(rows) { row in
                    ForEach(columns.indices, id: \.self) { column in
                        // Empty cells have no attributed runs. Preserve their
                        // column instead of shifting the remaining values left.
                        Text(displayCell(row, column: column))
                            .fontWeight(isHeader(row) ? .semibold : .regular)
                            .multilineTextAlignment(textAlignment(column))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(10)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment(column))
                            .background {
                                Rectangle().fill(isHeader(row) ? Palette.outline.opacity(0.65) : Palette.surface)
                            }
                            .overlay(alignment: .bottom) { Rectangle().fill(Palette.outline).frame(height: 1) }
                            .accessibilityLabel(accessibilityLabel(row, column: column))
                    }
                }
            }
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(key: MarkdownTableWidthKey.self, value: geometry.size.width)
                }
            }
        }
        .onPreferenceChange(MarkdownTableWidthKey.self) { if $0 > 0 { contentWidth = $0 } }
        .frame(maxWidth: contentWidth, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.outline))
        .accessibilityIdentifier("markdown-table")
    }

    private func cell(_ row: Block, column: Int) -> AttributedString {
        row.children.first { if case .cell(let index) = $0.kind { return index == column }; return false }?.text ?? AttributedString()
    }
    private func displayCell(_ row: Block, column: Int) -> AttributedString {
        let value = cell(row, column: column)
        // An empty Text has neither a line box nor an accessibility element.
        // A nonbreaking space preserves both; VoiceOver still hears "Empty".
        return value.characters.isEmpty ? AttributedString("\u{00a0}") : MarkdownLinkStyle.apply(to: value)
    }
    private func isHeader(_ row: Block) -> Bool { if case .row(header: true) = row.kind { return true }; return false }
    private func alignment(_ column: Int) -> Alignment {
        switch columns[column] { case .leading: .topLeading; case .center: .top; case .trailing: .topTrailing }
    }
    private func textAlignment(_ column: Int) -> TextAlignment {
        switch columns[column] { case .leading: .leading; case .center: .center; case .trailing: .trailing }
    }
    private func accessibilityLabel(_ row: Block, column: Int) -> String {
        let value = String(cell(row, column: column).characters)
        guard !isHeader(row), let header = rows.first(where: isHeader) else { return value }
        return String(cell(header, column: column).characters) + ": " + (value.isEmpty ? "Empty" : value)
    }
}

private struct MarkdownTableWidthKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Measure wrapped cells at their final column width before assigning row
/// heights. A Grid's ideal-width pass inside a horizontal ScrollView can size
/// rows as single lines, then draw their wrapped text over subsequent rows.
struct MarkdownTableLayout: Layout {
    let columnCount: Int

    struct Measurements {
        let widths: [CGFloat]
        let heights: [CGFloat]
        var size: CGSize { CGSize(width: widths.reduce(0, +), height: heights.reduce(0, +)) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        measurements(subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let measured = measurements(subviews)
        var y = bounds.minY
        for (row, height) in measured.heights.enumerated() {
            var x = bounds.minX
            for (column, width) in measured.widths.enumerated() {
                let index = row * columnCount + column
                guard index < subviews.count else { break }
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                      proposal: ProposedViewSize(width: width, height: height))
                x += width
            }
            y += height
        }
    }

    private func measurements(_ subviews: Subviews) -> Measurements {
        Self.measure(columnCount: columnCount, cellCount: subviews.count) { index, width in
            subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
        }
    }

    static func measure(columnCount: Int, cellCount: Int, cellSize: (Int, CGFloat?) -> CGSize) -> Measurements {
        guard columnCount > 0, cellCount > 0 else { return Measurements(widths: [], heights: []) }
        var widths = Array(repeating: CGFloat(130), count: columnCount)
        for index in 0..<cellCount {
            let column = index % columnCount
            widths[column] = max(widths[column], min(280, cellSize(index, nil).width))
        }
        var heights = Array(repeating: CGFloat.zero, count: (cellCount + columnCount - 1) / columnCount)
        for index in 0..<cellCount {
            let height = cellSize(index, widths[index % columnCount]).height
            heights[index / columnCount] = max(heights[index / columnCount], height)
        }
        return Measurements(widths: widths, heights: heights)
    }
}

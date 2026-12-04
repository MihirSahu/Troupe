import Foundation
import SwiftUI
import Testing
@testable import PersonalBots

struct MarkdownDocumentTests {
    @Test func `table layout measures every row at its final bounded column widths`() {
        let ideal: [CGSize] = [CGSize(width: 70, height: 24), CGSize(width: 400, height: 24),
                              CGSize(width: 90, height: 24), CGSize(width: 1000, height: 24),
                              CGSize(width: 0, height: 24), CGSize(width: 180, height: 24)]
        let measured = MarkdownTableLayout.measure(columnCount: 2, cellCount: ideal.count) { index, width in
            guard let width else { return ideal[index] }
            return CGSize(width: width, height: ceil(ideal[index].width / width) * 24 + 20)
        }
        #expect(measured.widths == [130, 280])
        #expect(measured.heights == [68, 116, 44])
        #expect(measured.size == CGSize(width: 410, height: 228))
        #expect(MarkdownTableLayout.measure(columnCount: 0, cellCount: 0) { _, _ in .zero }.size == .zero)
    }

    @Test func `linked bold event titles remain distinct from surrounding prose`() throws {
        let source = try AttributedString(markdown: "Visit **[Builder night](https://example.com/event)** — free.")
        let styled = MarkdownLinkStyle.apply(to: source)
        let link = try #require(styled.runs.first { $0.link != nil })
        #expect(link.link == URL(string: "https://example.com/event"))
        #expect(link.foregroundColor == Palette.link)
        #expect(link.underlineStyle == Text.LineStyle(pattern: .solid))
        #expect(link.inlinePresentationIntent?.contains(.stronglyEmphasized) == true)
        #expect(styled.runs.filter { $0.link == nil }.allSatisfy { $0.foregroundColor == nil && $0.underlineStyle == nil })
        #expect(String(styled.characters) == "Visit Builder night — free.")
        #expect(source.runs.first { $0.link != nil }?.foregroundColor == nil)
    }

    @Test func `tables retain column alignment empty cells and inline formatting`() throws {
        let document = MarkdownDocument("""
        | Food | Amount | Notes |
        | :--- | :---: | ---: |
        | **Yogurt** | 1 | [Source](https://example.com) |
        | | 2 | a\\|b |
        """)
        let table = try #require(document.blocks.first)
        guard case .table(let columns) = table.kind else { Issue.record("Expected a table"); return }
        #expect(columns.count == 3)
        guard case .leading = columns[0], case .center = columns[1], case .trailing = columns[2] else {
            Issue.record("Column alignment was lost"); return
        }
        #expect(table.children.count == 3)
        let cells = table.children[1].children
        #expect(cells.map(\.plainText) == ["Yogurt", "1", "Source"])
        #expect(cells[0].text.runs.first?.inlinePresentationIntent?.contains(.stronglyEmphasized) == true)
        #expect(cells[2].text.runs.first?.link == URL(string: "https://example.com"))
        let sparse = table.children[2].children
        #expect(sparse.map(\.plainText) == ["2", "a|b"])
        guard case .cell(1) = sparse[0].kind, case .cell(2) = sparse[1].kind else {
            Issue.record("Empty table cell shifted data into another column"); return
        }
    }

    @Test func `headings paragraphs lists quotes and fenced code keep separate blocks`() throws {
        let document = MarkdownDocument("""
        ## Weekly review

        First paragraph.

        3. One
        4. Two

        > A quote

        ```text
        | Literal | table |
        | --- | --- |
        ```
        """)
        #expect(document.blocks.count == 5)
        guard case .heading(2) = document.blocks[0].kind,
              case .orderedList = document.blocks[2].kind,
              case .quote = document.blocks[3].kind,
              case .code("text") = document.blocks[4].kind else {
            Issue.record("Markdown block types were flattened"); return
        }
        #expect(document.blocks[2].children.map(\.plainText) == ["One", "Two"])
        guard case .listItem(3) = document.blocks[2].children[0].kind else {
            Issue.record("Ordered list start was lost"); return
        }
        #expect(document.blocks[4].plainText.contains("| Literal | table |"))
    }

    @Test func `nested lists and streaming incomplete tables preserve visible text`() {
        let nested = MarkdownDocument("- Parent\n  - Child\n\nNext paragraph")
        #expect(nested.blocks.count == 2)
        #expect(nested.blocks[0].plainText == "ParentChild")
        let streaming = MarkdownDocument("| Item | Note |\n| --")
        #expect(streaming.blocks.map(\.plainText).joined().contains("Item"))
        #expect(MarkdownDocument("").blocks.isEmpty)
    }
}

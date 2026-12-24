import Foundation

/// Markdown → `RichDocument`, with the parser in Foundation (GitHub's
/// Markdown: tables, strikethrough and task lists too).
enum MarkdownReader {
    static func read(_ markdown: String) throws -> RichDocument {
        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .full
        let text = try AttributedString(markdown: withoutFrontMatter(markdown), options: options)
        let root = Node(nil)
        for run in text.runs {
            let characters = String(text[run.range].characters)
            let inlineIntent = run.inlinePresentationIntent ?? []
            var node = root
            for component in (run.presentationIntent?.components ?? []).reversed() { node = node.child(component) }
            if inlineIntent.contains(.blockHTML) {
                let block = Node(nil)
                block.html = characters
                root.children.append(block)
                continue
            }
            var inline = RichDocument.Inline(text: characters)
            inline.style.bold = inlineIntent.contains(.stronglyEmphasized)
            inline.style.italic = inlineIntent.contains(.emphasized)
            inline.style.strikethrough = inlineIntent.contains(.strikethrough)
            inline.style.code = inlineIntent.contains(.code)
            inline.style.link = run.link?.relativeString
            if inlineIntent.contains(.lineBreak) { inline.kind = .lineBreak }
            else if inlineIntent.contains(.softBreak) { inline.text = " " }
            else if inlineIntent.contains(.inlineHTML) {
                let isBreak = characters.range(of: "^<br\\s*/?>$", options: [.regularExpression, .caseInsensitive]) != nil
                inline.kind = isBreak ? .lineBreak : .html
            } else if let image = run.imageURL { inline.kind = .image(image.relativeString) }
            node.inlines.append(inline)
        }
        return RichDocument(blocks: root.children.flatMap(\.blocks))
    }

    /// The settings some programs keep between `---` lines at the top.
    static func withoutFrontMatter(_ markdown: String) -> String {
        guard markdown.hasPrefix("---\n") else { return markdown }
        let lines = markdown.components(separatedBy: "\n")
        guard let end = lines.dropFirst().firstIndex(where: { $0 == "---" || $0 == "..." }),
              lines.count > 1, lines[1].range(of: "^[A-Za-z_][\\w -]*:", options: .regularExpression) != nil else { return markdown }
        return lines[(end + 1)...].joined(separator: "\n")
    }

    private final class Node {
        let component: PresentationIntent.IntentType?
        var children: [Node] = []
        var inlines: [RichDocument.Inline] = []
        var html: String?

        init(_ component: PresentationIntent.IntentType?) { self.component = component }

        func child(_ component: PresentationIntent.IntentType) -> Node {
            // Runs come in order, so a block that's still going is the last one.
            if let last = children.last, last.component?.identity == component.identity { return last }
            let node = Node(component)
            children.append(node)
            return node
        }

        var blocks: [RichDocument.Block] {
            if let html { return [.html(html)] }
            let inside = children.flatMap(\.blocks)
            switch component?.kind {
            case .header(let level): return [.heading(min(max(level, 1), 6), inlines)]
            case .paragraph: return [.paragraph(inlines)]
            case .codeBlock(let language):
                var code = inlines.map(\.text).joined()
                if code.hasSuffix("\n") { code.removeLast() }
                return [.code(code, language: language.flatMap { $0.isEmpty ? nil : $0 })]
            case .thematicBreak: return [.rule]
            case .blockQuote: return [.quote(inside)]
            case .unorderedList: return [.list(start: nil, items: children.map(\.item))]
            case .orderedList:
                var start = 1
                if case .listItem(let ordinal)? = children.first?.component?.kind { start = ordinal }
                return [.list(start: start, items: children.map(\.item))]
            case .table(let columns):
                // Empty cells have no text, so they're missing here.
                let rows = children.map { row in
                    var cells = [[RichDocument.Inline]](repeating: [], count: columns.count)
                    for cell in row.children {
                        if case .tableCell(let column)? = cell.component?.kind, cells.indices.contains(column) { cells[column] = cell.inlines }
                    }
                    return cells
                }
                return [.table(.init(alignments: columns.map {
                    switch $0.alignment {
                    case .center: return .center
                    case .right: return .right
                    default: return .left
                    }
                }, rows: rows))]
            default: return inside.isEmpty && !inlines.isEmpty ? [.paragraph(inlines)] : inside
            }
        }

        /// A list item's blocks, with a check box in place of `[ ]`.
        private var item: [RichDocument.Block] {
            var blocks = children.flatMap(\.blocks)
            if case .paragraph(var inlines)? = blocks.first, inlines.first?.kind == .text, let text = inlines.first?.text {
                for (mark, box) in [("[ ] ", "☐ "), ("[x] ", "☑ "), ("[X] ", "☑ ")] where text.hasPrefix(mark) {
                    inlines[0].text = box + text.dropFirst(mark.count)
                    blocks[0] = .paragraph(inlines)
                }
            }
            return blocks
        }
    }
}

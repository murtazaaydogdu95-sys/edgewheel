import Foundation

/// `RichDocument` → Markdown.
enum MarkdownWriter {
    static func write(_ document: RichDocument) -> String {
        let text = blocks(document.blocks)
        return text.isEmpty ? "" : text + "\n"
    }

    private static func blocks(_ blocks: [RichDocument.Block]) -> String {
        var parts: [String] = []
        var previous: RichDocument.Block?
        for block in blocks {
            // Two lists in a row would read as one.
            if case .list? = previous, case .list = block { parts.append("<!-- -->") }
            let text = self.block(block)
            if !text.isEmpty { parts.append(text); previous = block }
        }
        return parts.joined(separator: "\n\n")
    }

    private static func block(_ block: RichDocument.Block) -> String {
        switch block {
        case .heading(let level, let inlines):
            let text = inline(inlines, oneLine: true)
            return text.isEmpty ? "" : String(repeating: "#", count: level) + " " + text
        case .paragraph(let inlines): return startEscaped(inline(inlines))
        case .quote(let inside): return prefixed(blocks(inside), first: "> ", rest: "> ")
        case .rule: return "---"
        case .html(let html): return html.trimmingCharacters(in: .newlines)
        case .code(let code, let language):
            var fence = "```"
            while code.contains(fence) { fence += "`" }
            return "\(fence)\(language ?? "")\n\(code)\n\(fence)"
        case .list(let start, let items):
            var tight = true
            let texts = items.enumerated().map { index, item in
                let marker = start.map { "\($0 + index). " } ?? "- "
                if item.count > 1, !item.dropFirst().allSatisfy({ if case .list = $0 { return true } else { return false } }) { tight = false }
                var text = ""
                for (position, inside) in item.enumerated() {
                    if position > 0 { if case .list = inside { text += "\n" } else { text += "\n\n" } }
                    text += self.block(inside)
                }
                return prefixed(text, first: marker, rest: String(repeating: " ", count: marker.count))
            }
            return texts.joined(separator: tight ? "\n" : "\n\n")
        case .table(let table):
            let columns = max(table.alignments.count, table.rows.map(\.count).max() ?? 0)
            guard columns > 0, let header = table.rows.first else { return "" }
            func row(_ cells: [[RichDocument.Inline]]) -> String {
                "| " + (0..<columns).map { column in
                    column < cells.count ? inline(cells[column], oneLine: true).replacingOccurrences(of: "|", with: "\\|") : ""
                }.joined(separator: " | ") + " |"
            }
            let line = "| " + (0..<columns).map { column in
                switch column < table.alignments.count ? table.alignments[column] : .left {
                case .left: return "---"
                case .center: return ":-:"
                case .right: return "--:"
                }
            }.joined(separator: " | ") + " |"
            // Header cells are bold by themselves.
            let isBold = header.joined().allSatisfy { $0.style.bold || $0.kind != .text }
            let title = isBold ? header.map { $0.map { var inline = $0; inline.style.bold = false; return inline } } : header
            return ([row(title), line] + table.rows.dropFirst().map(row)).joined(separator: "\n")
        }
    }

    private static func prefixed(_ text: String, first: String, rest: String) -> String {
        text.components(separatedBy: "\n").enumerated().map { index, line in
            let prefix = index == 0 ? first : rest
            return line.isEmpty ? prefix.trimmingCharacters(in: .whitespaces) : prefix + line
        }.joined(separator: "\n")
    }

    /// Text that would start a heading, list or quote if it began a line.
    private static func startEscaped(_ text: String) -> String {
        if let number = text.range(of: "^\\d{1,9}(?=[.)](\\s|$))", options: .regularExpression) {
            return text[number] + "\\" + text[number.upperBound...]
        }
        let isMark = text.range(of: "^(#{1,6}(\\s|$)|[-+](\\s|$)|-{3,}|={3,}|~{3,})", options: .regularExpression) != nil
        return isMark ? "\\" + text : text
    }

    static func inline(_ inlines: [RichDocument.Inline], oneLine: Bool = false) -> String {
        var result = ""
        for inline in inlines.tidied {
            switch inline.kind {
            case .lineBreak: result += oneLine ? "<br>" : "\\\n"
            case .html: result += inline.text
            case .image(let source): result += linked("![\(escaped(inline.text))](\(address(source)))", inline.style.link)
            case .text:
                // Marks must touch the words they apply to.
                let core = inline.text.trimmingCharacters(in: .whitespaces)
                guard !core.isEmpty else { result += inline.text; continue }
                let lead = String(inline.text.prefix { $0.isWhitespace })
                let trail = String(inline.text.reversed().prefix { $0.isWhitespace }.reversed())
                var text = inline.style.code ? codeSpan(core) : escaped(core)
                if inline.style.strikethrough { text = "~~\(text)~~" }
                if inline.style.italic { text = "*\(text)*" }
                if inline.style.bold { text = "**\(text)**" }
                result += "\(lead)\(linked(text, inline.style.link))\(trail)"
            }
        }
        return result
    }

    private static func linked(_ text: String, _ link: String?) -> String {
        link.map { "[\(text)](\(address($0)))" } ?? text
    }

    private static func address(_ url: String) -> String {
        url.contains(where: { " ()<>".contains($0) })
            ? "<" + url.replacingOccurrences(of: "<", with: "%3C").replacingOccurrences(of: ">", with: "%3E") + ">" : url
    }

    private static func codeSpan(_ code: String) -> String {
        let code = code.replacingOccurrences(of: "\n", with: " ")
        guard code.contains("`") else { return "`\(code)`" }
        var fence = "``"
        while code.contains(fence) { fence += "`" }
        return "\(fence) \(code) \(fence)"
    }

    private static func escaped(_ text: String) -> String {
        let characters = Array(text)
        var result = ""
        for (index, character) in characters.enumerated() {
            switch character {
            case "\\", "`", "*", "[", "]", "<", "~": result += "\\"
            case "_":
                // snake_case stays readable: inside a word it isn't a mark.
                let inWord = index > 0 && index + 1 < characters.count
                    && characters[index - 1].isLetterOrDigit && characters[index + 1].isLetterOrDigit
                if !inWord { result += "\\" }
            case "&" where text.dropFirst(index + 1).range(of: "^#?\\w+;", options: .regularExpression) != nil: result += "\\"
            default: break
            }
            result.append(character)
        }
        return result
    }
}

private extension Character {
    var isLetterOrDigit: Bool { isLetter || isNumber }
}

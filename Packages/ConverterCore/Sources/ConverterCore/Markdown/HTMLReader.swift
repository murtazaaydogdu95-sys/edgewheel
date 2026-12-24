import Foundation

/// HTML → `RichDocument`. Reads pages, and what `textutil` makes of RTF, old
/// Word and OpenDocument files, where headings and code only show in the
/// font: larger paragraphs become headings, typewriter ones code.
struct HTMLReader {
    typealias Block = RichDocument.Block
    typealias Inline = RichDocument.Inline

    static func read(_ html: String) throws -> RichDocument {
        // HTML 5's tags are unknown to the tidying parser, which drops them.
        var html = html
        for (pattern, tag) in [("section|article|main|header|footer|nav|aside|figure|figcaption|details|summary", "div"),
                               ("mark|time|picture", "span")] {
            html = html.replacingOccurrences(of: "(?i)<(/?)(?:\(pattern))\\b", with: "<$1\(tag)", options: .regularExpression)
        }
        let document = try XMLDocument(xmlString: html, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever, .nodePreserveWhitespace])
        guard let root = document.rootElement() else { return RichDocument() }
        let reader = HTMLReader(styles: html.contains("Cocoa HTML Writer") ? CocoaStyles(root) : nil)
        let body = root.elements(forName: "body").first ?? root
        return RichDocument(blocks: reader.blocks(body))
    }

    private let styles: CocoaStyles?

    private static let skipped: Set<String> = ["script", "style", "head", "template", "noscript", "iframe", "object", "svg", "title", "select", "button"]
    private static let containers: Set<String> = ["div", "body", "form", "center", "address", "fieldset", "dl", "dd", "dt", "tbody", "li", "html"]

    private func blocks(_ element: XMLElement) -> [Block] {
        var result: [Block] = []
        var line: [Inline] = []
        func flush() {
            let tidy = line.tidied
            if !tidy.isEmpty { result.append(.paragraph(tidy)) }
            line = []
        }
        for node in element.children ?? [] {
            guard let child = node as? XMLElement, let name = child.name?.lowercased() else {
                line += inlines(node, .init())
                continue
            }
            switch name {
            case _ where Self.skipped.contains(name): continue
            case "h1", "h2", "h3", "h4", "h5", "h6":
                flush()
                let text = inlines(child, .init()).tidied
                if !text.isEmpty { result.append(.heading(Int(name.dropFirst()) ?? 1, text)) }
            case "p":
                flush()
                add(paragraph(child), to: &result)
            case "hr": flush(); result.append(.rule)
            case "blockquote":
                flush()
                let inside = blocks(child)
                if !inside.isEmpty { result.append(.quote(inside)) }
            case "pre":
                flush()
                let language = (child.elements(forName: "code").first ?? child).attribute(forName: "class")?.stringValue
                    .flatMap { name in name.range(of: "language-[\\w+#-]+", options: .regularExpression).map { String(name[$0].dropFirst(9)) } }
                var code = child.stringValue ?? ""
                while code.hasSuffix("\n") { code.removeLast() }
                if code.hasPrefix("\n") { code.removeFirst() }
                result.append(.code(code, language: language))
            case "ul", "ol": flush(); result.append(list(child, isOrdered: name == "ol"))
            case "table": flush(); result += table(child)
            case _ where Self.containers.contains(name): flush(); result += blocks(child)
            default:
                // An inline element around blocks, as in <a><div>…</div></a>.
                if hasBlocks(child) { flush(); result += blocks(child) } else { line += inlines(child, .init()) }
            }
        }
        flush()
        return result
    }

    private func hasBlocks(_ element: XMLElement) -> Bool {
        (element.children ?? []).contains { node in
            guard let child = node as? XMLElement, let name = child.name?.lowercased() else { return false }
            return ["p", "div", "ul", "ol", "table", "pre", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6"].contains(name) || hasBlocks(child)
        }
    }

    private func paragraph(_ element: XMLElement) -> Block? {
        let text = inlines(element, .init())
        let plain = text.plainText
        // An empty line between lines of code.
        if let styles, plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, styles.isCode(element) { return .code("", language: nil) }
        if let styles, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if styles.isCode(element) { return .code(plain.replacingOccurrences(of: "\u{A0}", with: " "), language: nil) }
            if let level = styles.headingLevel(element), plain.count < 200 {
                // Its size says it's a heading, so it needn't be bold as well.
                return .heading(level, text.map { var inline = $0; inline.style.bold = false; return inline }.tidied)
            }
        }
        let tidy = text.tidied
        return tidy.isEmpty ? nil : .paragraph(tidy)
    }

    /// Lines of code come as separate paragraphs; they belong together.
    private func add(_ block: Block?, to result: inout [Block]) {
        guard let block else { return }
        if styles != nil, case .code(let line, _) = block, case .code(let before, let language)? = result.last {
            result[result.count - 1] = .code(before + "\n" + line, language: language)
        } else if block != .code("", language: nil) {
            result.append(block)
        }
    }

    private func list(_ element: XMLElement, isOrdered: Bool) -> Block {
        var items: [[Block]] = []
        for case let child as XMLElement in element.children ?? [] {
            switch child.name?.lowercased() {
            case "li":
                let inside = blocks(child)
                let isOnlyLists = !inside.isEmpty && inside.allSatisfy { if case .list = $0 { return true } else { return false } }
                // Tidying wraps a list directly in a list in an item of its own.
                if isOnlyLists, !items.isEmpty { items[items.count - 1] += inside } else { items.append(inside) }
            case "ul", "ol":
                // Not allowed, but common: a list directly in a list belongs to the item before.
                let nested = list(child, isOrdered: child.name?.lowercased() == "ol")
                if items.isEmpty { items.append([nested]) } else { items[items.count - 1].append(nested) }
            default: break
            }
        }
        let start = element.attribute(forName: "start")?.stringValue.flatMap { Int($0) } ?? 1
        return .list(start: isOrdered ? max(0, start) : nil, items: items)
    }

    private func table(_ element: XMLElement) -> [Block] {
        var rows: [XMLElement] = []
        func collect(_ element: XMLElement) {
            for case let child as XMLElement in element.children ?? [] {
                switch child.name?.lowercased() {
                case "tr": rows.append(child)
                case "thead", "tbody", "tfoot": collect(child)
                default: break
                }
            }
        }
        collect(element)
        let cells = rows.map { row in
            (row.children ?? []).compactMap { $0 as? XMLElement }.filter { ["td", "th"].contains($0.name?.lowercased() ?? "") }
        }.filter { !$0.isEmpty }
        // One column is a page laid out with a table, not a table.
        guard let columns = cells.map(\.count).max(), columns > 1 else { return cells.flatMap { $0.flatMap(blocks) } }
        let alignments = (0..<columns).map { column -> RichDocument.Table.Alignment in
            let cell = cells.last(where: { $0.count > column })?[column]
            let text = ((cell?.attribute(forName: "style")?.stringValue ?? "") + (cell?.attribute(forName: "align")?.stringValue ?? "")).lowercased()
            return text.contains("right") && !text.contains("-right") ? .right : text.contains("center") ? .center : .left
        }
        let content = cells.map { row in row.map { Self.flattened(blocks($0)) } }
        return [.table(.init(alignments: alignments, rows: content))]
    }

    /// A Markdown cell holds one line, so paragraphs in it are split by line breaks.
    static func flattened(_ blocks: [Block]) -> [Inline] {
        var result: [Inline] = []
        func add(_ line: [Inline]) {
            guard !line.isEmpty else { return }
            if !result.isEmpty { result.append(Inline(text: "\n", kind: .lineBreak)) }
            result += line
        }
        for block in blocks {
            switch block {
            case .heading(_, let text), .paragraph(let text): add(text)
            case .code(let code, _): code.components(separatedBy: "\n").forEach { add([Inline(text: $0, style: .init(code: true))]) }
            case .quote(let inside): add(flattened(inside))
            case .list(let start, let items):
                for (index, item) in items.enumerated() {
                    add([Inline(text: start.map { "\($0 + index). " } ?? "• ")] + flattened(item))
                }
            case .table(let table): table.rows.forEach { row in add(Array(row.joined(separator: [Inline(text: " ")]))) }
            case .rule, .html: break
            }
        }
        return result
    }

    private func inlines(_ node: XMLNode, _ style: Inline.Style) -> [Inline] {
        guard let element = node as? XMLElement else {
            guard node.kind == .text, let text = node.stringValue, !text.isEmpty else { return [] }
            return [Inline(text: text, style: style)]
        }
        let name = element.name?.lowercased() ?? ""
        if Self.skipped.contains(name) { return [] }
        var style = style
        switch name {
        case "br": return [Inline(text: "\n", kind: .lineBreak)]
        case "img":
            guard let source = element.attribute(forName: "src")?.stringValue, !source.hasPrefix("data:") else { return [] }
            return [Inline(text: element.attribute(forName: "alt")?.stringValue ?? "", kind: .image(source), style: style)]
        case "b", "strong": style.bold = true
        case "i", "em", "cite", "var": style.italic = true
        case "s", "del", "strike": style.strikethrough = true
        case "code", "kbd", "samp", "tt": style.code = true
        case "a":
            if let link = element.attribute(forName: "href")?.stringValue, !link.isEmpty, !link.lowercased().hasPrefix("javascript:") { style.link = link }
        default: break
        }
        if let styles {
            if styles.isStruckThrough(element) { style.strikethrough = true }
            if name == "span", styles.isCode(element) { style.code = true }
        }
        return (element.children ?? []).flatMap { inlines($0, style) }
    }
}

/// The fonts in the style sheet of `textutil`'s HTML.
private struct CocoaStyles {
    private var sizes: [String: Double] = [:]
    private var code: Set<String> = []
    private var struck: Set<String> = []
    private var headingSizes: [Double] = []

    init(_ root: XMLElement) {
        let sheet = root.elements(forName: "head").flatMap { $0.elements(forName: "style") }.compactMap(\.stringValue).joined(separator: "\n")
        for line in sheet.components(separatedBy: "\n") {
            guard let dot = line.firstIndex(of: "."), let brace = line.firstIndex(of: "{"), dot < brace else { continue }
            let name = line[line.index(after: dot)..<brace].trimmingCharacters(in: .whitespaces)
            let rules = line[brace...]
            if rules.contains("line-through") { struck.insert(name) }
            guard let font = rules.range(of: "font: [^;}]*", options: .regularExpression) else { continue }
            let text = rules[font]
            if let size = text.range(of: "[0-9.]+(?=px)", options: .regularExpression) { sizes[name] = Double(text[size]) }
            if text.range(of: "menlo|monaco|courier|consolas|mono", options: [.regularExpression, .caseInsensitive]) != nil { code.insert(name) }
        }
        // The size most of the text has is the body's.
        var lengths: [Double: Int] = [:]
        func count(_ element: XMLElement) {
            if ["p", "li"].contains(element.name ?? ""), let size = size(of: element) { lengths[size, default: 0] += element.stringValue?.count ?? 0 }
            for case let child as XMLElement in element.children ?? [] { count(child) }
        }
        count(root)
        guard let body = lengths.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key else { return }
        headingSizes = lengths.keys.filter { $0 >= body * 1.15 }.sorted(by: >)
    }

    private func name(_ element: XMLElement) -> String { element.attribute(forName: "class")?.stringValue ?? "" }

    /// A paragraph's own size, or that of the one span all its text is in.
    private func size(of element: XMLElement) -> Double? {
        onlySpan(element).flatMap { sizes[name($0)] } ?? sizes[name(element)]
    }

    private func onlySpan(_ element: XMLElement) -> XMLElement? {
        let children = (element.children ?? []).filter { !($0.stringValue ?? "").isEmpty }
        guard children.count == 1, let span = children[0] as? XMLElement, span.name == "span" else { return nil }
        return span
    }

    func headingLevel(_ element: XMLElement) -> Int? {
        size(of: element).flatMap { headingSizes.firstIndex(of: $0) }.map { min($0 + 1, 6) }
    }

    func isCode(_ element: XMLElement) -> Bool {
        if element.name == "p", let span = onlySpan(element), sizes[name(span)] != nil { return code.contains(name(span)) }
        return code.contains(name(element))
    }

    func isStruckThrough(_ element: XMLElement) -> Bool { struck.contains(name(element)) }
}

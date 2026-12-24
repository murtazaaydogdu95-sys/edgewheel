import Foundation

/// Word (.docx) → `RichDocument`, from the file itself: `textutil` drops
/// its headings, links, lists and tables.
struct WordReader {
    typealias Block = RichDocument.Block
    typealias Inline = RichDocument.Inline

    static func read(_ url: URL) throws -> RichDocument {
        let zip = try ZipReader(url: url)
        // The main part is nearly always word/document.xml; its folder can differ.
        let root = try xml(zip, "_rels/.rels")
        let main = root?.children(named: "Relationship").first { $0.value("Type")?.hasSuffix("/officeDocument") == true }?.value("Target")
            .map { $0.hasPrefix("/") ? String($0.dropFirst()) : $0 } ?? "word/document.xml"
        let folder = (main as NSString).deletingLastPathComponent, name = (main as NSString).lastPathComponent
        guard let body = try xml(zip, main)?.child("body") else { throw ConversionError.unreadableInput(url) }
        var reader = WordReader()
        for relation in try xml(zip, "\(folder)/_rels/\(name).rels")?.children(named: "Relationship") ?? [] {
            if relation.value("TargetMode") == "External", let id = relation.value("Id") { reader.links[id] = relation.value("Target") }
        }
        if let styles = try xml(zip, "\(folder)/styles.xml") { reader.readStyles(styles) }
        if let numbering = try xml(zip, "\(folder)/numbering.xml") { reader.readNumbering(numbering) }
        var blocks = reader.blocks(body)
        // Footnotes go at the end, where their numbers point.
        for note in try xml(zip, "\(folder)/footnotes.xml")?.children(named: "footnote") ?? [] {
            guard let id = note.value("id"), note.value("type") == nil else { continue }
            blocks.append(.paragraph([Inline(text: "[^\(id)]: ", kind: .html)] + HTMLReader.flattened(reader.blocks(note))))
        }
        return RichDocument(blocks: blocks)
    }

    private static let spaceMark = "\u{E000}"

    private static func xml(_ zip: ZipReader, _ name: String) throws -> XMLElement? {
        guard let data = try zip.contents(name) else { return nil }
        // The parser drops text that is only spaces, even when asked to keep
        // it, and "one" + " " + "two" would run together: mark such text.
        let text = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "(<(?:\\w+:)?t(?: [^>]*)?>)(\\s+</)", with: "$1\(spaceMark)$2", options: .regularExpression)
        return try XMLDocument(data: Data(text.utf8), options: [.nodePreserveWhitespace, .nodeLoadExternalEntitiesNever]).rootElement()
    }

    private struct Style {
        var parent: String?
        var level: Int?
        var isCode = false, isQuote = false
        var list: (id: String, level: Int)?
    }

    private var links: [String: String] = [:]
    private var styles: [String: Style] = [:]
    /// Numbering id → for each level, whether it's numbered and its start.
    private var numbering: [String: [Int: (isOrdered: Bool, start: Int)]] = [:]

    private mutating func readStyles(_ root: XMLElement) {
        for element in root.children(named: "style") {
            guard let id = element.value("styleId") else { continue }
            let name = (element.child("name")?.value("val") ?? id).lowercased()
            var style = Style(parent: element.child("basedOn")?.value("val"))
            let properties = element.child("pPr")
            if name == "title" { style.level = 1 }
            else if name.hasPrefix("heading "), let level = Int(name.dropFirst(8)) { style.level = level }
            else if let outline = properties?.child("outlineLvl")?.value("val").flatMap({ Int($0) }), outline < 9 { style.level = outline + 1 }
            style.isCode = ["code", "code text", "source code", "html preformatted", "html code", "verbatim char", "plain text", "macro text"].contains(name)
                || element.child("rPr").map(Self.isMono) == true
            style.isQuote = ["quote", "intense quote", "block text"].contains(name)
            style.list = Self.list(properties)
            styles[id] = style
        }
    }

    private mutating func readNumbering(_ root: XMLElement) {
        var kinds: [String: [Int: (Bool, Int)]] = [:]
        func level(_ element: XMLElement) -> (Bool, Int) {
            (!["bullet", "none"].contains(element.child("numFmt")?.value("val") ?? "decimal"), element.child("start")?.value("val").flatMap { Int($0) } ?? 1)
        }
        for element in root.children(named: "abstractNum") {
            guard let id = element.value("abstractNumId") else { continue }
            for one in element.children(named: "lvl") { kinds[id, default: [:]][Int(one.value("ilvl") ?? "") ?? 0] = level(one) }
        }
        for element in root.children(named: "num") {
            guard let id = element.value("numId"), let kind = element.child("abstractNumId")?.value("val") else { continue }
            var levels = kinds[kind] ?? [:]
            for change in element.children(named: "lvlOverride") {
                let index = Int(change.value("ilvl") ?? "") ?? 0
                if let new = change.child("lvl") { levels[index] = level(new) }
                if let start = change.child("startOverride")?.value("val").flatMap({ Int($0) }) { levels[index] = (levels[index]?.0 ?? true, start) }
            }
            numbering[id] = levels.mapValues { (isOrdered: $0.0, start: $0.1) }
        }
    }

    private static func isMono(_ properties: XMLElement) -> Bool {
        let font = properties.child("rFonts")?.value("ascii") ?? ""
        return font.range(of: "courier|consolas|menlo|monaco|mono", options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func isIndented(_ properties: XMLElement?) -> Bool {
        let indent = properties?.child("ind")
        return (indent?.value("left") ?? indent?.value("start")).flatMap { Int($0) } ?? 0 > 0
    }

    private static func list(_ properties: XMLElement?) -> (id: String, level: Int)? {
        guard let list = properties?.child("numPr"), let id = list.child("numId")?.value("val") else { return nil }
        return (id, list.child("ilvl")?.value("val").flatMap { Int($0) } ?? 0)
    }

    /// The first answer from the style or the ones it builds on.
    private func inherited<T>(_ id: String?, _ find: (Style) -> T?) -> T? {
        var id = id, left = 12
        while let name = id, let style = styles[name], left > 0 {
            if let found = find(style) { return found }
            id = style.parent
            left -= 1
        }
        return nil
    }

    // MARK: - Blocks

    private func blocks(_ container: XMLElement) -> [Block] {
        var result: [Block] = []
        /// Open lists, outermost first.
        var open: [(id: String, level: Int, start: Int?, items: [[Block]])] = []

        /// The next number per list, for one that goes on after other text.
        var next: [String: Int] = [:]

        func closeLists(downTo count: Int) {
            while open.count > count {
                let list = open.removeLast()
                if list.level == 0, let start = list.start { next[list.id] = start + list.items.count }
                let block = Block.list(start: list.start, items: list.items)
                if open.isEmpty { result.append(block) } else { open[open.count - 1].items[open[open.count - 1].items.count - 1].append(block) }
            }
        }

        func visit(_ element: XMLElement) {
            switch element.localName {
            case "p":
                let properties = element.child("pPr"), style = properties?.child("pStyle")?.value("val")
                let text = inlines(element, .init(), in: style)
                let isBlank = text.tidied.isEmpty
                let level = properties?.child("outlineLvl")?.value("val").flatMap { Int($0) }.flatMap { $0 < 9 ? $0 + 1 : nil } ?? inherited(style, \.level)
                if let level, !isBlank {
                    closeLists(downTo: 0)
                    // The style makes it bold already.
                    result.append(.heading(min(max(level, 1), 6), text.map { var inline = $0; inline.style.bold = false; return inline }.tidied))
                } else if let list = Self.list(properties) ?? inherited(style, \.list), list.id != "0", let levels = numbering[list.id] {
                    while let last = open.last, last.level > list.level { closeLists(downTo: open.count - 1) }
                    if let last = open.last, last.level == list.level, last.id != list.id { closeLists(downTo: open.count - 1) }
                    if open.last?.level != list.level {
                        let kind = levels[list.level] ?? (isOrdered: false, start: 1)
                        open.append((list.id, list.level, kind.isOrdered ? (list.level == 0 ? next[list.id] : nil) ?? kind.start : nil, []))
                    }
                    open[open.count - 1].items.append(isBlank ? [] : [.paragraph(text.tidied)])
                } else if isBlank {
                    let hasLine = properties?.child("pBdr")?.child("bottom") != nil
                    if hasLine { closeLists(downTo: 0); result.append(.rule) }
                } else if !open.isEmpty, inherited(style, { $0.isQuote ? true : nil }) != true, Self.isIndented(properties) {
                    // Another paragraph of the list item above.
                    open[open.count - 1].items[open[open.count - 1].items.count - 1].append(.paragraph(text.tidied))
                } else {
                    closeLists(downTo: 0)
                    let isCode = inherited(style) { $0.isCode ? true : nil } == true || text.allSatisfy { $0.kind == .lineBreak || $0.style.code }
                    if isCode {
                        let code = text.plainText
                        if case .code(let before, _)? = result.last { result[result.count - 1] = .code(before + "\n" + code, language: nil) }
                        else { result.append(.code(code, language: nil)) }
                    } else if inherited(style, { $0.isQuote ? true : nil }) == true {
                        if case .quote(let before)? = result.last { result[result.count - 1] = .quote(before + [.paragraph(text.tidied)]) }
                        else { result.append(.quote([.paragraph(text.tidied)])) }
                    } else {
                        result.append(.paragraph(text.tidied))
                    }
                }
            case "tbl":
                closeLists(downTo: 0)
                var alignments: [RichDocument.Table.Alignment] = []
                let rows = element.descendants(named: "tr", notInside: "tbl").map { row in
                    row.descendants(named: "tc", notInside: "tbl").flatMap { cell -> [[Inline]] in
                        let properties = cell.child("tcPr")
                        let isContinuation = properties?.child("vMerge").map { $0.value("val") != "restart" } ?? false
                        let span = properties?.child("gridSpan")?.value("val").flatMap { Int($0) } ?? 1
                        return [isContinuation ? [] : HTMLReader.flattened(blocks(cell))] + Array(repeating: [], count: min(max(span, 1), 64) - 1)
                    }
                }.filter { !$0.isEmpty }
                guard let columns = rows.map(\.count).max(), let last = element.descendants(named: "tr", notInside: "tbl").last else { return }
                for cell in last.descendants(named: "tc", notInside: "tbl") {
                    switch cell.child("p")?.child("pPr")?.child("jc")?.value("val") {
                    case "right", "end": alignments.append(.right)
                    case "center": alignments.append(.center)
                    default: alignments.append(.left)
                    }
                }
                if columns == 1 { result += element.descendants(named: "tc", notInside: "tbl").flatMap(blocks) }
                else { result.append(.table(.init(alignments: Array(alignments.prefix(columns)), rows: rows))) }
            case "sdt": element.child("sdtContent")?.elements.forEach(visit)
            case "ins", "moveTo", "customXml", "smartTag": element.elements.forEach(visit)
            default: break
            }
        }
        container.elements.forEach(visit)
        closeLists(downTo: 0)
        return result
    }

    // MARK: - Text

    private func inlines(_ element: XMLElement, _ style: Inline.Style, in paragraphStyle: String?) -> [Inline] {
        element.elements.flatMap { child -> [Inline] in
            switch child.localName {
            case "r": return run(child, style)
            case "hyperlink":
                var style = style
                if let id = child.value("id"), let link = links[id] { style.link = link + (child.value("anchor").map { "#\($0)" } ?? "") }
                return inlines(child, style, in: paragraphStyle)
            case "ins", "moveTo", "smartTag", "fldSimple", "customXml", "dir", "bdo": return inlines(child, style, in: paragraphStyle)
            case "sdt": return child.child("sdtContent").map { inlines($0, style, in: paragraphStyle) } ?? []
            default: return [] // properties, deleted text, bookmarks
            }
        }
    }

    private func run(_ element: XMLElement, _ style: Inline.Style) -> [Inline] {
        var style = style
        if let properties = element.child("rPr") {
            func isOn(_ name: String) -> Bool {
                properties.child(name).map { !["0", "false", "off", "none"].contains($0.value("val") ?? "1") } ?? false
            }
            if isOn("vanish") { return [] }
            style.bold = isOn("b")
            style.italic = isOn("i")
            style.strikethrough = isOn("strike") || isOn("dstrike")
            style.code = Self.isMono(properties) || inherited(properties.child("rStyle")?.value("val")) { $0.isCode ? true : nil } == true
        }
        return element.elements.compactMap { child in
            switch child.localName {
            case "t": return Inline(text: (child.stringValue ?? "").replacingOccurrences(of: Self.spaceMark, with: ""), style: style)
            case "tab": return Inline(text: style.code ? "\t" : " ", style: style)
            case "noBreakHyphen": return Inline(text: "-", style: style)
            case "br", "cr": return child.value("type") == "page" ? nil : Inline(text: "\n", kind: .lineBreak)
            case "footnoteReference": return child.value("id").map { Inline(text: "[^\($0)]", kind: .html) }
            default: return nil
            }
        }
    }
}

extension XMLElement {
    var elements: [XMLElement] { (children ?? []).compactMap { $0 as? XMLElement } }

    func children(named name: String) -> [XMLElement] { elements.filter { $0.localName == name } }

    func child(_ name: String) -> XMLElement? { elements.first { $0.localName == name } }

    /// An attribute by its name without a prefix.
    func value(_ name: String) -> String? { attributes?.first { $0.localName == name }?.stringValue }

    /// Elements anywhere below, but not inside another `boundary`.
    func descendants(named name: String, notInside boundary: String) -> [XMLElement] {
        elements.flatMap { element -> [XMLElement] in
            if element.localName == name { return [element] }
            return element.localName == boundary ? [] : element.descendants(named: name, notInside: boundary)
        }
    }
}

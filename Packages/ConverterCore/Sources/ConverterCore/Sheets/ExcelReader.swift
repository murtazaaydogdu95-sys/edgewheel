import Foundation

/// Reads the values in an Excel workbook (.xlsx): what formulas last came
/// to, without fonts, colours or charts.
struct ExcelReader {
    private struct Part { let name: String; let path: String }

    private let zip: ZipReader
    private var parts: [Part] = []
    private var from1904 = false

    init(url: URL) throws {
        zip = try ZipReader(url: url)
        guard let workbook = try zip.contents("xl/workbook.xml"), let relations = try zip.contents("xl/_rels/workbook.xml.rels") else {
            throw ConversionError.unreadableInput(url)
        }
        var paths: [String: String] = [:]
        try SAX.parse(relations, url) { name, attributes in
            // Sheets that are only a chart have another type.
            guard name == "Relationship", let id = attributes["Id"], let target = attributes["Target"],
                  attributes["Type"]?.hasSuffix("/worksheet") == true else { return }
            paths[id] = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
        }
        var found: [(part: Part, isHidden: Bool)] = [], is1904 = false
        try SAX.parse(workbook, url) { name, attributes in
            if name == "workbookPr" { is1904 = ["1", "true"].contains(attributes["date1904"] ?? "") }
            guard name == "sheet", let id = attributes.first(where: { $0.key.hasSuffix(":id") })?.value, let path = paths[id] else { return }
            found.append((Part(name: attributes["name"] ?? "Sheet", path: path), attributes["state"].map { $0 != "visible" } ?? false))
        }
        from1904 = is1904
        let visible = found.filter { !$0.isHidden }
        parts = (visible.isEmpty ? found : visible).map(\.part)
    }

    /// The sheets you see in Excel; hidden ones are left out.
    var sheetNames: [String] { parts.map(\.name) }

    func read(progress: ProgressHandler) throws -> Workbook {
        let strings = Strings()
        if let data = try zip.contents("xl/sharedStrings.xml") { try SAX.run(data, strings, zip.url) }
        let styles = Styles()
        if let data = try zip.contents("xl/styles.xml") { try SAX.run(data, styles, zip.url) }
        var sheets: [Workbook.Sheet] = []
        for (index, part) in parts.enumerated() {
            try Task.checkCancellation()
            guard let data = try zip.contents(part.path) else { throw ConversionError.unreadableInput(zip.url) }
            let sheet = SheetParser(strings: strings.values, styles: styles.cells, from1904: from1904)
            try SAX.run(data, sheet, zip.url)
            sheets.append(.init(name: part.name, rows: sheet.rows))
            progress(Double(index + 1) / Double(parts.count) * 0.5)
        }
        return Workbook(sheets: sheets)
    }

    // MARK: - Parsing

    private enum SAX {
        final class Elements: NSObject, XMLParserDelegate {
            let handle: (String, [String: String]) -> Void
            init(_ handle: @escaping (String, [String: String]) -> Void) { self.handle = handle }
            func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                        attributes: [String: String]) { handle(local(name), attributes) }
        }

        static func parse(_ data: Data, _ url: URL, _ handle: @escaping (String, [String: String]) -> Void) throws {
            try run(data, Elements(handle), url)
        }

        static func run(_ data: Data, _ delegate: XMLParserDelegate, _ url: URL) throws {
            let parser = XMLParser(data: data)
            parser.shouldResolveExternalEntities = false
            parser.delegate = delegate
            guard parser.parse() else {
                try Task.checkCancellation()
                throw ConversionError.unreadableInput(url)
            }
        }
    }

    private static func local(_ name: String) -> String {
        name.firstIndex(of: ":").map { String(name[name.index(after: $0)...]) } ?? name
    }

    /// Text that several cells share.
    private final class Strings: NSObject, XMLParserDelegate {
        var values: [String] = []
        private var text = "", isText = false, phonetic = 0

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            switch local(name) {
            case "si": text = ""
            case "rPh": phonetic += 1 // how Japanese is pronounced
            case "t": isText = phonetic == 0
            default: break
            }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { if isText { text += string } }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            switch local(name) {
            case "si": values.append(unescaped(text))
            case "rPh": phonetic -= 1
            case "t": isText = false
            default: break
            }
        }
    }

    /// Which cell styles show a date or time.
    private final class Styles: NSObject, XMLParserDelegate {
        var cells: [ExcelDate.Style?] = []
        private var codes: [Int: String] = [:], isCells = false

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            switch local(name) {
            case "numFmt": if let id = attributes["numFmtId"].flatMap({ Int($0) }) { codes[id] = attributes["formatCode"] }
            case "cellXfs": isCells = true
            case "xf" where isCells:
                let id = attributes["numFmtId"].flatMap { Int($0) } ?? 0
                cells.append(ExcelDate.style(format: id, code: codes[id]))
            default: break
            }
        }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if local(name) == "cellXfs" { isCells = false }
        }
    }

    private final class SheetParser: NSObject, XMLParserDelegate {
        var rows: [[Workbook.Cell]] = []
        private let strings: [String], styles: [ExcelDate.Style?], from1904: Bool
        private var row = -1, column = -1, type = "n", style = 0
        private var value = "", formula = "", hasValue = false
        private enum Field { case value, formula, none }
        private var field = Field.none, phonetic = 0

        init(strings: [String], styles: [ExcelDate.Style?], from1904: Bool) {
            self.strings = strings
            self.styles = styles
            self.from1904 = from1904
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            switch local(name) {
            case "row":
                row = attributes["r"].flatMap { Int($0) }.map { $0 - 1 } ?? row + 1
                column = -1
                if row % 1000 == 0, Task.isCancelled { parser.abortParsing() }
            case "c":
                column = attributes["r"].flatMap(Self.column) ?? column + 1
                type = attributes["t"] ?? "n"
                style = attributes["s"].flatMap { Int($0) } ?? 0
                value = ""; formula = ""; hasValue = false
            case "v": field = .value; hasValue = true
            case "f": field = .formula
            case "rPh": phonetic += 1
            case "t" where phonetic == 0: field = .value; hasValue = true
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            switch field {
            case .value: value += string
            case .formula: formula += string
            case .none: break
            }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            switch local(name) {
            case "v", "f", "t": field = .none
            case "rPh": phonetic -= 1
            case "c": store()
            default: break
            }
        }

        /// "AB12" → 27.
        private static func column(_ reference: String) -> Int? {
            var number = 0
            for byte in reference.utf8 {
                guard (65...90).contains(byte) else { break }
                number = number * 26 + Int(byte) - 64
                if number > Workbook.maximumColumns { return nil }
            }
            return number > 0 ? number - 1 : nil
        }

        private func store() {
            let cell = self.cell
            guard !cell.text.isEmpty, row >= 0, row < Workbook.maximumRows, column >= 0, column < Workbook.maximumColumns else { return }
            while rows.count <= row { rows.append([]) }
            while rows[row].count <= column { rows[row].append(.empty) }
            rows[row][column] = cell
        }

        private var cell: Workbook.Cell {
            // Saved by a program that didn't work the formula out.
            guard hasValue else { return .init(text: formula.isEmpty ? "" : "=" + formula) }
            switch type {
            case "s": return .init(text: Int(value).flatMap { strings.indices.contains($0) ? strings[$0] : nil } ?? "")
            case "b": return .init(text: value == "1" ? "TRUE" : "FALSE")
            case "str", "inlineStr": return .init(text: ExcelReader.unescaped(value))
            case "e": return .init(text: value)
            case "d": return .init(text: value)
            default:
                guard let number = Double(value), number.isFinite else { return .init(text: value) }
                if styles.indices.contains(style), let kind = styles[style], let text = ExcelDate.text(number, kind, from1904: from1904) {
                    return .init(text: text, kind: .date(number))
                }
                return .init(text: ExcelReader.plain(number), kind: .number(number, decimals: 0))
            }
        }
    }

    /// Excel writes characters XML can't hold as `_x000D_`.
    static func unescaped(_ text: String) -> String {
        guard text.contains("_x") else { return text }
        var result = "", rest = Substring(text)
        while let match = rest.range(of: "_x[0-9A-Fa-f]{4}_", options: .regularExpression) {
            result += rest[..<match.lowerBound]
            if let code = UInt32(rest[match].dropFirst(2).prefix(4), radix: 16), let scalar = Unicode.Scalar(code) {
                result.unicodeScalars.append(scalar)
            } else { result += rest[match] }
            rest = rest[match.upperBound...]
        }
        return (result + rest).replacingOccurrences(of: "\r\n", with: "\n")
    }

    /// The 15 digits Excel shows, without an exponent: 0.1 + 0.2 is 0.3.
    static func plain(_ number: Double) -> String {
        let short = String(format: "%.15g", locale: nil, number)
        guard short.contains("e"), let decimal = Decimal(string: short, locale: Locale(identifier: "en_US_POSIX")) else { return short }
        return NSDecimalNumber(decimal: decimal).description(withLocale: Locale(identifier: "en_US_POSIX"))
    }
}

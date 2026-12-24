import Foundation

/// Writes a plain Excel workbook (.xlsx): values with number and date
/// formats, and columns wide enough to read.
enum ExcelWriter {
    static func write(_ workbook: Workbook, to url: URL, progress: ProgressHandler) throws {
        let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let packaging = "http://schemas.openxmlformats.org/package/2006"
        let types = "application/vnd.openxmlformats-officedocument.spreadsheetml"
        let sheets = Array(workbook.sheets.enumerated())

        var zip = ZipWriter()
        try zip.add("[Content_Types].xml", """
            <Types xmlns="\(packaging)/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/>\
            <Override PartName="/xl/workbook.xml" ContentType="\(types).sheet.main+xml"/><Override PartName="/xl/styles.xml" ContentType="\(types).styles+xml"/>\
            \(sheets.map { "<Override PartName=\"/xl/worksheets/sheet\($0.offset + 1).xml\" ContentType=\"\(types).worksheet+xml\"/>" }.joined())</Types>
            """)
        try zip.add("_rels/.rels", """
            <Relationships xmlns="\(packaging)/relationships"><Relationship Id="rId1" Type="\(office)/officeDocument" Target="xl/workbook.xml"/></Relationships>
            """)
        let names = sheetNames(workbook.sheets.map(\.name))
        try zip.add("xl/workbook.xml", """
            <workbook xmlns="\(main)" xmlns:r="\(office)"><sheets>\
            \(sheets.map { "<sheet name=\"\(names[$0.offset].xmlEscaped)\" sheetId=\"\($0.offset + 1)\" r:id=\"rId\($0.offset + 1)\"/>" }.joined())</sheets></workbook>
            """)
        try zip.add("xl/_rels/workbook.xml.rels", """
            <Relationships xmlns="\(packaging)/relationships">\
            \(sheets.map { "<Relationship Id=\"rId\($0.offset + 1)\" Type=\"\(office)/worksheet\" Target=\"worksheets/sheet\($0.offset + 1).xml\"/>" }.joined())\
            <Relationship Id="rId\(sheets.count + 1)" Type="\(office)/styles" Target="styles.xml"/></Relationships>
            """)

        // Cell styles: 0 general, 1 a date, 2 text, then one per number of decimals.
        let decimals = Set(workbook.sheets.flatMap { $0.rows.flatMap { $0.compactMap { cell -> Int? in
            if case .number(_, let decimals) = cell.kind, decimals > 0 { return decimals } else { return nil }
        } } }).sorted()
        let formats = decimals.enumerated().map { "<numFmt numFmtId=\"\($0.offset + 171)\" formatCode=\"0.\(String(repeating: "0", count: $0.element))\"/>" }
        let style = { (id: Int) in "<xf numFmtId=\"\(id)\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\" applyNumberFormat=\"1\"/>" }
        try zip.add("xl/styles.xml", """
            <styleSheet xmlns="\(main)"><numFmts count="\(formats.count + 1)"><numFmt numFmtId="170" formatCode="yyyy\\-mm\\-dd"/>\(formats.joined())</numFmts>\
            <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>\
            <fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills>\
            <borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>\
            <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>\
            <cellXfs count="\(decimals.count + 3)"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>\(style(170))\(style(49))\(decimals.indices.map { style($0 + 171) }.joined())</cellXfs>\
            <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>
            """)
        let styleOf = Dictionary(uniqueKeysWithValues: decimals.enumerated().map { ($0.element, $0.offset + 3) })
        for (index, sheet) in sheets {
            try zip.add("xl/worksheets/sheet\(index + 1).xml", try xml(sheet, main, styleOf: styleOf, progress: progress))
        }
        try zip.finished().write(to: url)
    }

    private static func xml(_ sheet: Workbook.Sheet, _ namespace: String, styleOf: [Int: Int], progress: ProgressHandler) throws -> String {
        let columns = sheet.columnCount
        guard sheet.rows.count <= Workbook.maximumRows, columns <= Workbook.maximumColumns else {
            throw ConversionError.unsupported("Excel holds at most \(Workbook.maximumRows) rows and \(Workbook.maximumColumns) columns; "
                                              + "this has \(sheet.rows.count) rows and \(columns) columns.")
        }
        var widths = [Int](repeating: 0, count: columns)
        let letters = (0..<columns).map(columnName)
        var rows = ""
        for (number, row) in sheet.rows.enumerated() {
            if number % 1000 == 0 {
                try Task.checkCancellation()
                progress(0.5 + Double(number) / Double(max(1, sheet.rows.count)) * 0.4)
            }
            guard !row.isEmpty else { continue }
            rows += "<row r=\"\(number + 1)\">"
            for (column, cell) in row.enumerated() where !cell.text.isEmpty {
                let start = "<c r=\"\(letters[column])\(number + 1)\""
                widths[column] = max(widths[column], min(cell.text.count, 60))
                switch cell.kind {
                case .number(let value, let decimals):
                    rows += start + (styleOf[decimals].map { " s=\"\($0)\"" } ?? "") + "><v>\(value)</v></c>"
                case .date(let day): rows += start + " s=\"1\"><v>\(day)</v></c>"
                case .text:
                    guard cell.text.utf16.count <= Workbook.maximumCellLength else {
                        throw ConversionError.unsupported("Cell \(letters[column])\(number + 1) has more text than fits in an Excel cell "
                                                          + "(\(Workbook.maximumCellLength) characters).")
                    }
                    // Marked as text when it looks like a number, so Excel
                    // keeps a leading zero when the cell is edited.
                    let isDigits = cell.text.utf8.first.map { (48...57).contains($0) || $0 == 0x2B || $0 == 0x2D } ?? false
                    rows += start + (isDigits ? " s=\"2\"" : "") + " t=\"inlineStr\"><is><t xml:space=\"preserve\">\(cell.text.xmlEscaped)</t></is></c>"
                }
            }
            rows += "</row>"
        }
        let sizes = widths.enumerated().map { "<col min=\"\($0.offset + 1)\" max=\"\($0.offset + 1)\" width=\"\(max(9, $0.element + 2))\" customWidth=\"1\"/>" }
        return "<worksheet xmlns=\"\(namespace)\">" + (sizes.isEmpty ? "" : "<cols>\(sizes.joined())</cols>") + "<sheetData>\(rows)</sheetData></worksheet>"
    }

    /// 0 → A, 27 → AB.
    static func columnName(_ index: Int) -> String {
        var name = "", number = index + 1
        while number > 0 {
            name = String(UnicodeScalar(UInt8(65 + (number - 1) % 26))) + name
            number = (number - 1) / 26
        }
        return name
    }

    /// Names Excel accepts: at most 31 characters, none of []:*?/\, no two the same.
    static func sheetNames(_ names: [String]) -> [String] {
        var used = Set<String>()
        return names.map { name in
            var clean = String(name.map { "[]:*?/\\".contains($0) ? "-" : $0 }).trimmingCharacters(in: CharacterSet(charactersIn: "' "))
            while clean.utf16.count > 31 { clean.removeLast() }
            if clean.isEmpty { clean = "Sheet" }
            var unique = clean, number = 2
            while !used.insert(unique.lowercased()).inserted {
                unique = String(clean.prefix(26)) + " \(number)"
                number += 1
            }
            return unique
        }
    }
}

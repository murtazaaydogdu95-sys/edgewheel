import CoreGraphics
import CoreText
import Foundation

/// Draws sheets as tables on pages: upright, or sideways when they're wide.
/// Columns that still don't fit continue on pages of their own.
struct TablePDF {
    private static let margin: CGFloat = 36, padding: CGFloat = 4, maximumColumn: CGFloat = 220
    private static let fontSize: CGFloat = 9, smallestFont: CGFloat = 6

    private let context: CGContext
    private let paper: CGSize

    static func write(_ workbook: Workbook, to url: URL, paper: CGSize, creator: String, progress: ProgressHandler) throws {
        guard let context = CGContext(url as CFURL, mediaBox: nil, [kCGPDFContextCreator: creator] as CFDictionary) else {
            throw ConversionError.encoderFailed("couldn't create the PDF")
        }
        let writer = TablePDF(context: context, paper: paper)
        let sheets = workbook.sheets.filter { $0.columnCount > 0 }
        for (index, sheet) in sheets.enumerated() {
            try writer.draw(sheet, title: sheets.count > 1 ? sheet.name : nil) { part in
                progress(0.5 + (Double(index) + part) / Double(sheets.count) * 0.45)
            }
        }
        context.closePDF()
    }

    private func draw(_ sheet: Workbook.Sheet, title: String?, progress: ProgressHandler) throws {
        // A first row of only text above other rows is a header.
        let first = sheet.rows.first { !$0.isEmpty } ?? []
        let hasHeader = sheet.rows.count > 1 && sheet.rows.first == first && first.allSatisfy { $0.kind == .text && !$0.text.isEmpty }

        var font = CTFontCreateWithName("Helvetica" as CFString, Self.fontSize, nil)
        var natural = [CGFloat](repeating: 16, count: sheet.columnCount)
        for (number, row) in sheet.rows.enumerated() {
            if number % 500 == 0 { try Task.checkCancellation() }
            for (column, cell) in row.enumerated() where !cell.text.isEmpty && natural[column] < Self.maximumColumn {
                let isBold = number == 0 && hasHeader
                for line in cell.text.split(separator: "\n") {
                    let width = CTLineGetTypographicBounds(self.line(String(line.prefix(200)), font, isBold: isBold), nil, nil, nil)
                    natural[column] = min(Self.maximumColumn, max(natural[column], CGFloat(width) + 2 * Self.padding + 1))
                }
            }
        }
        var page = paper
        let total = natural.reduce(0, +)
        if total > page.width - 2 * Self.margin { page = CGSize(width: paper.height, height: paper.width) }
        let width = page.width - 2 * Self.margin
        let scale = min(1, max(Self.smallestFont / Self.fontSize, width / total))
        if scale < 1 {
            font = CTFontCreateWithName("Helvetica" as CFString, Self.fontSize * scale, nil)
            // A hair wider than scaled, so rounding doesn't wrap a word.
            natural = natural.map { min($0 * scale + 0.3, width) }
            let sum = natural.reduce(0, +)
            if sum <= width * 1.05 { natural = natural.map { $0 * min(1, width / sum) } }
        }
        var groups: [Range<Int>] = [], start = 0, used: CGFloat = 0
        for (column, size) in natural.enumerated() {
            if used + size > width + 0.5, column > start { groups.append(start..<column); start = column; used = 0 }
            used += size
        }
        groups.append(start..<natural.count)
        let groupCount = groups.count
        for (index, group) in groups.enumerated() {
            try draw(sheet, columns: group, widths: natural, font: font, page: page, hasHeader: hasHeader, title: title) { part in
                progress((Double(index) + part) / Double(groupCount))
            }
        }
    }

    private func draw(_ sheet: Workbook.Sheet, columns: Range<Int>, widths: [CGFloat], font: CTFont, page: CGSize,
                      hasHeader: Bool, title: String?, progress: ProgressHandler) throws {
        let lineHeight = (CTFontGetSize(font) * 1.25).rounded(.up)
        let descent = CTFontGetDescent(font)
        let bottom = Self.margin
        var y: CGFloat = 0
        var isOpen = false

        func lines(_ row: [Workbook.Cell], isBold: Bool) -> [[CTLine]] {
            columns.map { column in
                column < row.count ? wrapped(row[column].text, font, isBold: isBold, width: widths[column] - 2 * Self.padding) : []
            }
        }
        /// Draws lines `part` of a row, as one box per cell.
        func box(_ row: [Workbook.Cell], _ cells: [[CTLine]], _ part: Range<Int>, isHeader: Bool) {
            let height = CGFloat(part.count) * lineHeight + Self.padding
            var x = Self.margin
            for (index, column) in columns.enumerated() {
                let rect = CGRect(x: x, y: y - height, width: widths[column], height: height)
                if isHeader { context.setFillColor(gray: 0.92, alpha: 1); context.fill(rect) }
                context.setStrokeColor(gray: 0.7, alpha: 1)
                context.setLineWidth(0.5)
                context.stroke(rect)
                context.setFillColor(gray: 0, alpha: 1)
                let isNumber = if column < row.count, case .number = row[column].kind { true } else { false }
                for (place, number) in part.enumerated() where number < cells[index].count {
                    let line = cells[index][number]
                    let space = widths[column] - 2 * Self.padding - CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                    context.textPosition = CGPoint(x: x + Self.padding + (isNumber ? max(0, space) : 0),
                                                   y: y - Self.padding / 2 - CGFloat(place + 1) * lineHeight + descent)
                    CTLineDraw(line, context)
                }
                x += widths[column]
            }
            y -= height
        }
        let header = hasHeader ? lines(sheet.rows[0], isBold: true) : []
        let headerLines = max(1, header.map(\.count).max() ?? 1)
        // A header taller than a third of the page isn't worth repeating.
        let repeats = hasHeader && CGFloat(headerLines) * lineHeight < page.height / 3

        func newPage(isFirst: Bool) {
            if isOpen { context.endPage() }
            var media = CGRect(origin: .zero, size: page)
            context.beginPage(mediaBox: &media)
            isOpen = true
            y = page.height - Self.margin
            if isFirst, let title {
                let bold = CTFontCreateWithName("Helvetica-Bold" as CFString, 13, nil)
                context.setFillColor(gray: 0, alpha: 1)
                context.textPosition = CGPoint(x: Self.margin, y: y - 12)
                CTLineDraw(line(title, bold, isBold: false), context)
                y -= 24
            }
            if repeats { box(sheet.rows[0], header, 0..<headerLines, isHeader: true) }
        }

        newPage(isFirst: true)
        for number in sheet.rows.indices.dropFirst(repeats ? 1 : 0) {
            if number % 200 == 0 {
                try Task.checkCancellation()
                progress(Double(number) / Double(sheet.rows.count))
            }
            let row = sheet.rows[number]
            let cells = lines(row, isBold: hasHeader && number == 0)
            let count = max(1, cells.map(\.count).max() ?? 1)
            let top = page.height - Self.margin - (repeats ? CGFloat(headerLines) * lineHeight + Self.padding : 0)
            let fits = { (space: CGFloat) in Int((space - Self.padding) / lineHeight) }
            var done = 0
            while done < count {
                let room = fits(y - bottom)
                // Whole rows stay together unless one is taller than a page.
                if room < 1 || (count - done > room && count - done <= fits(top - bottom)) { newPage(isFirst: false); continue }
                let next = min(count, done + room)
                box(row, cells, done..<next, isHeader: false)
                done = next
            }
        }
        context.endPage()
    }

    private func line(_ text: String, _ font: CTFont, isBold: Bool) -> CTLine {
        CTLineCreateWithAttributedString(attributed(text, font, isBold: isBold))
    }

    private func attributed(_ text: String, _ font: CTFont, isBold: Bool) -> CFAttributedString {
        let font = isBold ? CTFontCreateWithName("Helvetica-Bold" as CFString, CTFontGetSize(font), nil) : font
        return CFAttributedStringCreate(nil, text as CFString, [kCTFontAttributeName: font] as CFDictionary)
    }

    private func wrapped(_ text: String, _ font: CTFont, isBold: Bool, width: CGFloat) -> [CTLine] {
        if text.isEmpty { return [] }
        return text.components(separatedBy: "\n").flatMap { paragraph -> [CTLine] in
            let string = attributed(paragraph.replacingOccurrences(of: "\t", with: "    "), font, isBold: isBold)
            let typesetter = CTTypesetterCreateWithAttributedString(string)
            let length = CFAttributedStringGetLength(string)
            var lines: [CTLine] = [], start = 0
            repeat {
                let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(max(width, 4))))
                lines.append(CTTypesetterCreateLine(typesetter, CFRange(location: start, length: min(count, length - start))))
                start += count
            } while start < length
            return lines
        }
    }
}

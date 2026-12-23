import AppKit
import ConverterCore
import PDFKit
import UniformTypeIdentifiers

/// PDF → Word: the text, with bold, italic, sizes, paragraphs and page
/// breaks. Not a copy of the layout: tables, columns, images and forms may
/// be lost. Uses AppKit's OOXML writer, so it lives in the app.
struct PDFToWordConverter: Converter {
    var id: String { "pdf.docx" }
    var title: String { "Word" }
    var role: ConverterRole { .format }
    var isAvailable: Bool { true }

    func accepts(_ input: InputFile) -> Bool {
        !input.isDirectory && input.contentType.conforms(to: .pdf)
    }

    func output(for input: InputFile) -> OutputSpec {
        OutputSpec(fileExtension: "docx")
    }

    func convert(_ input: InputFile, to destination: URL, options: ConversionOptions, progress: ProgressHandler) async throws {
        let name = input.url.lastPathComponent
        guard let document = PDFDocument(url: input.url) else { throw ConversionError.unreadableInput(input.url) }
        if document.isLocked { throw ConversionError.unsupported("\(name) is password-protected.") }
        guard document.allowsCopying else {
            throw ConversionError.unsupported("\(name) doesn't allow its text to be copied.")
        }

        let text = NSMutableAttributedString()
        var hasText = false
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            autoreleasepool {
                // Word's writer turns a form feed into a real page break.
                if index > 0 { text.append(NSAttributedString(string: "\u{0C}", attributes: PDFPageText.plain)) }
                guard let page = document.page(at: index) else { return }
                let pageText = PDFPageText.paragraphs(of: page)
                if !pageText.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { hasText = true }
                text.append(pageText)
            }
            progress(Double(index + 1) / Double(document.pageCount) * 0.9)
        }
        guard hasText else {
            throw ConversionError.nothingToDo("\(name) has no text; it may be scanned pages. Try Recognize Text instead.")
        }
        try Task.checkCancellation()

        var attributes: [NSAttributedString.DocumentAttributeKey: Any] = [.documentType: NSAttributedString.DocumentType.officeOpenXML]
        if let page = document.page(at: 0) {
            let size = page.bounds(for: .cropBox).size
            attributes[.paperSize] = page.rotation % 180 == 0 ? size : CGSize(width: size.height, height: size.width)
        }
        let data = try text.data(from: NSRange(location: 0, length: text.length), documentAttributes: attributes)
        try Task.checkCancellation()
        try data.write(to: destination)
    }
}

/// The text of one PDF page. A PDF has lines, not paragraphs, so lines are
/// joined where their position shows that the text simply wrapped. When in
/// doubt a line stays a paragraph of its own; no text is ever dropped.
enum PDFPageText {
    static var plain: [NSAttributedString.Key: Any] { [.font: NSFont.systemFont(ofSize: 12)] }

    struct Line {
        var text: String
        var frame: CGRect
        var fontSize: CGFloat
    }

    static func paragraphs(of page: PDFPage) -> NSAttributedString {
        guard let source = page.attributedString else { return NSAttributedString() }
        let string = source.string as NSString
        var ranges: [NSRange] = []
        var lines: [Line] = []
        var position = 0
        while position < string.length {
            var end = 0, contentsEnd = 0
            string.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: position, length: 0))
            let range = NSRange(location: position, length: contentsEnd - position)
            let font = range.length > 0 ? source.attribute(.font, at: position, effectiveRange: nil) as? NSFont : nil
            ranges.append(range)
            lines.append(Line(text: string.substring(with: range),
                              frame: range.length > 0 ? page.selection(for: range)?.bounds(for: page) ?? .zero : .zero,
                              fontSize: font?.pointSize ?? 0))
            position = end
        }

        let wrapped = wraps(lines)
        let result = NSMutableAttributedString()
        for (index, range) in ranges.enumerated() {
            // Only the font: a text colour chosen for the PDF's background
            // could be unreadable on Word's white page.
            source.enumerateAttribute(.font, in: range) { font, part, _ in
                result.append(NSAttributedString(string: string.substring(with: part),
                                                 attributes: (font as? NSFont).map { [.font: $0] } ?? plain))
            }
            guard index < ranges.count - 1 else { break }
            let attributes = result.length > 0 ? result.attributes(at: result.length - 1, effectiveRange: nil) : plain
            guard wrapped[index] else {
                result.append(NSAttributedString(string: "\n", attributes: attributes))
                continue
            }
            if result.string.hasSuffix("\u{AD}") {
                result.deleteCharacters(in: NSRange(location: result.length - 1, length: 1))
            } else if !result.string.hasSuffix("-"), !result.string.hasSuffix(" ") {
                // A visible hyphen stays: it may belong to the word.
                result.append(NSAttributedString(string: " ", attributes: attributes))
            }
        }
        return result
    }

    /// For each line, whether the next one continues the same paragraph.
    static func wraps(_ lines: [Line]) -> [Bool] {
        guard lines.count > 1 else { return lines.map { _ in false } }
        let gaps = zip(lines, lines.dropFirst()).map { $0.frame.minY - $1.frame.minY }
        let usual = zip(gaps, lines).filter { $0.0 > 0.5 * $0.1.fontSize && $0.1.fontSize > 0 }.map(\.0).sorted()
        let typicalGap = usual.isEmpty ? 0 : usual[(usual.count - 1) / 2]

        // Lines that follow each other as one block of text would.
        let follows = gaps.indices.map { index -> Bool in
            let line = lines[index], next = lines[index + 1], size = line.fontSize
            guard size > 0, !line.frame.isEmpty, !next.frame.isEmpty, abs(size - next.fontSize) < 0.5,
                  !startsListItem(next.text) else { return false }
            let indent = next.frame.minX - line.frame.minX
            return gaps[index] > 0.5 * size && gaps[index] <= min(1.25 * typicalGap, 2.1 * size)
                && indent > -4 * size && indent < (startsListItem(line.text) ? 4 : 0.8) * size
        }

        var result = lines.map { _ in false }
        var start = 0
        while start < lines.count {
            var end = start
            while end < follows.count, follows[end] { end += 1 }
            let rightEdge = lines[start...end].map(\.frame.maxX).max() ?? 0
            for index in start..<end {
                let line = lines[index], next = lines[index + 1]
                let firstWord = next.text.split(separator: " ").first?.count ?? 0
                let wordWidth = next.frame.width * CGFloat(firstWord) / CGFloat(max(next.text.count, 1))
                // If the next word had still fitted, the line was ended on
                // purpose. Short lines (addresses, verse) are never joined.
                result[index] = line.frame.width >= 20 * line.fontSize
                    && line.frame.maxX + wordWidth + 0.2 * line.fontSize > rightEdge
            }
            start = end + 1
        }
        return result
    }

    /// "• text", "- text", "3. text", "b) text"
    static func startsListItem(_ text: String) -> Bool {
        text.range(of: #"^\s*([•◦▪‣·*–-]|\d{1,3}[.)]|[A-Za-z][.)])\s"#, options: .regularExpression) != nil
    }
}

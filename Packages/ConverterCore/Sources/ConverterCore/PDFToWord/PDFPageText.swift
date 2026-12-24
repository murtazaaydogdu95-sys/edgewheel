import CoreGraphics
import Foundation
import PDFKit

/// Rules for turning lines into paragraphs, and the simple way to read a
/// page: PDFKit's text, for the few pages `PDFPageReader` can't read itself
/// (Chinese, Arabic), and recognised text for scans.
enum PDFPageText {
    struct Line {
        var text: String
        var frame: CGRect
        var fontSize: CGFloat
    }

    /// One paragraph per item; no text is ever dropped.
    static func paragraphs(of page: PDFPage) -> [WordParagraph] {
        guard let source = page.attributedString else { return [] }
        let string = source.string as NSString
        var ranges: [NSRange] = [], lines: [Line] = [], position = 0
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

        var paragraphs: [WordParagraph] = [], runs: [WordRun] = []
        for ((range, line), isWrapped) in zip(zip(ranges, lines), wraps(lines, shortLines: false)) {
            source.enumerateAttribute(.font, in: range) { font, part, _ in
                var style = WordRun.Style()
                if let font = font as? NSFont {
                    let traits = font.fontDescriptor.symbolicTraits
                    style.size = max(1, (font.pointSize * 2).rounded() / 2)
                    (style.isBold, style.isItalic) = (traits.contains(.bold), traits.contains(.italic))
                    if let family = font.familyName, !family.hasPrefix(".") { style.family = family }
                }
                runs.append(WordRun(text: string.substring(with: part), style: style))
            }
            if isWrapped, let at = runs.indices.last {
                if runs[at].text.hasSuffix("\u{AD}") { runs[at].text.removeLast() } else if !runs[at].text.hasSuffix("-"), !runs[at].text.hasSuffix(" ") { runs[at].text += " " }
                continue
            }
            paragraphs.append(WordParagraph(runs: runs, before: 2, pitch: 1.2 * max(line.fontSize, 10)))
            runs = []
        }
        return paragraphs
    }

    /// Recognised lines, joined into paragraphs the same way.
    static func paragraphs(recognized found: [RecognizeTextConverter.Line]) -> [WordParagraph] {
        guard !found.isEmpty else { return [] }
        // A line's box hugs its letters ("nose" is lower than "Lady"), so
        // lines near the usual height count as the same size.
        let heights = found.map(\.frame.height).sorted()
        let usual = heights[heights.count / 2]
        let lines = found.map { line in
            let height = abs(line.frame.height - usual) < 0.3 * usual ? usual : line.frame.height
            return Line(text: line.text, frame: line.frame, fontSize: height / 1.2)
        }
        var paragraphs: [WordParagraph] = [], text = ""
        for (line, isWrapped) in zip(lines, wraps(lines, shortLines: false)) {
            text += line.text
            if isWrapped { text += line.text.hasSuffix("-") ? "" : " "; continue }
            paragraphs.append(WordParagraph(runs: [WordRun(text: text, style: .init())], before: 6))
            text = ""
        }
        return paragraphs
    }

    /// For each line, whether the next one continues the same paragraph.
    /// When in doubt a line stays a paragraph of its own. `shortLines` also
    /// joins narrow text, as in cards, where the next line doesn't start with
    /// a capital.
    static func wraps(_ lines: [Line], shortLines: Bool) -> [Bool] {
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
            let limit = shortLines ? 1.7 * size : min(1.25 * typicalGap, 2.1 * size)
            return gaps[index] > 0.5 * size && gaps[index] <= limit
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
                let isLong = line.frame.width >= 20 * line.fontSize
                    || shortLines && line.frame.width >= 6 * line.fontSize && next.text.first?.isUppercase == false
                result[index] = isLong && line.frame.maxX + wordWidth + 0.2 * line.fontSize > rightEdge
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

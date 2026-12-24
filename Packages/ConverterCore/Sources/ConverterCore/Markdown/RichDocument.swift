import Foundation

/// A document's structure, between Markdown, HTML and Word.
struct RichDocument: Equatable {
    var blocks: [Block] = []

    indirect enum Block: Equatable {
        case heading(Int, [Inline])
        case paragraph([Inline])
        case list(start: Int?, items: [[Block]]) // numbered when it has a start
        case quote([Block])
        case code(String, language: String?)
        case table(Table)
        case rule
        /// HTML written straight into Markdown.
        case html(String)
    }

    struct Table: Equatable {
        enum Alignment { case left, center, right }
        var alignments: [Alignment]
        /// The first row is the header.
        var rows: [[[Inline]]]
    }

    struct Inline: Equatable {
        enum Kind: Equatable { case text, lineBreak, image(String), html }
        struct Style: Equatable {
            var bold = false, italic = false, strikethrough = false, code = false
            var link: String?
        }
        var text: String
        var kind = Kind.text
        var style = Style()
    }
}

extension [RichDocument.Inline] {
    var plainText: String { map { $0.kind == .lineBreak ? "\n" : $0.kind == .html ? "" : $0.text }.joined() }

    /// Neighbours with the same style joined, spaces collapsed as in HTML,
    /// and none left at the ends.
    var tidied: [RichDocument.Inline] {
        var result: [RichDocument.Inline] = []
        for var inline in self {
            if inline.kind == .text, !inline.style.code {
                inline.text = inline.text.replacingOccurrences(of: "[ \\t\\r\\n\u{A0}]+", with: " ", options: .regularExpression)
                let afterSpace = result.last.map { $0.kind == .lineBreak || ($0.kind == .text && $0.text.hasSuffix(" ")) } ?? true
                if afterSpace, inline.text.hasPrefix(" ") { inline.text.removeFirst() }
            }
            if inline.kind == .text, inline.text.isEmpty { continue }
            if let last = result.last, last.kind == .text, inline.kind == .text, last.style == inline.style {
                result[result.count - 1].text += inline.text
            } else {
                result.append(inline)
            }
        }
        while let last = result.last {
            if last.kind == .lineBreak { result.removeLast(); continue }
            guard last.kind == .text, !last.style.code, last.text.hasSuffix(" ") else { break }
            result[result.count - 1].text.removeLast()
            if result[result.count - 1].text.isEmpty { result.removeLast() } else { break }
        }
        return result
    }
}

/// Text files in whatever encoding they were saved in.
enum TextFile {
    static func read(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return decode(data).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// UTF-16 with a byte order mark, UTF-8, or else Windows Latin 1, which
    /// older Windows programs write and every byte is valid in.
    static func decode(_ data: Data) -> String {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let text = String(data: data, encoding: .utf16) {
            return text
        }
        let bytes = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data
        if let text = String(data: bytes, encoding: .utf8) { return text }
        return String(data: bytes, encoding: .windowsCP1252) ?? String(data: bytes, encoding: .isoLatin1)
            ?? String(decoding: bytes, as: UTF8.self)
    }
}

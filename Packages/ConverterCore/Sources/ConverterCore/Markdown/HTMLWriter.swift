import Foundation

/// `RichDocument` → HTML.
enum HTMLWriter {
    enum Purpose {
        /// A page to open in a browser. HTML in the Markdown is kept.
        case page
        /// For `textutil`, on the way to RTF, OpenDocument or a PDF. Pictures
        /// are looked up from `folder`; ones on the web become links, so
        /// nothing is downloaded.
        case textutil(folder: URL)
    }

    static func write(_ document: RichDocument, title: String, for purpose: Purpose) -> String {
        let writer = Writer(purpose: purpose)
        let body = document.blocks.map(writer.block).joined(separator: "\n")
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width">
        <title>\(title.xmlEscaped)</title>
        <style>\(writer.isPage ? pageStyle : textutilStyle)</style>
        </head>
        <body>
        \(body)
        </body>
        </html>

        """
    }

    private static let pageStyle = """

        :root { color-scheme: light dark; }
        body { font: 16px/1.5 -apple-system, "Segoe UI", Roboto, Helvetica, Arial, sans-serif; max-width: 44em; margin: 2em auto; padding: 0 1em; }
        h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.5em 0 .5em; }
        code, pre { font-family: ui-monospace, Menlo, Consolas, monospace; font-size: .9em; }
        code, pre { background: rgba(128, 128, 128, .15); border-radius: 4px; }
        code { padding: .1em .3em; }
        pre { padding: .8em 1em; overflow-x: auto; }
        pre code { background: none; padding: 0; font-size: 1em; }
        blockquote { margin: 1em 0; padding-left: 1em; border-left: 3px solid rgba(128, 128, 128, .5); }
        table { border-collapse: collapse; }
        th, td { border: 1px solid rgba(128, 128, 128, .5); padding: .3em .7em; }
        img { max-width: 100%; }

        """

    private static let textutilStyle = """

        body { font-family: Helvetica; font-size: 12px; }
        h1 { font-size: 24px; margin: 18px 0 8px; } h2 { font-size: 19px; margin: 16px 0 6px; }
        h3 { font-size: 16px; margin: 14px 0 5px; } h4 { font-size: 14px; margin: 12px 0 4px; }
        h5, h6 { font-size: 12px; margin: 12px 0 4px; }
        p { margin: 0 0 9px; }
        code, pre { font-family: Menlo; font-size: 11px; }
        table { border-collapse: collapse; margin: 0 0 9px; }
        th, td { border: 1px solid #999999; padding: 3px 6px; }

        """

    private struct Writer {
        let purpose: Purpose
        var isPage: Bool { if case .page = purpose { return true } else { return false } }

        func block(_ block: RichDocument.Block) -> String { self.block(block, quoted: 0) }

        /// `quoted` is how deep in quotes: `textutil` only indents paragraphs,
        /// and leaves the first line out unless it has an indent of its own.
        private func block(_ block: RichDocument.Block, quoted: Int) -> String {
            let indent = !isPage && quoted > 0 ? " style=\"margin-left: \(24 * quoted)px; text-indent: 0.05px; color: #555555\"" : ""
            switch block {
            case .heading(let level, let inlines): return "<h\(level)>\(inline(inlines))</h\(level)>"
            case .paragraph(let inlines): return "<p\(indent)>\(inline(inlines))</p>"
            case .rule: return isPage ? "<hr>" : "<p style=\"text-align: center; color: #999999\">⁂</p>"
            case .html(let html): return isPage ? html : "<p>\(Self.withoutTags(html))</p>"
            case .quote(let inside):
                let text = inside.map { self.block($0, quoted: quoted + 1) }.joined(separator: "\n")
                return isPage ? "<blockquote>\n\(text)\n</blockquote>" : text
            case .code(let code, let language):
                if !isPage { return "<pre\(indent)>\(code.xmlEscaped)</pre><p></p>" }
                let name = language.map { " class=\"language-\($0.xmlEscaped)\"" } ?? ""
                return "<pre><code\(name)>\(code.xmlEscaped)\n</code></pre>"
            case .list(let start, let items):
                let tag = start == nil ? "ul" : "ol"
                let first = start.map { $0 == 1 ? "" : " start=\"\($0)\"" } ?? ""
                let rows = items.map { item in
                    // One paragraph and nested lists: no space between items.
                    let isTight = item.filter { if case .list = $0 { return false } else { return true } }.count <= 1
                    return "<li>" + item.map { inside in
                        if isTight, case .paragraph(let inlines) = inside { return inline(inlines) }
                        return self.block(inside, quoted: quoted)
                    }.joined(separator: "\n") + "</li>"
                }
                return "<\(tag)\(first)>\n\(rows.joined(separator: "\n"))\n</\(tag)>"
            case .table(let table):
                let rows = table.rows.enumerated().map { index, row in
                    let tag = index == 0 ? "th" : "td"
                    return "<tr>" + row.enumerated().map { column, cell in
                        let alignment = table.alignments.indices.contains(column) ? table.alignments[column] : .left
                        return "<\(tag) style=\"text-align: \(alignment)\">\(inline(cell))</\(tag)>"
                    }.joined() + "</tr>"
                }
                return "<table>\n\(rows.joined(separator: "\n"))\n</table>" + (isPage ? "" : "<p></p>")
            }
        }

        private func inline(_ inlines: [RichDocument.Inline]) -> String {
            inlines.map { inline in
                var text: String
                switch inline.kind {
                case .lineBreak: return "<br>"
                case .html: return isPage ? inline.text : ""
                case .text: text = inline.text.xmlEscaped
                case .image(let source): text = image(source, alt: inline.text)
                }
                if inline.style.code { text = "<code>\(text)</code>" }
                if inline.style.strikethrough { text = isPage ? "<del>\(text)</del>" : "<s>\(text)</s>" }
                if inline.style.italic { text = "<em>\(text)</em>" }
                if inline.style.bold { text = "<strong>\(text)</strong>" }
                if let link = inline.style.link { text = "<a href=\"\(link.xmlEscaped)\">\(text)</a>" }
                return text
            }.joined()
        }

        private func image(_ source: String, alt: String) -> String {
            guard case .textutil(let folder) = purpose else {
                return "<img src=\"\(source.xmlEscaped)\" alt=\"\(alt.xmlEscaped)\">"
            }
            let name = alt.isEmpty ? source : alt
            guard let file = LocalPicture.file(source, in: folder), let size = LocalPicture.size(of: file) else {
                return source.contains("://") ? "<a href=\"\(source.xmlEscaped)\">\(name.xmlEscaped)</a>" : "[\(name.xmlEscaped)]"
            }
            return "<img src=\"\(file.absoluteString.xmlEscaped)\" width=\"\(Int(size.width))\" height=\"\(Int(size.height))\">"
        }

        private static func withoutTags(_ html: String) -> String {
            html.replacingOccurrences(of: "(?is)<!--.*?-->|<(script|style)\\b.*?</\\1\\s*>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "(?s)<[^>]*>", with: "", options: .regularExpression)
        }
    }
}

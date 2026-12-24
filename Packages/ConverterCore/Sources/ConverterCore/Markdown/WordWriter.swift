import CoreGraphics
import Foundation
import ImageIO

/// `RichDocument` → Word (.docx), with Word's own heading styles, lists,
/// tables and links. `textutil` would write all of those as plain text.
struct WordWriter {
    private let folder: URL
    /// Id, type, target and whether it's a web address.
    private var links: [(id: String, kind: String, target: String, external: Bool)] = []
    private var pictures: [(name: String, data: Data)] = []
    /// One numbering per list, so each starts again; nil for bullets.
    private var lists: [Int?] = []

    /// `folder` is where the pictures the document names are looked up.
    static func write(_ document: RichDocument, title: String, folder: URL, to url: URL) throws {
        var writer = WordWriter(folder: folder)
        try writer.make(document, title: title).write(to: url)
    }

    private init(folder: URL) { self.folder = folder }

    private struct Place {
        var style: String?
        var indent = 0
        var list: (id: Int, level: Int)?
        var depth = 0
    }

    private mutating func make(_ document: RichDocument, title: String) throws -> Data {
        var body = document.blocks.map { block($0, Place()) }.joined()
        if body.hasSuffix("</w:tbl>") || body.isEmpty { body += "<w:p/>" }
        // A4, or US Letter where that's the paper in use; one-inch margins.
        let isLetter = Locale.current.measurementSystem == .us
        let page = isLetter ? "<w:pgSz w:w=\"12240\" w:h=\"15840\"/>" : "<w:pgSz w:w=\"11906\" w:h=\"16838\"/>"
        let main = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let packaging = "http://schemas.openxmlformats.org/package/2006"

        var zip = ZipWriter()
        try zip.add("[Content_Types].xml", """
            <Types xmlns="\(packaging)/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
            <Default Extension="xml" ContentType="application/xml"/><Default Extension="png" ContentType="image/png"/><Default Extension="jpg" ContentType="image/jpeg"/>\
            <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>\
            <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>\
            <Override PartName="/word/numbering.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"/>\
            <Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/></Types>
            """)
        try zip.add("_rels/.rels", """
            <Relationships xmlns="\(packaging)/relationships"><Relationship Id="rId1" Type="\(office)/officeDocument" Target="word/document.xml"/>\
            <Relationship Id="rId2" Type="\(packaging)/relationships/metadata/core-properties" Target="docProps/core.xml"/></Relationships>
            """)
        try zip.add("docProps/core.xml", """
            <cp:coreProperties xmlns:cp="\(packaging)/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>\(title.xmlEscaped)</dc:title></cp:coreProperties>
            """)
        try zip.add("word/document.xml", """
            <w:document xmlns:w="\(main)" xmlns:r="\(office)" xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" \
            xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"><w:body>\(body)<w:sectPr>\(page)\
            <w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="708" w:footer="708" w:gutter="0"/></w:sectPr></w:body></w:document>
            """)
        try zip.add("word/styles.xml", Self.styles(main))
        try zip.add("word/numbering.xml", numbering(main))
        let relations = links.map { link in
            "<Relationship Id=\"\(link.id)\" Type=\"\(office)/\(link.kind)\" Target=\"\(link.target.xmlEscaped)\"\(link.external ? " TargetMode=\"External\"" : "")/>"
        }.joined()
        try zip.add("word/_rels/document.xml.rels", """
            <Relationships xmlns="\(packaging)/relationships"><Relationship Id="rId1" Type="\(office)/styles" Target="styles.xml"/>\
            <Relationship Id="rId2" Type="\(office)/numbering" Target="numbering.xml"/>\(relations)</Relationships>
            """)
        for picture in pictures { try zip.add("word/media/\(picture.name)", picture.data) }
        return zip.finished()
    }

    // MARK: - Blocks

    private mutating func block(_ block: RichDocument.Block, _ place: Place) -> String {
        switch block {
        case .heading(let level, let text):
            return paragraph(runs(text), Place(style: "Heading\(level)", indent: place.indent, list: place.list))
        case .paragraph(let text): return paragraph(runs(text), place)
        case .rule:
            return "<w:p><w:pPr><w:pBdr><w:bottom w:val=\"single\" w:sz=\"6\" w:space=\"1\" w:color=\"A0A0A0\"/></w:pBdr></w:pPr></w:p>"
        case .html(let html):
            let text = html.replacingOccurrences(of: "(?is)<!--.*?-->|<(script|style)\\b.*?</\\1\\s*>|<[^>]*>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? "" : paragraph(run(text, .init()), place)
        case .quote(let inside):
            return inside.map { self.block($0, Place(style: "Quote", indent: place.indent + 1, list: nil, depth: place.depth)) }.joined()
        case .code(let code, _):
            let lines = code.components(separatedBy: "\n").map { "<w:t xml:space=\"preserve\">\($0.xmlEscaped)</w:t>" }
            return paragraph("<w:r>\(lines.joined(separator: "<w:br/>"))</w:r>", Place(style: "Code", indent: place.indent, list: place.list))
        case .list(let start, let items):
            lists.append(start)
            let id = lists.count
            let level = min(place.depth, 8)
            return items.map { item in
                var item = item
                // The bullet needs a paragraph of its own to sit on.
                switch item.first {
                case .paragraph?, .heading?, .code?: break
                default: item.insert(.paragraph([]), at: 0)
                }
                return item.enumerated().map { index, inside in
                    self.block(inside, Place(style: index == 0 ? "ListParagraph" : place.style, indent: place.indent + 1,
                                             list: index == 0 ? (id, level) : nil, depth: place.depth + 1))
                }.joined()
            }.joined()
        case .table(let table):
            let columns = max(1, table.rows.map(\.count).max() ?? 1)
            let border = ["top", "left", "bottom", "right", "insideH", "insideV"]
                .map { "<w:\($0) w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"A0A0A0\"/>" }.joined()
            var xml = "<w:tbl><w:tblPr><w:tblW w:w=\"0\" w:type=\"auto\"/><w:tblBorders>\(border)</w:tblBorders></w:tblPr><w:tblGrid>"
            xml += String(repeating: "<w:gridCol w:w=\"\(9000 / columns)\"/>", count: columns) + "</w:tblGrid>"
            for (index, row) in table.rows.enumerated() {
                xml += "<w:tr>" + (index == 0 ? "<w:trPr><w:tblHeader/></w:trPr>" : "")
                for column in 0..<columns {
                    var text = column < row.count ? row[column] : []
                    if index == 0 { for at in text.indices { text[at].style.bold = true } }
                    let alignment = table.alignments.indices.contains(column) ? table.alignments[column] : .left
                    xml += "<w:tc><w:tcPr><w:tcW w:w=\"0\" w:type=\"auto\"/></w:tcPr><w:p><w:pPr><w:spacing w:after=\"0\"/><w:jc w:val=\"\(alignment)\"/></w:pPr>"
                        + runs(text) + "</w:p></w:tc>"
                }
                xml += "</w:tr>"
            }
            return xml + "</w:tbl><w:p><w:pPr><w:spacing w:after=\"0\"/></w:pPr></w:p>"
        }
    }

    private func paragraph(_ content: String, _ place: Place) -> String {
        var properties = place.style.map { "<w:pStyle w:val=\"\($0)\"/>" } ?? ""
        if let list = place.list { properties += "<w:numPr><w:ilvl w:val=\"\(list.level)\"/><w:numId w:val=\"\(list.id)\"/></w:numPr>" }
        if place.indent > 0 {
            properties += "<w:ind w:left=\"\(place.indent * 500)\"" + (place.list == nil ? "/>" : " w:hanging=\"360\"/>")
        }
        return "<w:p>" + (properties.isEmpty ? "" : "<w:pPr>\(properties)</w:pPr>") + content + "</w:p>"
    }

    // MARK: - Text

    private mutating func runs(_ inlines: [RichDocument.Inline]) -> String {
        var xml = ""
        for inline in inlines {
            var content: String
            switch inline.kind {
            case .html: continue
            case .lineBreak: content = "<w:r><w:br/></w:r>"
            case .text: content = run(inline.text, inline.style)
            case .image(let source):
                content = picture(source, alt: inline.text) ?? run("[\(inline.text.isEmpty ? source : inline.text)]", inline.style)
            }
            if let link = inline.style.link {
                if link.hasPrefix("#") { xml += content; continue }
                content = "<w:hyperlink r:id=\"\(relation("hyperlink", link, external: true))\">\(content)</w:hyperlink>"
            }
            xml += content
        }
        return xml
    }

    private func run(_ text: String, _ style: RichDocument.Inline.Style) -> String {
        var properties = ""
        if style.link != nil { properties += "<w:rStyle w:val=\"Hyperlink\"/>" } else if style.code { properties += "<w:rStyle w:val=\"CodeText\"/>" }
        if style.bold { properties += "<w:b/>" }
        if style.italic { properties += "<w:i/>" }
        if style.strikethrough { properties += "<w:strike/>" }
        return "<w:r>" + (properties.isEmpty ? "" : "<w:rPr>\(properties)</w:rPr>") + "<w:t xml:space=\"preserve\">\(text.xmlEscaped)</w:t></w:r>"
    }

    private mutating func relation(_ kind: String, _ target: String, external: Bool) -> String {
        if let known = links.first(where: { $0.kind == kind && $0.target == target }) { return known.id }
        let id = "rId\(links.count + 10)"
        links.append((id, kind, target, external))
        return id
    }

    /// A picture in the text; nil when it isn't a readable file on this Mac.
    private mutating func picture(_ source: String, alt: String) -> String? {
        guard let file = LocalPicture.file(source, in: folder), let size = LocalPicture.size(of: file),
              let image = CGImageSourceCreateWithURL(file as CFURL, nil), let type = CGImageSourceGetType(image) as String? else { return nil }
        var data: Data?
        if type == "public.jpeg" || type == "public.png" {
            data = try? Data(contentsOf: file)
        } else if let decoded = CGImageSourceCreateImageAtIndex(image, 0, nil) {
            // Word can't show every format this Mac reads; PNG always works.
            let png = NSMutableData()
            if let output = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(output, decoded, nil)
                if CGImageDestinationFinalize(output) { data = png as Data }
            }
        }
        guard let data else { return nil }
        let number = pictures.count + 1
        let name = "image\(number).\(type == "public.jpeg" ? "jpg" : "png")"
        pictures.append((name, data))
        let id = relation("image", "media/\(name)", external: false)
        let extent = "cx=\"\(Int(size.width * 12_700))\" cy=\"\(Int(size.height * 12_700))\"" // EMU per point
        return """
            <w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0"><wp:extent \(extent)/><wp:docPr id="\(number)" name="\(name)" descr="\(alt.xmlEscaped)"/>\
            <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic><pic:nvPicPr><pic:cNvPr id="\(number)" name="\(name)"/><pic:cNvPicPr/></pic:nvPicPr>\
            <pic:blipFill><a:blip r:embed="\(id)"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext \(extent)/></a:xfrm>\
            <a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r>
            """
    }

    // MARK: - Styles and lists

    private static func styles(_ namespace: String) -> String {
        let sizes = [40, 32, 28, 26, 24, 24]
        let headings = sizes.enumerated().map { index, size in
            """
            <w:style w:type="paragraph" w:styleId="Heading\(index + 1)"><w:name w:val="heading \(index + 1)"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/>\
            <w:pPr><w:keepNext/><w:spacing w:before="\(320 - index * 30)" w:after="100"/><w:outlineLvl w:val="\(index)"/></w:pPr><w:rPr><w:b/><w:sz w:val="\(size)"/></w:rPr></w:style>
            """
        }.joined()
        let mono = "<w:rFonts w:ascii=\"Courier New\" w:hAnsi=\"Courier New\" w:cs=\"Courier New\"/><w:sz w:val=\"20\"/>"
        return """
            <w:styles xmlns:w="\(namespace)"><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:eastAsia="Calibri" w:cs="Calibri"/><w:sz w:val="22"/></w:rPr></w:rPrDefault>\
            <w:pPrDefault><w:pPr><w:spacing w:after="140" w:line="264" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults>\
            <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style>\(headings)\
            <w:style w:type="paragraph" w:styleId="ListParagraph"><w:name w:val="List Paragraph"/><w:basedOn w:val="Normal"/><w:pPr><w:spacing w:after="60"/></w:pPr></w:style>\
            <w:style w:type="paragraph" w:styleId="Quote"><w:name w:val="Quote"/><w:basedOn w:val="Normal"/><w:rPr><w:i/><w:color w:val="555555"/></w:rPr></w:style>\
            <w:style w:type="paragraph" w:customStyle="1" w:styleId="Code"><w:name w:val="Code"/><w:basedOn w:val="Normal"/><w:pPr><w:shd w:val="clear" w:color="auto" w:fill="F2F2F2"/></w:pPr><w:rPr>\(mono)</w:rPr></w:style>\
            <w:style w:type="character" w:customStyle="1" w:styleId="CodeText"><w:name w:val="Code Text"/><w:rPr>\(mono)</w:rPr></w:style>\
            <w:style w:type="character" w:styleId="Hyperlink"><w:name w:val="Hyperlink"/><w:rPr><w:color w:val="0563C1"/><w:u w:val="single"/></w:rPr></w:style></w:styles>
            """
    }

    private func numbering(_ namespace: String) -> String {
        func levels(_ kind: (Int) -> String) -> String {
            (0..<9).map { level in
                "<w:lvl w:ilvl=\"\(level)\"><w:start w:val=\"1\"/>\(kind(level))<w:lvlJc w:val=\"left\"/><w:pPr><w:ind w:left=\"\((level + 1) * 500)\" w:hanging=\"360\"/></w:pPr></w:lvl>"
            }.joined()
        }
        let bullets = levels { "<w:numFmt w:val=\"bullet\"/><w:lvlText w:val=\"\(["•", "◦", "▪"][$0 % 3])\"/>" }
        let numbers = levels { "<w:numFmt w:val=\"decimal\"/><w:lvlText w:val=\"%\($0 + 1).\"/>" }
        let used = lists.enumerated().map { index, start in
            let restart = start.map { first in
                (0..<9).map { "<w:lvlOverride w:ilvl=\"\($0)\"><w:startOverride w:val=\"\(first)\"/></w:lvlOverride>" }.joined()
            } ?? ""
            return "<w:num w:numId=\"\(index + 1)\"><w:abstractNumId w:val=\"\(start == nil ? 0 : 1)\"/>\(restart)</w:num>"
        }.joined()
        return """
            <w:numbering xmlns:w="\(namespace)"><w:abstractNum w:abstractNumId="0"><w:multiLevelType w:val="hybridMultilevel"/>\(bullets)</w:abstractNum>\
            <w:abstractNum w:abstractNumId="1"><w:multiLevelType w:val="hybridMultilevel"/>\(numbers)</w:abstractNum>\(used)</w:numbering>
            """
    }
}

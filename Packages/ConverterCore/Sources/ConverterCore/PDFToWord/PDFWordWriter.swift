import CoreGraphics
import Foundation

/// Writes the pages of a PDF as a Word document. Ordinary text runs on like
/// any Word text; pages with columns, cards or drawings get text boxes at
/// the same places, above what was drawn.
struct PDFWordWriter {
    private var media: [(name: String, data: Data)] = []
    private var drawings = 0

    static func document(_ pages: [WordPage], title: String) throws -> Data {
        var writer = PDFWordWriter()
        return try writer.make(pages, title: title)
    }

    /// Room around the running text, from where the PDF's own text stands.
    private struct Margins {
        var left: CGFloat = 72, top: CGFloat = 72, right: CGFloat = 72, bottom: CGFloat = 36

        init(_ pages: ArraySlice<WordPage>) {
            var left = CGFloat.infinity, right = CGFloat.infinity, top = CGFloat.infinity, bottom = CGFloat.infinity
            for page in pages {
                guard case .flow(let items) = page.content else { continue }
                for case .paragraph(_, let start, let end, let minX, let maxX) in items {
                    (left, right) = (min(left, minX), min(right, page.size.width - maxX))
                    (top, bottom) = (min(top, start), min(bottom, page.size.height - end))
                }
            }
            guard left < .infinity else {
                if let page = pages.first, case .fixed = page.content { (self.left, self.top, self.right, self.bottom) = (0, 0, 0, 0) }
                return
            }
            (self.left, self.top) = (max(0, left), max(0, top))
            self.right = min(max(0, right), 90)
            // Some slack, or a line more would push out an empty page.
            self.bottom = min(max(8, bottom - 30), 36)
        }
    }

    private mutating func make(_ pages: [WordPage], title: String) throws -> Data {
        // Running pages of the same size share a section. A page with text
        // boxes gets its own: some previews show a section as one long page.
        func isFlow(_ page: WordPage) -> Bool { if case .flow = page.content { true } else { false } }
        var body = "", start = 0, sections: [String] = []
        while start < pages.count {
            var end = start + 1
            while end < pages.count, isFlow(pages[start]), isFlow(pages[end]), abs(pages[end].size.width - pages[start].size.width) < 1,
                  abs(pages[end].size.height - pages[start].size.height) < 1 { end += 1 }
            let part = pages[start..<end], margins = Margins(part)
            let size = pages[start].size
            let section = """
                <w:sectPr><w:pgSz w:w="\(twips(size.width))" w:h="\(twips(size.height))"\(size.width > size.height ? " w:orient=\"landscape\"" : "")/>\
                <w:pgMar w:top="\(twips(margins.top))" w:right="\(twips(margins.right))" w:bottom="\(twips(margins.bottom))" w:left="\(twips(margins.left))" w:header="0" w:footer="0" w:gutter="0"/></w:sectPr>
                """
            let isLast = end == pages.count
            for index in part.indices { body += page(part[index], margins, startsPage: index > start, section: isLast ? "" : section) }
            if isLast { sections.append(section) } else if isFlow(pages[start]) { body += "<w:p><w:pPr>\(Self.tiny)\(section)</w:pPr></w:p>" }
            start = end
        }

        let main = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let packaging = "http://schemas.openxmlformats.org/package/2006"
        let word = "application/vnd.openxmlformats-officedocument.wordprocessingml"
        var zip = ZipWriter()
        try zip.add("[Content_Types].xml", """
            <Types xmlns="\(packaging)/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
            <Default Extension="xml" ContentType="application/xml"/><Default Extension="png" ContentType="image/png"/><Default Extension="jpg" ContentType="image/jpeg"/>\
            <Override PartName="/word/document.xml" ContentType="\(word).document.main+xml"/><Override PartName="/word/styles.xml" ContentType="\(word).styles+xml"/>\
            <Override PartName="/word/settings.xml" ContentType="\(word).settings+xml"/>\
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
            xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture" \
            xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" \
            xmlns:wps="http://schemas.microsoft.com/office/word/2010/wordprocessingShape"><w:body>\(body)\(sections.joined())</w:body></w:document>
            """)
        try zip.add("word/styles.xml", """
            <w:styles xmlns:w="\(main)"><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Arial" w:hAnsi="Arial" w:eastAsia="Arial" w:cs="Arial"/><w:sz w:val="24"/></w:rPr></w:rPrDefault>\
            <w:pPrDefault><w:pPr><w:spacing w:before="0" w:after="0"/></w:pPr></w:pPrDefault></w:docDefaults>\
            <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style></w:styles>
            """)
        // Without this, Word opens the file as one from 2007.
        try zip.add("word/settings.xml", """
            <w:settings xmlns:w="\(main)"><w:compat><w:compatSetting w:name="compatibilityMode" w:uri="http://schemas.microsoft.com/office/word" w:val="15"/></w:compat></w:settings>
            """)
        let pictures = media.enumerated().map { "<Relationship Id=\"rId\($0.offset + 10)\" Type=\"\(office)/image\" Target=\"media/\($0.element.name)\"/>" }.joined()
        try zip.add("word/_rels/document.xml.rels", """
            <Relationships xmlns="\(packaging)/relationships"><Relationship Id="rId1" Type="\(office)/styles" Target="styles.xml"/>\
            <Relationship Id="rId2" Type="\(office)/settings" Target="settings.xml"/>\(pictures)</Relationships>
            """)
        for picture in media { try zip.add("word/media/\(picture.name)", picture.data) }
        return zip.finished()
    }

    private func twips(_ points: CGFloat) -> Int { Int((points * 20).rounded()) }
    private func emu(_ points: CGFloat) -> Int { Int((points * 12_700).rounded()) }

    // MARK: - Pages

    private static let tiny = "<w:spacing w:before=\"0\" w:after=\"0\" w:line=\"20\" w:lineRule=\"exact\"/>"

    private mutating func page(_ page: WordPage, _ margins: Margins, startsPage: Bool, section: String) -> String {
        let pageBreak = startsPage ? "<w:pageBreakBefore/>" : ""
        switch page.content {
        case .fixed(let pictures, let boxes):
            var runs = ""
            for picture in pictures { runs += anchor(picture.rect, "Picture", content: self.picture(picture)) }
            for box in boxes { runs += textBox(box) }
            // As high as the page: Quick Look cuts off what's below the last line.
            let height = twips(page.size.height - margins.top - margins.bottom - 10)
            return "<w:p><w:pPr>\(pageBreak)<w:spacing w:before=\"0\" w:after=\"\(height)\" w:line=\"20\" w:lineRule=\"exact\"/>\(section)</w:pPr>\(runs)</w:p>"
        case .flow(let items):
            guard !items.isEmpty else { return "<w:p><w:pPr>\(pageBreak)</w:pPr></w:p>" }
            var xml = "", at = margins.top
            for (index, item) in items.enumerated() {
                let first = index == 0 ? pageBreak : ""
                switch item {
                case .paragraph(var paragraph, let top, let bottom, let minX, let maxX):
                    // Recognised text has no places, but room of its own.
                    if bottom > top { paragraph.before = max(0, top - at) }
                    let width = page.size.width - margins.left - margins.right
                    let left = minX - margins.left, right = page.size.width - margins.right - maxX
                    if bottom > top, paragraph.alignment == .left, left > 12, abs(left - right) < 3 {
                        paragraph.alignment = .center
                        (paragraph.indent, paragraph.hanging) = (margins.left, 0)
                    } else if bottom > top, left > 0.4 * width, abs(right) < 1.5 {
                        paragraph.alignment = .right
                        (paragraph.indent, paragraph.hanging) = (margins.left, 0)
                    }
                    paragraph.indent -= bottom > top ? margins.left : 0
                    xml += self.paragraph(paragraph, first, rule: "atLeast")
                    at = max(at, bottom)
                case .picture(let picture):
                    let before = max(0, picture.rect.minY - at)
                    xml += "<w:p><w:pPr>\(first)<w:spacing w:before=\"\(twips(before))\" w:after=\"0\"/><w:ind w:left=\"\(twips(picture.rect.minX - margins.left))\"/></w:pPr>"
                        + inline(picture) + "</w:p>"
                    at = picture.rect.maxY
                }
            }
            return xml
        }
    }

    private func paragraph(_ paragraph: WordParagraph, _ first: String = "", rule: String) -> String {
        var properties = first + "<w:spacing w:before=\"\(twips(paragraph.before))\" w:after=\"0\" w:line=\"\(max(20, twips(paragraph.pitch)))\" w:lineRule=\"\(rule)\"/>"
        if abs(paragraph.indent) > 0.5 || abs(paragraph.hanging) > 0.5 {
            let start = paragraph.hanging >= 0 ? "w:hanging=\"\(twips(paragraph.hanging))\"" : "w:firstLine=\"\(twips(-paragraph.hanging))\""
            properties += "<w:ind w:left=\"\(twips(paragraph.indent))\" \(start)/>"
        }
        if paragraph.alignment != .left { properties += "<w:jc w:val=\"\(paragraph.alignment.rawValue)\"/>" }
        return "<w:p><w:pPr>\(properties)</w:pPr>\(paragraph.runs.map(run).joined())</w:p>"
    }

    private func run(_ run: WordRun) -> String {
        let style = run.style, family = style.family.xmlEscaped
        var properties = "<w:rFonts w:ascii=\"\(family)\" w:hAnsi=\"\(family)\" w:eastAsia=\"\(family)\" w:cs=\"\(family)\"/>"
        if style.isBold { properties += "<w:b/><w:bCs/>" }
        if style.isItalic { properties += "<w:i/><w:iCs/>" }
        if style.isStruck { properties += "<w:strike/>" }
        if style.color != .black { properties += "<w:color w:val=\"\(style.color.hex)\"/>" }
        if style.spacing != 0 { properties += "<w:spacing w:val=\"\(twips(style.spacing))\"/>" }
        let size = Int((style.size * 2).rounded())
        properties += "<w:sz w:val=\"\(size)\"/><w:szCs w:val=\"\(size)\"/>"
        if style.isUnderlined { properties += "<w:u w:val=\"single\"/>" }
        if style.isLowered { properties += "<w:vertAlign w:val=\"subscript\"/>" }
        if style.isRaised { properties += "<w:vertAlign w:val=\"superscript\"/>" }
        let text = run.text.components(separatedBy: "\n").map { "<w:t xml:space=\"preserve\">\($0.xmlEscaped)</w:t>" }.joined(separator: "<w:br/>")
        return "<w:r><w:rPr>\(properties)</w:rPr>\(text)</w:r>"
    }

    // MARK: - Drawings

    private mutating func picture(_ picture: WordPage.Picture) -> String {
        let name = "image\(media.count + 1).\(picture.isJPEG ? "jpg" : "png")", id = "rId\(media.count + 10)"
        media.append((name, picture.data))
        return """
            <a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic><pic:nvPicPr><pic:cNvPr id="\(media.count)" name="\(name)"/><pic:cNvPicPr/></pic:nvPicPr>\
            <pic:blipFill><a:blip r:embed="\(id)"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr>\(frame(picture.rect.size))</pic:spPr></pic:pic></a:graphicData>
            """
    }

    private func frame(_ size: CGSize) -> String {
        "<a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"\(emu(size.width))\" cy=\"\(emu(size.height))\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom>"
    }

    private mutating func inline(_ picture: WordPage.Picture) -> String {
        drawings += 1
        let number = drawings
        return """
            <w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0"><wp:extent cx="\(emu(picture.rect.width))" cy="\(emu(picture.rect.height))"/>\
            <wp:docPr id="\(number)" name="Picture \(number)"/><a:graphic>\(self.picture(picture))</a:graphic></wp:inline></w:drawing></w:r>
            """
    }

    /// Something at a fixed place on the page; what comes later lies on top.
    /// Not "behind the text": Quick Look shows that faded, like a watermark.
    private mutating func anchor(_ rect: CGRect, _ kind: String, content: String) -> String {
        drawings += 1
        return """
            <w:r><w:rPr><w:color w:val="FFFFFF"/><w:sz w:val="2"/></w:rPr><w:drawing><wp:anchor distT="0" distB="0" distL="0" distR="0" simplePos="0" relativeHeight="\(drawings)" behindDoc="0" locked="0" layoutInCell="1" allowOverlap="1">\
            <wp:simplePos x="0" y="0"/><wp:positionH relativeFrom="page"><wp:posOffset>\(emu(rect.minX))</wp:posOffset></wp:positionH>\
            <wp:positionV relativeFrom="page"><wp:posOffset>\(emu(rect.minY))</wp:posOffset></wp:positionV><wp:extent cx="\(emu(rect.width))" cy="\(emu(rect.height))"/>\
            <wp:effectExtent l="0" t="0" r="0" b="0"/><wp:wrapNone/><wp:docPr id="\(drawings)" name="\(kind) \(drawings)"/><wp:cNvGraphicFramePr/>\
            <a:graphic>\(content)</a:graphic></wp:anchor></w:drawing></w:r>
            """
    }

    private mutating func textBox(_ box: WordPage.Box) -> String {
        let text = box.paragraphs.map { paragraph($0, rule: "exact") }.joined()
        let shape = """
            <a:graphicData uri="http://schemas.microsoft.com/office/word/2010/wordprocessingShape"><wps:wsp><wps:cNvSpPr txBox="1"/><wps:spPr>\(frame(box.rect.size))<a:noFill/><a:ln><a:noFill/></a:ln></wps:spPr>\
            <wps:txbx><w:txbxContent>\(text)</w:txbxContent></wps:txbx><wps:bodyPr rot="0" vert="horz" wrap="\(box.isSingleLine ? "none" : "square")" lIns="0" tIns="0" rIns="0" bIns="0" anchor="t" anchorCtr="0"><a:spAutoFit/></wps:bodyPr></wps:wsp></a:graphicData>
            """
        return anchor(box.rect, "Text", content: shape)
            .replacingOccurrences(of: "<w:drawing>", with: "<mc:AlternateContent><mc:Choice Requires=\"wps\"><w:drawing>")
            .replacingOccurrences(of: "</w:drawing>", with: "</w:drawing></mc:Choice></mc:AlternateContent>")
    }
}

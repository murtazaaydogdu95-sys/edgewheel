import AppKit
import ConverterCore
import UniformTypeIdentifiers

/// Text document (TXT, Markdown, RTF, HTML, Word, OpenDocument) → PDF.
///
/// Reading rich text into `NSAttributedString` and laying it out in pages
/// needs AppKit's text system, so this converter lives in the app rather
/// than in ConverterCore. Every input is first turned into RTFD with the
/// system `textutil` tool in a subprocess, so the HTML importer (which
/// needs the main thread) never runs here, and images survive.
struct RichTextPDFConverter: Converter {
    var id: String { "document.pdf" }
    var title: String { "PDF" }
    var role: ConverterRole { .format }
    var isAvailable: Bool { FileManager.default.isExecutableFile(atPath: "/usr/bin/textutil") }

    func accepts(_ input: InputFile) -> Bool {
        TextDocuments.isTextDocument(input)
    }

    func output(for input: InputFile) -> OutputSpec {
        OutputSpec(fileExtension: "pdf")
    }

    func convert(_ input: InputFile, to destination: URL, options: ConversionOptions, progress: ProgressHandler) async throws {
        let rtfd = destination.deletingLastPathComponent().appendingPathComponent("text-\(UUID().uuidString).rtfd")
        defer { try? FileManager.default.removeItem(at: rtfd) }
        // Markdown goes in as a web page, so its formatting shows.
        let source = try TextDocuments.textutilSource(for: input, in: destination.deletingLastPathComponent())
        defer { if source != input.url { try? FileManager.default.removeItem(at: source) } }
        try await Subprocess.run("/usr/bin/textutil", ["-convert", "rtfd", "-output", rtfd.path, source.path])
        progress(0.3)
        try Task.checkCancellation()

        let text = try NSAttributedString(url: rtfd, options: [.documentType: NSAttributedString.DocumentType.rtfd],
                                          documentAttributes: nil)
        try RichTextPDF.write(RichTextPDF.withListMarkers(text), to: destination, pageSize: RichTextPDF.defaultPageSize)
    }
}

enum RichTextPDF {
    /// US Letter where the region measures in inches, A4 elsewhere.
    static var defaultPageSize: CGSize {
        Locale.current.measurementSystem == .us ? CGSize(width: 612, height: 792) : CGSize(width: 595, height: 842)
    }

    /// Bullets and numbers are only a property of a list's paragraphs, which
    /// the layout below doesn't draw: this puts them in the text. Lists that
    /// already have them there (from Word files) stay as they are.
    static func withListMarkers(_ text: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        var items: [(range: NSRange, lists: [NSTextList], number: Int, isLast: Bool)] = []
        let string = text.string as NSString
        var start = 0
        while start < string.length {
            let range = string.paragraphRange(for: NSRange(location: start, length: 0))
            start = NSMaxRange(range)
            func lists(_ at: Int) -> [NSTextList] {
                guard at < text.length, let style = text.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle,
                      style.textBlocks.isEmpty else { return [] }
                return style.textLists
            }
            let own = lists(range.location)
            guard let list = own.last, !string.substring(with: range).hasPrefix("\t") else { continue }
            items.append((range, own, text.itemNumber(in: list, at: range.location), lists(start).isEmpty))
        }
        // From the end, so earlier places stay right.
        for item in items.reversed() {
            guard let list = item.lists.last else { continue }
            let old = text.attribute(.paragraphStyle, at: item.range.location, effectiveRange: nil) as? NSParagraphStyle
            let style = (old?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            let indent = CGFloat(item.lists.count) * 24
            style.tabStops = [NSTextTab(textAlignment: .right, location: indent - 8), NSTextTab(textAlignment: .left, location: indent)]
            style.firstLineHeadIndent = 0
            style.headIndent = indent
            if item.isLast { style.paragraphSpacing = max(style.paragraphSpacing, 9) }
            result.addAttribute(.paragraphStyle, value: style, range: item.range)
            var attributes: [NSAttributedString.Key: Any] = [.paragraphStyle: style]
            for key in [NSAttributedString.Key.font, .foregroundColor] {
                attributes[key] = text.attribute(key, at: item.range.location, effectiveRange: nil)
            }
            var marker = list.marker(forItemNumber: item.number)
            // "1", "a" and "iv" get their full stop; "•" and "1." don't.
            if marker.last.map({ $0.isLetter || $0.isNumber }) == true { marker += "." }
            result.insert(NSAttributedString(string: "\t\(marker)\t", attributes: attributes), at: item.range.location)
        }
        return result
    }

    /// Lays `text` out on pages with one-inch margins and writes a PDF.
    /// TextKit is used from this thread only, which is safe off the main thread.
    static func write(_ text: NSAttributedString, to url: URL, pageSize: CGSize, margin: CGFloat = 72) throws {
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let contentSize = CGSize(width: pageSize.width - 2 * margin, height: pageSize.height - 2 * margin)

        var pages: [NSTextContainer] = []
        repeat {
            let container = NSTextContainer(size: contentSize)
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            pages.append(container)
        } while NSMaxRange(layout.glyphRange(for: pages[pages.count - 1])) < layout.numberOfGlyphs && pages.count < 10_000

        var box = CGRect(origin: .zero, size: pageSize)
        guard let context = CGContext(url as CFURL, mediaBox: &box, [kCGPDFContextCreator: AppInfo.name] as CFDictionary) else {
            throw ConversionError.encoderFailed("couldn't create the PDF")
        }
        // Resolve dynamic colours (text without an explicit colour) as on
        // paper, even when the Mac is in dark mode.
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            for page in pages {
                context.beginPDFPage(nil)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
                // TextKit draws top-down.
                context.translateBy(x: 0, y: pageSize.height)
                context.scaleBy(x: 1, y: -1)
                let range = layout.glyphRange(for: page)
                let origin = CGPoint(x: margin, y: margin)
                layout.drawBackground(forGlyphRange: range, at: origin)
                layout.drawGlyphs(forGlyphRange: range, at: origin)
                NSGraphicsContext.restoreGraphicsState()
                context.endPDFPage()
            }
        }
        context.closePDF()
    }
}

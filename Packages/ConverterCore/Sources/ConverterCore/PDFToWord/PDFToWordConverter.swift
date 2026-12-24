import CoreGraphics
import Foundation
import PDFKit
import UniformTypeIdentifiers

/// PDF → Word. Text stays text, with its fonts, sizes and colours; pictures,
/// logos and drawings come along. Pages of ordinary text become running
/// paragraphs; other pages keep every text at its place, in text boxes.
/// Pages without text (scans) are read with text recognition.
public struct PDFToWordConverter: Converter {
    public init() {}

    public var id: String { "pdf.docx" }
    public var title: String { "Word" }
    public var role: ConverterRole { .format }
    public var isAvailable: Bool { true }

    public func accepts(_ input: InputFile) -> Bool { PDFFiles.isPDF(input) }
    public func output(for input: InputFile) -> OutputSpec { OutputSpec(fileExtension: "docx") }

    public func convert(_ input: InputFile, to destination: URL, options: ConversionOptions, progress: ProgressHandler) async throws {
        let name = input.url.lastPathComponent
        let document = try PDFFiles.open(input)
        guard document.allowsCopying else {
            throw ConversionError.unsupported("\(name) doesn't allow its text to be copied.")
        }
        var pages: [WordPage] = [], hasText = false
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let page = document.page(at: index) else { return }
                let (result, found) = try Self.read(page)
                pages.append(result)
                hasText = hasText || found
            }
            progress(Double(index + 1) / Double(document.pageCount) * 0.95)
        }
        guard hasText else { throw ConversionError.nothingToDo("No text found in \(name).") }
        try Task.checkCancellation()
        try PDFWordWriter.document(pages, title: input.url.deletingPathExtension().lastPathComponent).write(to: destination)
    }

    /// The page, and whether there is any text on it.
    private static func read(_ page: PDFPage) throws -> (WordPage, Bool) {
        let own = page.string ?? ""
        let box = page.bounds(for: .cropBox).size
        let upright = page.rotation % 180 == 0 ? box : CGSize(width: box.height, height: box.width)
        // Word's largest page is 22 inches.
        let scale = min(1, 1584 / max(upright.width, upright.height, 1))
        let size = CGSize(width: upright.width * scale, height: upright.height * scale)
        func simple(_ paragraphs: [WordParagraph]) -> WordPage {
            WordPage(size: size, content: .flow(paragraphs.map { .paragraph($0, top: 0, bottom: 0, minX: 72, maxX: size.width - 72) }))
        }

        guard let source = page.pageRef, let reader = PDFPageReader(source, scale: scale) else {
            return (simple(PDFPageText.paragraphs(of: page)), !isBlank(own))
        }
        if reader.glyphs.allSatisfy(\.isBlank), reader.hidden.allSatisfy(\.isBlank), isBlank(own) {
            let recognized = PDFPageText.paragraphs(recognized: try RecognizeTextConverter.lines(on: source))
            if !recognized.isEmpty { return (simple(recognized), true) }
            return (PDFLayout(reader).page(pictures: PDFPicture(reader)), false)
        }
        // Where PDFKit reads clearly more, or the text runs from right to
        // left, its plain text is better than letters in the wrong order.
        let letters = own.reduce(0) { $0 + ($1.isLetter || $1.isNumber ? 1 : 0) }
        if Double(reader.letterCount) < 0.9 * Double(letters) || own.unicodeScalars.contains(where: isRightToLeft) {
            return (simple(PDFPageText.paragraphs(of: page)), true)
        }
        // A scan with a text layer: its picture shows the same words.
        if reader.hidden.count > reader.glyphs.count { return (PDFLayout(reader, useHidden: true).page(pictures: nil), true) }
        return (PDFLayout(reader).page(pictures: PDFPicture(reader)), true)
    }

    private static func isBlank(_ text: String) -> Bool { text.allSatisfy(\.isWhitespace) }

    private static func isRightToLeft(_ scalar: UnicodeScalar) -> Bool {
        [0x590...0x8FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFC].contains { $0.contains(scalar.value) }
    }
}

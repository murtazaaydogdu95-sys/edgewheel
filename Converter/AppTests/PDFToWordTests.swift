import AppKit
import ConverterCore
import PDFKit
import XCTest
@testable import ConverterApp

final class PDFToWordTests: XCTestCase {
    private var folder: URL!
    private let long = "The quick brown fox jumps over the lazy dog while the sun sets slowly behind the hills. "

    override func setUpWithError() throws {
        folder = try makeTemporaryFolder("PDFToWord")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func font(_ size: CGFloat = 12, _ traits: NSFontTraitMask = []) -> NSFont {
        NSFontManager.shared.convert(NSFont(name: "Helvetica", size: size)!, toHaveTrait: traits)
    }

    private func text(_ string: String, _ size: CGFloat = 12, _ traits: NSFontTraitMask = []) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.font: font(size, traits)])
    }

    private func pdf(_ text: NSAttributedString, name: String = "source.pdf") throws -> InputFile {
        let url = folder.appendingPathComponent(name)
        try RichTextPDF.write(text, to: url, pageSize: CGSize(width: 595, height: 842))
        return try InputFile(url: url)
    }

    /// One PDF page per text.
    private func pdf(pages: [String]) throws -> InputFile {
        let all = PDFDocument()
        for (index, page) in pages.enumerated() {
            let part = try XCTUnwrap(PDFDocument(url: pdf(text(page), name: "part.pdf").url))
            all.insert(try XCTUnwrap(part.page(at: 0)?.copy() as? PDFPage), at: index)
        }
        let url = folder.appendingPathComponent("pages.pdf")
        XCTAssertTrue(all.write(to: url))
        try FileManager.default.removeItem(at: folder.appendingPathComponent("part.pdf"))
        return try InputFile(url: url)
    }

    private func reopen(_ url: URL) throws -> NSAttributedString {
        try NSAttributedString(url: url, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
                               documentAttributes: nil)
    }

    private func paragraphs(_ text: NSAttributedString) -> [String] {
        text.string.components(separatedBy: CharacterSet(charactersIn: "\n\u{0C}"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private func convert(_ input: InputFile) async throws -> NSAttributedString {
        try reopen(await JobRunner.run(PDFToWordConverter(), on: input))
    }

    private func assertFails(_ input: InputFile, mentions words: String, line: UInt = #line) async throws {
        let before = try folderContents(folder)
        do {
            _ = try await JobRunner.run(PDFToWordConverter(), on: input)
            XCTFail("should fail", line: line)
        } catch {
            XCTAssertTrue(error.localizedDescription.contains(words), error.localizedDescription, line: line)
        }
        XCTAssertEqual(try folderContents(folder), before, "no file left behind", line: line)
    }

    // MARK: Text

    func testPlainTextAndAccents() async throws {
        let sentence = "Één café, naïve façade, größe, señor, İstanbul, € 12,50"
        let result = try await convert(pdf(text(sentence)))
        XCTAssertEqual(paragraphs(result).map(\.precomposedStringWithCanonicalMapping), [sentence])
    }

    func testBoldItalicAndSizeSurvive() async throws {
        let source = NSMutableAttributedString(attributedString: text("Heading\n", 24, .boldFontMask))
        source.append(text("normal "))
        source.append(text("slanted", 12, .italicFontMask))
        let result = try await convert(pdf(source))
        func font(of word: String) throws -> NSFont {
            let range = (result.string as NSString).range(of: word)
            XCTAssertNotEqual(range.location, NSNotFound, word)
            return try XCTUnwrap(result.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)
        }
        XCTAssertTrue(try font(of: "Heading").fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertEqual(try font(of: "Heading").pointSize, 24, accuracy: 0.6)
        XCTAssertTrue(try font(of: "slanted").fontDescriptor.symbolicTraits.contains(.italic))
        XCTAssertFalse(try font(of: "normal").fontDescriptor.symbolicTraits.contains(.italic))
        XCTAssertEqual(try font(of: "normal").pointSize, 12, accuracy: 0.6)
    }

    // MARK: Paragraphs

    func testWrappedLinesBecomeOneParagraph() async throws {
        let source = ["A first one. " + String(repeating: long, count: 4), "Second. " + String(repeating: long, count: 3),
                      "Short.", "Last. " + String(repeating: long, count: 5)]
            .map { $0.trimmingCharacters(in: .whitespaces) }
        for separator in ["\n", "\n\n"] {
            let result = try await convert(pdf(text(source.joined(separator: separator))))
            XCTAssertEqual(paragraphs(result), source)
        }
    }

    func testShortLinesAndListsStaySeparate() async throws {
        let source = ["Jan Jansen", "Dorpsstraat 12", "1234 AB Utrecht", "• " + long + long, "• " + long, "1. One", "2. Two"]
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let result = try await convert(pdf(text(source.joined(separator: "\n"))))
        XCTAssertEqual(paragraphs(result), source)
    }

    // MARK: Pages

    func testEveryPageStartsOnANewPage() async throws {
        let input = try pdf(pages: ["Page one", "Page two", "Page three"])
        let output = try await JobRunner.run(PDFToWordConverter(), on: input)
        XCTAssertEqual(paragraphs(try reopen(output)), ["Page one", "Page two", "Page three"])
        let xml = folder.appendingPathComponent("document.xml")
        FileManager.default.createFile(atPath: xml.path, contents: nil)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-p", output.path, "word/document.xml"]
        unzip.standardOutput = try FileHandle(forWritingTo: xml)
        try unzip.run()
        unzip.waitUntilExit()
        let breaks = try String(contentsOf: xml, encoding: .utf8).components(separatedBy: "<w:pageBreakBefore/>").count - 1
        XCTAssertEqual(breaks, 2)
    }

    func testOriginalStaysAndASecondConversionGetsItsOwnName() async throws {
        let input = try pdf(text("Hello"))
        let before = try Data(contentsOf: input.url)
        let first = try await JobRunner.run(PDFToWordConverter(), on: input)
        let firstData = try Data(contentsOf: first)
        let second = try await JobRunner.run(PDFToWordConverter(), on: input)
        XCTAssertEqual(first.lastPathComponent, "source.docx")
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try Data(contentsOf: first), firstData)
        XCTAssertEqual(try Data(contentsOf: input.url), before)
    }

    // MARK: What can't be converted

    func testPDFsWithoutAnyReadableText() async throws {
        try await assertFails(pdf(text(" ")), mentions: "No text found")

        let image = try makeImage("scan.png", in: folder)
        let scan = PDFDocument()
        scan.insert(try XCTUnwrap(PDFPage(image: XCTUnwrap(NSImage(contentsOf: image.url)))), at: 0)
        let url = folder.appendingPathComponent("scan.pdf")
        XCTAssertTrue(scan.write(to: url))
        try await assertFails(InputFile(url: url), mentions: "No text found")
    }

    /// A PDF whose pages are pictures of `source`'s pages, like a scanner makes.
    private func scan(_ source: InputFile, name: String) throws -> PDFDocument {
        let original = try XCTUnwrap(CGPDFDocument(source.url as CFURL))
        let url = folder.appendingPathComponent(name)
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let pdf = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        for number in 1...original.numberOfPages {
            let bitmap = try XCTUnwrap(CGContext(data: nil, width: 1240, height: 1754, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
            bitmap.setFillColor(gray: 1, alpha: 1)
            bitmap.fill(CGRect(x: 0, y: 0, width: 1240, height: 1754))
            bitmap.scaleBy(x: 1240 / 595, y: 1754 / 842)
            bitmap.drawPDFPage(try XCTUnwrap(original.page(at: number)))
            pdf.beginPDFPage(nil)
            pdf.draw(try XCTUnwrap(bitmap.makeImage()), in: box)
            pdf.endPDFPage()
        }
        pdf.closePDF()
        let document = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual((document.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines), "", "a scan has no text of its own")
        return document
    }

    func testScannedPagesAreRecognised() async throws {
        let source = ["Invoice for March", String(repeating: long, count: 4).trimmingCharacters(in: .whitespaces), "Thank you."]
        let document = try scan(pdf(text(source.joined(separator: "\n\n"))), name: "scan.pdf")
        // Followed by a page with real text.
        document.insert(try XCTUnwrap(PDFDocument(url: pdf(text("Typed page"), name: "typed.pdf").url)?.page(at: 0)), at: 1)
        let mixed = folder.appendingPathComponent("mixed.pdf")
        XCTAssertTrue(document.write(to: mixed))
        let result = try await convert(InputFile(url: mixed))
        let found = paragraphs(result), expected = source + ["Typed page"]
        XCTAssertEqual(found.map { $0.split(separator: " ").count }, expected.map { $0.split(separator: " ").count },
                       "wrapped lines join again; pages stay in order")
        // Recognition may misread a word; the code around it may not lose any.
        let misread = zip(found.joined(separator: " ").split(separator: " "), expected.joined(separator: " ").split(separator: " "))
            .filter { $0 != $1 }
        XCTAssertLessThanOrEqual(misread.count, 2, "\(misread)")
    }

    func testScansThatForbidCopyingStayRefused() async throws {
        let document = try scan(pdf(text("Secret plans")), name: "scan.pdf")
        let url = folder.appendingPathComponent("nocopy.pdf")
        XCTAssertTrue(document.write(to: url, withOptions: [
            .ownerPasswordOption: "b", .accessPermissionsOption: PDFAccessPermissions.allowsLowQualityPrinting.rawValue]))
        try await assertFails(InputFile(url: url), mentions: "doesn't allow")
    }

    func testProtectedPDFs() async throws {
        let document = try XCTUnwrap(PDFDocument(url: pdf(text("Secret")).url))
        let locked = folder.appendingPathComponent("locked.pdf"), noCopy = folder.appendingPathComponent("nocopy.pdf")
        XCTAssertTrue(document.write(to: locked, withOptions: [.userPasswordOption: "a", .ownerPasswordOption: "b"]))
        XCTAssertTrue(document.write(to: noCopy, withOptions: [
            .ownerPasswordOption: "b", .accessPermissionsOption: PDFAccessPermissions.allowsLowQualityPrinting.rawValue]))
        XCTAssertEqual(PDFDocument(url: noCopy)?.isLocked, false)
        try await assertFails(InputFile(url: locked), mentions: "password-protected")
        try await assertFails(InputFile(url: noCopy), mentions: "doesn't allow")
    }

    func testCancellingLeavesNothingBehind() async throws {
        let input = try pdf(pages: ["One", "Two", "Three"])
        let before = try folderContents(folder)
        let job = Task {
            try await JobRunner.run(PDFToWordConverter(), on: input) { _ in withUnsafeCurrentTask { $0?.cancel() } }
        }
        do {
            _ = try await job.value
            XCTFail("should be cancelled")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertEqual(try folderContents(folder), before)
    }

    @MainActor
    func testTheAppOffersWordForPDFs() async throws {
        let registry = try XCTUnwrap((NSApp.delegate as? AppDelegate)?.registry)
        let input = try pdf(text("Hello"))
        let word = registry.converters(for: [input]).filter { $0.title == "Word" }
        XCTAssertEqual(word.map(\.id), ["pdf.docx"])
        let model = RadialMenuModel(registry: registry)
        model.load([input.url])
        XCTAssertTrue(model.slices.contains { $0.converter?.id == "pdf.docx" }, "on the wheel itself, not under More")
    }
}

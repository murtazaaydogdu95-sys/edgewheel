import CoreGraphics
import CoreText
import ImageIO
import XCTest
@testable import ConverterCore

/// How a page looks in Word; the app's tests cover plain documents, scans
/// and protected files.
final class PDFToWordLayoutTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("PDFToWord-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    // MARK: Making PDFs

    private let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1), black = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
    private let dark = CGColor(srgbRed: 0, green: 0, blue: 0.4, alpha: 1), red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)

    /// `y` is the baseline, from the bottom of the page.
    private func draw(_ text: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 14, color: CGColor? = nil, font: String = "Helvetica", in context: CGContext) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(font as CFString, size, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color ?? black]))
        context.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, context)
    }

    private func word(_ size: CGSize = CGSize(width: 800, height: 450), rotation: Int = 0, _ body: (CGContext) -> Void) async throws -> ZipReader {
        let url = folder.appendingPathComponent("source.pdf")
        var box = CGRect(origin: .zero, size: size)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        body(context)
        context.endPDFPage()
        context.closePDF()
        if rotation != 0 {
            let document = try PDFFiles.open(InputFile(url: url))
            document.page(at: 0)?.rotation = rotation
            XCTAssertTrue(document.write(to: url))
        }
        return try ZipReader(url: await JobRunner.run(PDFToWordConverter(), on: InputFile(url: url)))
    }

    private func document(_ zip: ZipReader) throws -> String {
        let data = try XCTUnwrap(zip.contents("word/document.xml"))
        _ = try XMLDocument(data: data) // well formed
        return String(decoding: data, as: UTF8.self)
    }

    private func matches(_ pattern: String, _ text: String) throws -> [String] {
        let range = NSRange(text.startIndex..., in: text)
        return try NSRegularExpression(pattern: pattern, options: .dotMatchesLineSeparators).matches(in: text, range: range)
            .map { String(text[Range($0.range(at: 1), in: text)!]) }
    }

    private func paragraphs(_ xml: String) throws -> [String] {
        try matches("<w:p>((?:(?!<w:p>).)*?)</w:p>", xml).map { try matches("<w:t [^>]*>([^<]*)</w:t>", $0).joined() }.filter { !$0.isEmpty }
    }

    /// Red, green and blue at a place in a picture, as parts of its size from the top left.
    private func color(_ data: Data, _ x: CGFloat, _ y: CGFloat) throws -> [UInt8] {
        let image = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let width = CGFloat(image.width), height = CGFloat(image.height)
        context.draw(image, in: CGRect(x: -(x * width).rounded(), y: -((1 - y) * height).rounded(), width: width, height: height))
        return Array(pixel.prefix(3))
    }

    // MARK: Tests

    func testTextPlacedLetterByLetterStaysWhole() async throws {
        let zip = try await word { context in
            for (index, letter) in "FOR SALES AND OWNERS".enumerated() {
                self.draw(String(letter), 60 + CGFloat(index) * 18, 300, size: 14, font: index % 2 == 0 ? "Helvetica" : "Helvetica-Bold", in: context)
            }
        }
        XCTAssertEqual(try paragraphs(document(zip)), ["FOR SALES AND OWNERS"])
    }

    func testAPictureStaysBetweenItsParagraphs() async throws {
        let zip = try await word(CGSize(width: 595, height: 842)) { context in
            self.draw("Above the picture", 72, 740, in: context)
            context.setFillColor(self.red)
            context.fillEllipse(in: CGRect(x: 72, y: 500, width: 200, height: 200))
            self.draw("Below the picture", 72, 460, in: context)
        }
        let xml = try document(zip)
        let places = try ["Above the picture", "<wp:inline", "Below the picture"].map { try XCTUnwrap(xml.range(of: $0)).lowerBound }
        XCTAssertEqual(places, places.sorted())
        XCTAssertFalse(xml.contains("<wps:txbx>"), "an ordinary page has no text boxes")
        let picture = try XCTUnwrap(zip.contents("word/media/image1.png"))
        XCTAssertEqual(try color(picture, 0.5, 0.5), [255, 0, 0])
        XCTAssertEqual(try color(picture, 0.02, 0.02), [255, 255, 255])
    }

    func testCardsKeepTheirPlaceAndColours() async throws {
        let zip = try await word { context in
            context.setFillColor(self.dark)
            context.fill(CGRect(x: 0, y: 0, width: 800, height: 450))
            context.setStrokeColor(self.red)
            for (index, name) in ["Server", "Backup"].enumerated() {
                let left = 60 + CGFloat(index) * 170
                context.stroke(CGRect(x: left, y: 200, width: 160, height: 100))
                self.draw(name, left + 10, 270, size: 18, color: self.white, font: "Helvetica-Bold", in: context)
                self.draw("text of card \(index + 1)", left + 10, 250, color: self.red, in: context)
            }
        }
        let xml = try document(zip)
        XCTAssertEqual(try matches("<w:txbxContent>(.*?)</w:txbxContent>", xml).map(paragraphs),
                       [["Server", "text of card 1"], ["Backup", "text of card 2"]], "cards aren't mixed")
        XCTAssertTrue(xml.contains("<w:color w:val=\"FFFFFF\"/><w:sz w:val=\"36\"/>") || xml.contains("<w:color w:val=\"FFFFFF\"/><w:spacing"), "white text")
        let lefts = try matches("<wp:positionH relativeFrom=\"page\"><wp:posOffset>(-?\\d+)<", xml).map { Double($0)! / 12_700 }
        XCTAssertEqual(lefts.count, 3)
        for (left, expected) in zip2(lefts, [0, 70, 240]) { XCTAssertEqual(left, expected, accuracy: 3) }

        // The picture has the background but not the letters.
        let picture = try XCTUnwrap(zip.contents("word/media/image1.png"))
        for step in 0..<60 {
            let found = try color(picture, (70 + CGFloat(step)) / 800, (450 - 276) / 450)
            XCTAssertLessThan(max(found[0], found[1]), 20, "no letter at \(step)")
            XCTAssertGreaterThan(found[2], 80)
        }
    }

    private func zip2(_ a: [Double], _ b: [Double]) -> [(Double, Double)] { Array(zip(a, b)) }

    func testColumnsAreReadOneAfterTheOther() async throws {
        let zip = try await word { context in
            for (index, line) in ["left one goes first and", "continues on this line"].enumerated() { self.draw(line, 60, 300 - CGFloat(index) * 18, in: context) }
            for (index, line) in ["right one goes second and", "also continues here"].enumerated() { self.draw(line, 420, 304 - CGFloat(index) * 18, in: context) }
        }
        XCTAssertEqual(try paragraphs(document(zip)), ["left one goes first and continues on this line", "right one goes second and also continues here"])
    }

    func testSlantedTextStaysInThePicture() async throws {
        let zip = try await word { context in
            self.draw("Straight text", 60, 300, in: context)
            context.saveGState()
            context.translateBy(x: 500, y: 100)
            context.rotate(by: .pi / 2)
            self.draw("Turned text", 0, 0, size: 30, in: context)
            context.restoreGState()
        }
        XCTAssertEqual(try paragraphs(document(zip)), ["Straight text"])
        XCTAssertNotNil(try zip.contents("word/media/image1.png"))
    }

    func testATurnedPageIsUpright() async throws {
        // Drawn sideways on a portrait page that is shown turned.
        let zip = try await word(CGSize(width: 450, height: 800), rotation: 90) { context in
            context.translateBy(x: 200, y: 100)
            context.rotate(by: .pi / 2)
            self.draw("Upright after turning", 0, 0, in: context)
        }
        let xml = try document(zip)
        XCTAssertEqual(try paragraphs(xml), ["Upright after turning"])
        XCTAssertTrue(xml.contains("<w:pgSz w:w=\"16000\" w:h=\"9000\" w:orient=\"landscape\"/>"), xml)
    }

    func testUnderlinedAndRaisedText() async throws {
        let zip = try await word { context in
            self.draw("Area in m", 60, 300, in: context)
            self.draw("2", 121, 305, size: 9, in: context)
            self.draw("Under this", 60, 250, in: context)
            context.fill(CGRect(x: 60, y: 247.5, width: 66, height: 1))
        }
        let xml = try document(zip)
        XCTAssertEqual(try paragraphs(xml), ["Area in m2", "Under this"])
        XCTAssertEqual(xml.components(separatedBy: "\"superscript\"").count, 2)
        XCTAssertTrue(xml.contains("<w:u w:val=\"single\"/>"))
        XCTAssertNil(try zip.contents("word/media/image1.png"), "the line isn't a picture as well")
    }

    func testListItems() {
        for item in ["• a", "- a", "12. a", "b) a"] { XCTAssertTrue(PDFPageText.startsListItem(item), item) }
        for other in ["a dog", "2026 was", "-5 degrees", "word"] { XCTAssertFalse(PDFPageText.startsListItem(other), other) }
    }

    func testInstructions() {
        let source = "/F#41 12 Tf (a\\)\\101(b)) Tj [<4 1> -20.5 (x)] TJ % note\nBI /W 1 ID \u{1} EI x EI Q"
        let found = Array(PDFInstructions(Array(source.utf8)))
        XCTAssertEqual(found.map(\.name), ["Tf", "Tj", "TJ", "BI", "x", "EI", "Q"])
        XCTAssertEqual(found[0].operands.first?.name, "FA")
        XCTAssertEqual(found[1].operands.first?.string, Array("a)A(b)".utf8))
        XCTAssertEqual(PDFPicture.apply([(found[1].range, "-")], to: Array("/F#41 12 Tf (a\\)\\101(b)) Tj Q".utf8)), Array("/F#41 12 Tf - Q".utf8))
    }
}

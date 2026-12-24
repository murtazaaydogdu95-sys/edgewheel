import Foundation
import XCTest
@testable import ConverterCore

final class MarkdownTests: XCTestCase {
    var folder: URL!

    override func setUp() async throws { folder = try makeTemporaryFolder("Markdown") }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    /// What a round trip should give back unchanged.
    static let sample = """
        # Title with *style*

        Some **bold**, *italic*, ~~gone~~ and `code < 1` with a [link](https://example.com/a?b=1&c=2).\\
        Next line, 2 \\* 3 and snake_case.

        ## Lists

        - one
          - nested

          - again

            More about it.
        - two

        Then:

        3. three
        4. four

        > Quoted text.

        ```
        let a = 1

          indented < b
        ```

        | Name | Amount | Mid |
        | --- | --: | :-: |
        | Tea | 1.50 | **x** |
        | a\\|b |  | y |

        ---

        The end.

        """

    private func write(_ name: String, _ text: String) throws -> InputFile {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return try InputFile(url: url)
    }

    private func convert(_ input: InputFile, _ format: TextFormat) async throws -> URL {
        let converter = TextDocumentConverter(format)
        XCTAssertTrue(converter.accepts(input), "\(input.url.lastPathComponent) → \(format.title)")
        return try await JobRunner.run(converter, on: input)
    }

    func testReadingAndWritingGivesTheSameText() throws {
        XCTAssertEqual(MarkdownWriter.write(try MarkdownReader.read(Self.sample)), Self.sample)
    }

    func testRoundTripThroughWordAndHTML() async throws {
        for format in [TextFormat.docx, .html] {
            let there = try await convert(write("\(format.id).md", Self.sample), format)
            let copy = folder.appendingPathComponent("back-\(there.lastPathComponent)")
            try FileManager.default.moveItem(at: there, to: copy)
            let back = try await convert(InputFile(url: copy), .markdown)
            XCTAssertEqual(try String(contentsOf: back, encoding: .utf8), Self.sample, format.title)
        }
    }

    func testRTFAndOpenDocumentKeepHeadingsListsTablesAndLinks() async throws {
        for format in [TextFormat.rtf, .odt] {
            let there = try await convert(write("\(format.id).md", Self.sample), format)
            let copy = folder.appendingPathComponent("back-\(there.lastPathComponent)")
            try FileManager.default.moveItem(at: there, to: copy)
            let text = try String(contentsOf: await convert(InputFile(url: copy), .markdown), encoding: .utf8)
            for part in ["# Title with *style*\n", "\n## Lists\n", "**bold**, *italic*, ~~gone~~", "[link](https://example.com/a?b=1&c=2)",
                         "- one\n  - nested\n", "| Name | Amount | Mid |", "| Tea | 1.50 | **x** |", "let a = 1\n"] {
                XCTAssertTrue(text.contains(part), "\(format.title) lacks \(part.debugDescription):\n\(text)")
            }
        }
    }

    func testWordFileHasRealStylesAndPictures() async throws {
        try Samples.write([Samples.testCard()], type: "public.png", to: folder.appendingPathComponent("my card.png"))
        let input = try write("doc.md", "# Head\n\n![A card](my%20card.png) and ![web](https://example.com/x.png)\n\n1. a\n\ntext\n\n1. b\n")
        let zip = try ZipReader(url: await convert(input, .docx))
        let xml = String(decoding: try XCTUnwrap(zip.contents("word/document.xml")), as: UTF8.self)
        XCTAssertTrue(xml.contains("<w:pStyle w:val=\"Heading1\"/>"))
        XCTAssertTrue(xml.contains("descr=\"A card\""))
        XCTAssertTrue(xml.contains("[web]"), "a picture on the web isn't downloaded")
        XCTAssertTrue(xml.contains("<w:numId w:val=\"1\"/>") && xml.contains("<w:numId w:val=\"2\"/>"), "each list starts at 1")
        XCTAssertEqual(try zip.contents("word/media/image1.png"), try Data(contentsOf: folder.appendingPathComponent("my card.png")))
        // Apple's own reader takes it too.
        let text = try await Subprocess.run("/usr/bin/textutil", ["-convert", "txt", "-stdout", folder.appendingPathComponent("doc.docx").path])
        XCTAssertTrue(String(decoding: text.stdout, as: UTF8.self).contains("Head"))
    }

    func testPagesForTextutilAskNothingFromTheWeb() throws {
        let markdown = "![a](https://example.com/a.png)\n\n<img src=\"https://example.com/b.png\">\n\nx <img src=\"//example.com/c.png\"> y\n\n<script>fetch('https://example.com')</script>\n"
        let page = HTMLWriter.write(try MarkdownReader.read(markdown), title: "t", for: .textutil(folder: folder))
        XCTAssertFalse(page.contains("<img"), page)
        XCTAssertFalse(page.contains("<script"), page)
    }

    func testReadsOrdinaryWebPages() async throws {
        let html = """
            <html><head><title>T</title><style>p { color: red }</style></head><body><nav><a href="/">Home</a></nav>
            <main><article><h1>Hello <span>there</span></h1><div>Loose text<p>A &amp; B<br>next</p></div>
            <ul><li><p>one</p></li><li>two<ol><li>deep</li></ol></li></ul>
            <pre><code class="language-swift">let x = 1
            </code></pre><img src="a b.png" alt="pic"><script>alert(1)</script></article></main></body></html>
            """
        let text = try String(contentsOf: await convert(write("page.html", html), .markdown), encoding: .utf8)
        XCTAssertEqual(text, """
            [Home](/)

            # Hello there

            Loose text

            A & B\\
            next

            - one
            - two
              1. deep

            ```swift
            let x = 1
            ```

            ![pic](a%20b.png)

            """)
    }

    func testFrontMatterAndTextThatLooksLikeMarkdown() throws {
        XCTAssertEqual(MarkdownReader.withoutFrontMatter("---\ntitle: x\n---\n# A"), "# A")
        XCTAssertEqual(MarkdownReader.withoutFrontMatter("---\n\ntext\n\n---\n"), "---\n\ntext\n\n---\n", "just a line")
        for text in ["# no heading", "1. no list", "- no list", "a * b * c", "[x](y)", "<b>", "`tick`", "2024\nnext", "a_b_ _c_", "&amp;", "\\d+"] {
            let line = text.replacingOccurrences(of: "\n", with: " ")
            let document = RichDocument(blocks: [.paragraph([.init(text: line)])])
            XCTAssertEqual(try MarkdownReader.read(MarkdownWriter.write(document)), document, line)
        }
    }

    func testEmptyMarkdownStillConverts() async throws {
        let url = try await convert(write("empty.md", ""), .docx)
        XCTAssertEqual(try WordReader.read(url), RichDocument())
    }
}

import Foundation
import PDFKit
import XCTest
@testable import ConverterCore

final class SheetTests: XCTestCase {
    var folder: URL!

    override func setUp() async throws { folder = try makeTemporaryFolder("Sheets") }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func write(_ name: String, _ data: Data) throws -> InputFile {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return try InputFile(url: url)
    }

    private func texts(_ rows: [[Workbook.Cell]]) -> [[String]] { rows.map { $0.map(\.text) } }

    // MARK: - CSV

    func testSeparatorsAndQuotes() {
        for separator in [",", ";", "\t", "|"] {
            let text = "a\(separator)\"b\(separator) \"\"c\"\"\"\(separator)d\n1\(separator)\"two\nlines\"\(separator)\n"
            XCTAssertEqual(texts(CSV.read(text)), [["a", "b\(separator) \"c\"", "d"], ["1", "two\nlines"]], separator)
        }
        XCTAssertEqual(texts(CSV.read("sep=;\na,b;c\n")), [["a,b", "c"]])
        XCTAssertEqual(texts(CSV.read("only one column\nx, y\n")).count, 2)
        XCTAssertEqual(texts(CSV.read("a,b")), [["a", "b"]], "no line end at the end")
    }

    func testOnlyRealNumbersAndDatesBecomeOnes() {
        func kind(_ text: String, comma: Bool = false) -> Workbook.Cell.Kind { CSV.cell(text, usesDecimalComma: comma).kind }
        XCTAssertEqual(kind("12"), .number(12, decimals: 0))
        XCTAssertEqual(kind("-0.50"), .number(-0.5, decimals: 2))
        XCTAssertEqual(kind("1.234,56", comma: true), .number(1234.56, decimals: 2))
        XCTAssertEqual(kind("2026-12-24"), .date(46380))
        for text in ["0612345678", "007", "+31", "1E5", "12345678901234567", "1,5", "1.2.3", "12-", "-", "", "2026-02-30", "1900-01-01", "0x10", "٣"] {
            XCTAssertEqual(kind(text), .text, text)
        }
        XCTAssertEqual(kind("1.234", comma: true), .text, "1234 or 1.234?")
    }

    func testEncodings() {
        XCTAssertEqual(TextFile.decode(Data([0xEF, 0xBB, 0xBF]) + Data("é".utf8)), "é")
        XCTAssertEqual(TextFile.decode(Data([0x4A, 0x6F, 0x73, 0xE9])), "José")
        XCTAssertEqual(TextFile.decode(Data([0xFF, 0xFE, 0xE9, 0x00])), "é")
    }

    // MARK: - Excel

    func testRoundTripThroughExcel() async throws {
        let csv = "Name,Phone,Amount,Date,Note\r\nJosé,0612345678,12.5,2026-12-24,\"say \"\"hi\"\", & <bye>\"\r\n\r\n =1+1 ,1E5,-3,,\"two\nlines\"\r\n"
        let excel = try await JobRunner.run(SheetConverter(.excel), on: write("list.csv", Data(csv.utf8)))
        XCTAssertEqual(excel.lastPathComponent, "list.xlsx")
        let copy = folder.appendingPathComponent("copy.xlsx")
        try FileManager.default.moveItem(at: excel, to: copy)
        let back = try await JobRunner.run(SheetConverter(.csv), on: InputFile(url: copy))
        let text = TextFile.decode(try Data(contentsOf: back))
        XCTAssertEqual(text, csv.replacingOccurrences(of: "\r\n\r\n", with: "\r\n,,,,\r\n").replacingOccurrences(of: " =1+1 ", with: "\" =1+1 \""))
    }

    /// A workbook as Excel itself writes it: shared text, formats, formulas,
    /// a hidden sheet, a missing row and column.
    private func excelFile() throws -> InputFile {
        var zip = ZipWriter()
        try zip.add("xl/workbook.xml", """
            <workbook xmlns="m" xmlns:r="r"><sheets><sheet name="A/B" sheetId="1" r:id="rId1"/><sheet name="Secret" sheetId="2" state="hidden" r:id="rId2"/>\
            <sheet name="Two" sheetId="3" r:id="rId3"/><sheet name="Chart" sheetId="4" r:id="rId4"/></sheets></workbook>
            """)
        try zip.add("xl/_rels/workbook.xml.rels", """
            <Relationships><Relationship Id="rId1" Type="x/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="x/worksheet" Target="worksheets/sheet2.xml"/>\
            <Relationship Id="rId3" Type="x/worksheet" Target="/xl/worksheets/sheet3.xml"/><Relationship Id="rId4" Type="x/chartsheet" Target="chartsheets/sheet1.xml"/></Relationships>
            """)
        try zip.add("xl/sharedStrings.xml", "<sst><si><t>Plain</t></si><si><r><t>Rich </t></r><r><t>text</t></r><rPh><t>no</t></rPh></si></sst>")
        try zip.add("xl/styles.xml", """
            <styleSheet><numFmts><numFmt numFmtId="164" formatCode="[$-413]d\\ mmm\\ yyyy;@"/><numFmt numFmtId="165" formatCode="&quot;day&quot; 0.00"/><numFmt numFmtId="166" formatCode="[h]:mm"/></numFmts>\
            <cellStyleXfs><xf numFmtId="14"/></cellStyleXfs><cellXfs><xf numFmtId="0"/><xf numFmtId="164"/><xf numFmtId="165"/><xf numFmtId="22"/><xf numFmtId="20"/><xf numFmtId="166"/></cellXfs></styleSheet>
            """)
        try zip.add("xl/worksheets/sheet1.xml", """
            <worksheet><sheetData><row r="1"><c r="A1" t="s"><v>0</v></c><c r="C1" t="s"><v>1</v></c></row>\
            <row r="3"><c r="A3" s="1"><v>46380</v></c><c r="B3" s="2"><v>46380</v></c><c r="C3" s="3"><v>46380.5</v></c><c r="D3" s="4"><v>0.75</v></c><c r="E3" s="5"><v>1.5</v></c></row>\
            <row r="4"><c r="A4"><f>0.1+0.2</f><v>0.30000000000000004</v></c><c r="B4" t="b"><v>1</v></c><c r="C4" t="e"><v>#DIV/0!</v></c><c r="D4" t="str"><f>A1</f><v>Plain</v></c>\
            <c r="E4"><f>SUM(A1)</f></c><c r="F4"><v>1E+20</v></c><c r="G4" s="1"/></row></sheetData></worksheet>
            """)
        try zip.add("xl/worksheets/sheet2.xml", "<worksheet><sheetData><row><c><v>1</v></c></row></sheetData></worksheet>")
        try zip.add("xl/worksheets/sheet3.xml", "<worksheet><sheetData><row><c><v>1</v></c><c><v>2</v></c></row></sheetData></worksheet>")
        return try write("real.xlsx", zip.finished())
    }

    func testReadsWhatExcelWrites() async throws {
        let input = try excelFile()
        let workbook = try SheetFiles.read(input) { _ in }
        XCTAssertEqual(workbook.sheets.map(\.name), ["A/B", "Two"], "no hidden sheet, no chart")
        XCTAssertEqual(texts(workbook.sheets[0].rows), [
            ["Plain", "", "Rich text"], [],
            ["2026-12-24", "46380", "2026-12-24 12:00:00", "18:00:00", "36:00:00"],
            ["0.3", "TRUE", "#DIV/0!", "Plain", "=SUM(A1)", "100000000000000000000"],
        ])
        let output = try await JobRunner.run(SheetConverter(.csv), on: input)
        XCTAssertEqual(output.lastPathComponent, "real")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path).sorted(), ["A-B.csv", "Two.csv"])
        XCTAssertEqual(try String(contentsOf: output.appendingPathComponent("Two.csv"), encoding: .utf8), "1,2\r\n")
    }

    func testDates() {
        XCTAssertEqual(ExcelDate.text(1, .date, from1904: false), "1900-01-01")
        XCTAssertEqual(ExcelDate.text(61, .date, from1904: false), "1900-03-01")
        XCTAssertEqual(ExcelDate.text(0, .date, from1904: true), "1904-01-01")
        XCTAssertEqual(ExcelDate.serial("2000-02-29"), 36585)
        XCTAssertNil(ExcelDate.style(format: 170, code: "#,##0.00 [Red]"))
        XCTAssertNil(ExcelDate.style(format: 0, code: "General"))
        XCTAssertEqual(ExcelDate.style(format: 170, code: "mm:ss"), .time)
    }

    func testFilesThatCannotBeRead() async throws {
        let cases: [(String, Data, String)] = [
            ("locked.xlsx", Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1]), "password-protected"), ("broken.xlsx", Data("no zip".utf8), "Couldn't read"),
            ("empty.csv", Data(), "is empty"), ("long.csv", Data(("a," + String(repeating: "x", count: 32_768)).utf8), "Cell B1"),
        ]
        for (name, data, message) in cases {
            let input = try write(name, data)
            let converter = SheetConverter(name.hasSuffix("csv") ? .excel : .csv)
            do {
                _ = try await JobRunner.run(converter, on: input)
                XCTFail(name)
            } catch { XCTAssertTrue(error.localizedDescription.contains(message), "\(name): \(error.localizedDescription)") }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, cases.count, "nothing left behind")
    }

    // MARK: - PDF

    func testPDFHoldsEveryCell() async throws {
        // Long enough for several pages, wide enough for several across.
        var csv = (0..<40).map { "Column \($0)" }.joined(separator: ",") + "\n"
        for row in 0..<150 { csv += (0..<40).map { "r\(row)c\($0)." }.joined(separator: ",") + "\n" }
        csv += "\"" + (0..<400).map { "word\($0)." }.joined(separator: " ") + "\"\n"
        let output = try await JobRunner.run(SheetConverter(.pdf), on: write("big.csv", Data(csv.utf8)))
        let pdf = try XCTUnwrap(PDFDocument(url: output))
        let text = try XCTUnwrap(pdf.string)
        XCTAssertGreaterThan(pdf.pageCount, 6)
        for cell in ["r0c0.", "r149c39.", "r77c20.", "word0.", "word399."] { XCTAssertTrue(text.contains(cell), cell) }
        for row in stride(from: 0, to: 150, by: 7) { for column in 0..<40 { XCTAssertTrue(text.contains("r\(row)c\(column)."), "\(row),\(column)") } }
        let page = try XCTUnwrap(pdf.page(at: 1)?.string)
        XCTAssertTrue(page.contains("Column 0"), "the header is on each page")
    }
}

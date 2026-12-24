import CoreGraphics
import Foundation
import UniformTypeIdentifiers

enum SheetFiles {
    enum Kind { case csv, tsv, excel }

    static func kind(of input: InputFile) -> Kind? {
        guard !input.isDirectory else { return nil }
        switch input.url.pathExtension.lowercased() {
        case "csv": return .csv
        case "tsv", "tab": return .tsv
        case "xlsx", "xlsm": return .excel
        default: break
        }
        let type = input.contentType
        if type.conforms(to: .tabSeparatedText) { return .tsv }
        if type.conforms(to: .delimitedText) { return .csv }
        return type.identifier == "org.openxmlformats.spreadsheetml.sheet" ? .excel : nil
    }

    static func read(_ input: InputFile, progress: ProgressHandler) throws -> Workbook {
        let workbook: Workbook
        switch kind(of: input) {
        case .excel: workbook = try excel(input).read(progress: progress)
        case let kind?:
            let rows = CSV.read(try TextFile.read(input.url), isTabSeparated: kind == .tsv)
            workbook = Workbook(sheets: [.init(name: input.url.deletingPathExtension().lastPathComponent, rows: rows)])
            progress(0.5)
        case nil: throw ConversionError.unreadableInput(input.url)
        }
        guard workbook.sheets.contains(where: { $0.columnCount > 0 }) else {
            throw ConversionError.nothingToDo("\(input.url.lastPathComponent) is empty.")
        }
        return workbook
    }

    static func excel(_ input: InputFile) throws -> ExcelReader {
        // Excel wraps a workbook with a password in an old-style Office file.
        if let file = try? FileHandle(forReadingFrom: input.url), let start = try? file.read(upToCount: 4), start == Data([0xD0, 0xCF, 0x11, 0xE0]) {
            throw ConversionError.unsupported("\(input.url.lastPathComponent) is password-protected.")
        }
        return try ExcelReader(url: input.url)
    }
}

/// CSV, TSV or Excel → CSV, Excel or a PDF of the tables.
public struct SheetConverter: Converter {
    public enum Format: String, Sendable, CaseIterable {
        case excel = "xlsx", csv, pdf
    }

    public let format: Format

    public init(_ format: Format) { self.format = format }

    public var id: String { "sheet.\(format.rawValue)" }
    public var title: String {
        switch format {
        case .excel: return "Excel"
        case .csv: return "CSV"
        case .pdf: return "PDF"
        }
    }
    public var role: ConverterRole { .format }
    public var isAvailable: Bool { true }

    public func accepts(_ input: InputFile) -> Bool {
        switch SheetFiles.kind(of: input) {
        case nil: return false
        case .excel: return format != .excel
        case .csv: return format != .csv
        case .tsv: return true
        }
    }

    /// A workbook with several sheets becomes a folder with a CSV for each.
    private func sheetNames(_ input: InputFile) -> [String] {
        guard format == .csv, SheetFiles.kind(of: input) == .excel else { return [] }
        return (try? SheetFiles.excel(input).sheetNames) ?? []
    }

    public func output(for input: InputFile) -> OutputSpec {
        sheetNames(input).count > 1 ? OutputSpec(fileExtension: "", isDirectory: true) : OutputSpec(fileExtension: format.rawValue)
    }

    public func convert(_ input: InputFile, to destination: URL, options: ConversionOptions, progress: ProgressHandler) async throws {
        let workbook = try SheetFiles.read(input, progress: progress)
        try Task.checkCancellation()
        switch format {
        case .excel: try ExcelWriter.write(workbook, to: destination, progress: progress)
        case .pdf:
            let paper = Locale.current.measurementSystem == .us ? CGSize(width: 612, height: 792) : CGSize(width: 595, height: 842)
            try TablePDF.write(workbook, to: destination, paper: paper, creator: "Converter", progress: progress)
        case .csv:
            guard sheetNames(input).count > 1 else {
                try Self.write(workbook.sheets[0], to: destination)
                return
            }
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            for (sheet, name) in zip(workbook.sheets, ExcelWriter.sheetNames(workbook.sheets.map(\.name))) {
                try Task.checkCancellation()
                let file = name.hasPrefix(".") ? "_" + name : name
                try Self.write(sheet, to: destination.appendingPathComponent(file + ".csv"))
            }
        }
    }

    private static func write(_ sheet: Workbook.Sheet, to url: URL) throws {
        let text = CSV.write(sheet.rows)
        // Excel takes a CSV for old Windows text unless a byte order mark
        // says otherwise; it's only added when there are accents to lose.
        let mark = text.utf8.contains { $0 > 0x7F } ? Data([0xEF, 0xBB, 0xBF]) : Data()
        try (mark + Data(text.utf8)).write(to: url)
    }
}

public enum SheetConverters {
    public static let all: [any Converter] = SheetConverter.Format.allCases.map { SheetConverter($0) }
}

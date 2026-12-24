import CoreGraphics
import Foundation
import ImageIO

/// Draws a page without the letters that become text in Word: everything
/// else a page has, such as pictures, lines, areas and logos.
///
/// macOS can't leave text out while drawing, so this writes the page to a
/// PDF in memory, with the letters taken out of its instructions.
struct PDFPicture {
    private let page: CGPDFPage
    private let size: CGSize

    init?(_ reader: PDFPageReader) {
        var writer = Writer(edits: reader.formEdits)
        let data = writer.document(contents: Self.apply(reader.pageEdits, to: reader.contents), resources: reader.resources,
                                   size: reader.size, matrix: reader.toPage)
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider),
              let page = document.page(at: 1) else { return nil }
        self.page = page
        size = reader.size
    }

    /// `rect` of the page as PNG, or as JPEG where that's much smaller; nil
    /// when there's nothing to see, such as letters without a shape.
    func image(of rect: CGRect) -> (data: Data, isJPEG: Bool)? {
        // 200 dots per inch, less on pages so large that it adds nothing.
        let scale = min(200 / 72, 2880 / max(size.width, size.height))
        let width = max(1, Int((rect.width * scale).rounded(.up))), height = max(1, Int((rect.height * scale).rounded(.up)))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.scaleBy(x: CGFloat(width) / rect.width, y: CGFloat(height) / rect.height)
        context.translateBy(x: -rect.minX, y: rect.maxY - size.height)
        context.drawPDFPage(page)
        if let pixels = context.data?.assumingMemoryBound(to: UInt8.self) {
            let isBlank = (0..<height).allSatisfy { row in
                let line = UnsafeBufferPointer(start: pixels + row * context.bytesPerRow, count: width * 4)
                return line.indices.allSatisfy { $0 % 4 == 3 || line[$0] > 250 }
            }
            if isBlank { return nil }
        }
        guard let image = context.makeImage(), let png = Self.encode(image, "public.png") else { return nil }
        if png.count > 400_000, let jpeg = Self.encode(image, "public.jpeg"), jpeg.count < png.count / 2 { return (jpeg, true) }
        return (png, false)
    }

    private static func encode(_ image: CGImage, _ type: String) -> Data? {
        let data = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(output, image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        return CGImageDestinationFinalize(output) ? data as Data : nil
    }

    static func apply(_ edits: PDFPageReader.Edits, to bytes: [UInt8]) -> [UInt8] {
        var result: [UInt8] = [], at = 0
        result.reserveCapacity(bytes.count)
        for edit in edits where edit.range.lowerBound >= at {
            result += bytes[at..<edit.range.lowerBound]
            result += Array(edit.replacement.utf8)
            at = edit.range.upperBound
        }
        return result + bytes[at...]
    }

    static func number(_ value: CGFloat) -> String {
        guard value.isFinite else { return "0" }
        return value == value.rounded() && abs(value) < 1e9 ? String(Int(value)) : String(format: "%.6f", Double(value))
    }

    // MARK: - Writing a PDF

    private struct Writer {
        let edits: [Int: PDFPageReader.Edits]
        private var objects: [Data] = []
        private var known: [Int: Int] = [:]
        private var depth = 0

        init(edits: [Int: PDFPageReader.Edits]) { self.edits = edits }

        mutating func document(contents: [UInt8], resources: PDFDictionary?, size: CGSize, matrix m: CGAffineTransform) -> Data {
            objects = [Data(), Data(), Data(), Data()]
            let shared = resources.map { dictionary($0) } ?? "<< >>"
            let place = [m.a, m.b, m.c, m.d, m.tx, m.ty].map(PDFPicture.number).joined(separator: " ")
            objects[0] = Data("<< /Type /Catalog /Pages 2 0 R >>".utf8)
            objects[1] = Data("<< /Type /Pages /Kids [3 0 R] /Count 1 >>".utf8)
            objects[2] = Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(PDFPicture.number(size.width)) \(PDFPicture.number(size.height))] /Contents 4 0 R /Resources \(shared) >>".utf8)
            objects[3] = Self.stream("", Data("\(place) cm\n".utf8) + contents)

            var file = Data("%PDF-1.7\n".utf8), offsets: [Int] = []
            for (index, object) in objects.enumerated() {
                offsets.append(file.count)
                file += Data("\(index + 1) 0 obj\n".utf8) + object + Data("\nendobj\n".utf8)
            }
            let table = file.count
            file += Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8)
            for offset in offsets { file += Data(String(format: "%010d 00000 n \n", offset).utf8) }
            file += Data("trailer << /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(table)\n%%EOF\n".utf8)
            return file
        }

        private static func stream(_ entries: String, _ data: Data) -> Data {
            Data("<< \(entries) /Length \(data.count) >>\nstream\n".utf8) + data + Data("\nendstream".utf8)
        }

        private static func name(_ name: String) -> String {
            "/" + name.utf8.map { byte in
                (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || "-_+.*".utf8.contains(byte)
                    ? String(UnicodeScalar(byte)) : String(format: "#%02X", byte)
            }.joined()
        }

        private mutating func value(_ object: CGPDFObjectRef) -> String {
            guard depth < 60 else { return "null" }
            depth += 1
            defer { depth -= 1 }
            switch CGPDFObjectGetType(object) {
            case .boolean:
                var value: CGPDFBoolean = 0
                CGPDFObjectGetValue(object, .boolean, &value)
                return value == 0 ? "false" : "true"
            case .integer, .real: return PDFPicture.number(PDFObject.number(object) ?? 0)
            case .name: return PDFObject.name(object).map(Self.name) ?? "null"
            case .string:
                var value: CGPDFStringRef?
                guard CGPDFObjectGetValue(object, .string, &value), let value, let bytes = CGPDFStringGetBytePtr(value) else { return "()" }
                return "<" + UnsafeBufferPointer(start: bytes, count: CGPDFStringGetLength(value)).map { String(format: "%02X", $0) }.joined() + ">"
            case .array: return "[" + (PDFObject.array(object) ?? []).map { value($0) }.joined(separator: " ") + "]"
            case .dictionary: return PDFObject.dictionary(object).map { reference($0) } ?? "null"
            case .stream: return PDFObject.stream(object).map { reference($0) } ?? "null"
            default: return "null"
            }
        }

        private mutating func dictionary(_ dictionary: PDFDictionary, without: Set<String> = []) -> String {
            // These lead back to the rest of the document.
            let skipped = without.union(["Parent", "P", "StructParent", "StructParents", "Metadata", "PieceInfo", "Annots"])
            return "<< " + dictionary.keys.filter { !skipped.contains($0) }.map { key in
                "\(Self.name(key)) \(dictionary.object(key).map { value($0) } ?? "null")"
            }.joined(separator: " ") + " >>"
        }

        /// Each object once, which also ends any loop.
        private mutating func reference(_ dictionary: PDFDictionary) -> String {
            if let number = known[PDFObject.identity(dictionary.reference)] { return "\(number) 0 R" }
            let index = reserve(PDFObject.identity(dictionary.reference))
            objects[index] = Data(self.dictionary(dictionary).utf8)
            return "\(index + 1) 0 R"
        }

        private mutating func reserve(_ reference: Int) -> Int {
            objects.append(Data("null".utf8))
            known[reference] = objects.count
            return objects.count - 1
        }

        private mutating func reference(_ stream: CGPDFStreamRef) -> String {
            if let number = known[PDFObject.identity(stream)] { return "\(number) 0 R" }
            guard let details = PDFDictionary(CGPDFStreamGetDictionary(stream)) else { return "null" }
            let index = reserve(PDFObject.identity(stream))
            var format = CGPDFDataFormat.raw
            var data = CGPDFStreamCopyData(stream, &format) as Data? ?? Data()
            var without: Set<String> = ["Filter", "DecodeParms", "Length", "F", "FFilter", "FDecodeParms"], extra = ""
            switch format {
            case .jpegEncoded: extra = " /Filter /DCTDecode"
            case .JPEG2000: extra = " /Filter /JPXDecode"
            default:
                // Fax-style pictures may come back still compressed.
                let filter = details.name("Filter") ?? details.array("Filter")?.last.flatMap(PDFObject.name)
                if let filter, ["CCITTFaxDecode", "CCF", "JBIG2Decode"].contains(filter),
                   data.count != (Int(details.number("Width") ?? 0) + 7) / 8 * Int(details.number("Height") ?? 0) {
                    extra = " /Filter \(Self.name(filter))"
                    if let settings = details.dictionary("DecodeParms") ?? details.array("DecodeParms")?.last.flatMap(PDFObject.dictionary) {
                        extra += " /DecodeParms \(reference(settings))"
                    }
                }
            }
            if let edits = edits[PDFObject.identity(stream)] { data = Data(PDFPicture.apply(edits, to: [UInt8](data))) }
            without.formUnion(["OPI"])
            let entries = dictionary(details, without: without).dropFirst(2).dropLast(2)
            objects[index] = Self.stream(entries + extra, data)
            return "\(index + 1) 0 R"
        }
    }
}

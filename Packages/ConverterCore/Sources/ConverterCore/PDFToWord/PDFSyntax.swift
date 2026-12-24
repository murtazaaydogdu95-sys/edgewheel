import CoreGraphics
import Foundation

/// A value in a PDF content stream or character map.
indirect enum PDFToken {
    case number(CGFloat), name(String), string([UInt8]), array([PDFToken]), other

    var number: CGFloat? { if case .number(let value) = self { value } else { nil } }
    var name: String? { if case .name(let value) = self { value } else { nil } }
    var string: [UInt8]? { if case .string(let value) = self { value } else { nil } }
}

/// One instruction with what it works on, and where both stand in the stream.
struct PDFInstruction {
    var name: String
    var operands: [PDFToken]
    var range: Range<Int>
}

/// Splits a content stream into instructions. macOS' own scanner doesn't say
/// where an instruction stands, which is needed to take text out of a page.
struct PDFInstructions: Sequence, IteratorProtocol {
    private let bytes: [UInt8]
    private var at = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    private enum Item { case value(PDFToken), word(String), close, end }

    mutating func next() -> PDFInstruction? {
        var operands: [PDFToken] = []
        skipSpace()
        let start = at
        while true {
            switch item(depth: 0) {
            case .value(let value): operands.append(value)
            case .close: continue
            case .end: return nil
            case .word("BI"):
                skipInlineImage()
                return PDFInstruction(name: "BI", operands: [], range: start..<at)
            case .word(let word): return PDFInstruction(name: word, operands: operands, range: start..<at)
            }
        }
    }

    private static func isSpace(_ byte: UInt8) -> Bool { byte == 32 || (9...13).contains(byte) || byte == 0 }
    private static func isDelimiter(_ byte: UInt8) -> Bool { "()<>[]{}/%".utf8.contains(byte) }

    private mutating func skipSpace() {
        while at < bytes.count {
            if bytes[at] == UInt8(ascii: "%") {
                while at < bytes.count, bytes[at] != 10, bytes[at] != 13 { at += 1 }
            } else if Self.isSpace(bytes[at]) { at += 1 } else { return }
        }
    }

    private mutating func word() -> String {
        let start = at
        while at < bytes.count, !Self.isSpace(bytes[at]), !Self.isDelimiter(bytes[at]) { at += 1 }
        return String(decoding: bytes[start..<at], as: UTF8.self)
    }

    private mutating func item(depth: Int) -> Item {
        skipSpace()
        guard at < bytes.count else { return .end }
        let next = at + 1 < bytes.count ? bytes[at + 1] : 0
        switch bytes[at] {
        case UInt8(ascii: "/"):
            at += 1
            return .value(.name(Self.unescaped(word())))
        case UInt8(ascii: "("): return .value(.string(literal()))
        case UInt8(ascii: "<") where next != UInt8(ascii: "<"): return .value(.string(hexadecimal()))
        case UInt8(ascii: "["), UInt8(ascii: "<"):
            at += bytes[at] == UInt8(ascii: "<") ? 2 : 1
            let isArray = bytes[at - 1] == UInt8(ascii: "[")
            var inside: [PDFToken] = []
            guard depth < 50 else { return .end }
            loop: while true {
                switch item(depth: depth + 1) {
                case .value(let value): inside.append(value)
                case .word: inside.append(.other)
                case .close, .end: break loop
                }
            }
            return .value(isArray ? .array(inside) : .other)
        case UInt8(ascii: "]"), UInt8(ascii: "}"), UInt8(ascii: "{"), UInt8(ascii: ")"):
            at += 1
            return .close
        case UInt8(ascii: ">"):
            at += next == UInt8(ascii: ">") ? 2 : 1
            return .close
        default:
            let word = word()
            guard let first = word.utf8.first, first < 58, first != UInt8(ascii: "'"), first != UInt8(ascii: "\"") else { return .word(word) }
            // "1.2.3" and "--5" occur; other readers take what they can.
            if let value = Double(word) { return .value(.number(value)) }
            return .value(.number(strtod(word.replacingOccurrences(of: "--", with: "-"), nil)))
        }
    }

    private static func unescaped(_ name: String) -> String {
        guard name.contains("#") else { return name }
        var result: [UInt8] = [], rest = Array(name.utf8)[...]
        while let byte = rest.popFirst() {
            if byte == UInt8(ascii: "#"), rest.count >= 2, let value = UInt8(String(decoding: rest.prefix(2), as: UTF8.self), radix: 16) {
                result.append(value)
                rest = rest.dropFirst(2)
            } else { result.append(byte) }
        }
        return String(decoding: result, as: UTF8.self)
    }

    private mutating func literal() -> [UInt8] {
        var result: [UInt8] = [], depth = 1
        at += 1
        while at < bytes.count {
            let byte = bytes[at]
            at += 1
            switch byte {
            case UInt8(ascii: "("): depth += 1
            case UInt8(ascii: ")"):
                depth -= 1
                if depth == 0 { return result }
            case UInt8(ascii: "\\"):
                guard at < bytes.count else { return result }
                let escaped = bytes[at]
                at += 1
                switch escaped {
                case UInt8(ascii: "n"): result.append(10)
                case UInt8(ascii: "r"): result.append(13)
                case UInt8(ascii: "t"): result.append(9)
                case UInt8(ascii: "b"): result.append(8)
                case UInt8(ascii: "f"): result.append(12)
                case 13: if at < bytes.count, bytes[at] == 10 { at += 1 }
                case 10: break
                case 48...55:
                    var value = Int(escaped - 48)
                    for _ in 0..<2 where at < bytes.count && (48...55).contains(bytes[at]) {
                        value = value * 8 + Int(bytes[at] - 48)
                        at += 1
                    }
                    result.append(UInt8(truncatingIfNeeded: value))
                default: result.append(escaped)
                }
                continue
            default: break
            }
            result.append(byte)
        }
        return result
    }

    private mutating func hexadecimal() -> [UInt8] {
        var digits: [UInt8] = []
        at += 1
        while at < bytes.count, bytes[at] != UInt8(ascii: ">") {
            if let digit = Character(UnicodeScalar(bytes[at])).hexDigitValue { digits.append(UInt8(digit)) }
            at += 1
        }
        at += 1
        if digits.count % 2 == 1 { digits.append(0) }
        return stride(from: 0, to: digits.count, by: 2).map { digits[$0] << 4 | digits[$0 + 1] }
    }

    /// From after "BI" to after the "EI" that ends the picture's bytes.
    private mutating func skipInlineImage() {
        while at + 1 < bytes.count, !(bytes[at] == 73 && bytes[at + 1] == 68 && Self.isSpace(bytes[at - 1])) { at += 1 } // ID
        at = Swift.min(at + 3, bytes.count)
        while at + 1 < bytes.count {
            if bytes[at] == 69, bytes[at + 1] == 73, Self.isSpace(bytes[at - 1]), at + 2 == bytes.count || Self.isSpace(bytes[at + 2]) { // EI
                at += 2
                return
            }
            at += 1
        }
        at = bytes.count
    }
}

// MARK: - macOS' PDF objects

/// Swift-shaped access to a dictionary in a PDF.
struct PDFDictionary {
    let reference: CGPDFDictionaryRef

    init(_ reference: CGPDFDictionaryRef) { self.reference = reference }
    init?(_ reference: CGPDFDictionaryRef?) {
        guard let reference else { return nil }
        self.reference = reference
    }

    func object(_ key: String) -> CGPDFObjectRef? {
        var value: CGPDFObjectRef?
        return CGPDFDictionaryGetObject(reference, key, &value) ? value : nil
    }

    func number(_ key: String) -> CGFloat? {
        var value: CGPDFReal = 0
        return CGPDFDictionaryGetNumber(reference, key, &value) ? value : nil
    }

    func name(_ key: String) -> String? {
        var value: UnsafePointer<CChar>?
        return CGPDFDictionaryGetName(reference, key, &value) ? value.map { String(cString: $0) } : nil
    }

    func dictionary(_ key: String) -> PDFDictionary? {
        var value: CGPDFDictionaryRef?
        return CGPDFDictionaryGetDictionary(reference, key, &value) ? PDFDictionary(value) : nil
    }

    func stream(_ key: String) -> CGPDFStreamRef? {
        var value: CGPDFStreamRef?
        return CGPDFDictionaryGetStream(reference, key, &value) ? value : nil
    }

    func array(_ key: String) -> [CGPDFObjectRef]? { object(key).flatMap(PDFObject.array) }
    func numbers(_ key: String) -> [CGFloat]? { array(key)?.map { PDFObject.number($0) ?? 0 } }

    func matrix(_ key: String) -> CGAffineTransform? {
        guard let n = numbers(key), n.count == 6 else { return nil }
        return CGAffineTransform(a: n[0], b: n[1], c: n[2], d: n[3], tx: n[4], ty: n[5])
    }

    var keys: [String] {
        var keys: [String] = []
        CGPDFDictionaryApplyBlock(reference, { key, _, _ in
            keys.append(String(cString: key))
            return true
        }, nil)
        return keys
    }
}

enum PDFObject {
    /// An object's address, by which it can be recognised.
    static func identity(_ dictionary: CGPDFDictionaryRef) -> Int { unsafeBitCast(dictionary, to: Int.self) }
    static func identity(_ stream: CGPDFStreamRef) -> Int { unsafeBitCast(stream, to: Int.self) }

    static func number(_ object: CGPDFObjectRef) -> CGFloat? {
        var value: CGPDFReal = 0
        return CGPDFObjectGetValue(object, .real, &value) ? value : nil
    }

    static func name(_ object: CGPDFObjectRef) -> String? {
        var value: UnsafePointer<CChar>?
        return CGPDFObjectGetValue(object, .name, &value) ? value.map { String(cString: $0) } : nil
    }

    static func array(_ object: CGPDFObjectRef) -> [CGPDFObjectRef]? {
        var value: CGPDFArrayRef?
        guard CGPDFObjectGetValue(object, .array, &value), let value else { return nil }
        return (0..<CGPDFArrayGetCount(value)).compactMap { index in
            var item: CGPDFObjectRef?
            return CGPDFArrayGetObject(value, index, &item) ? item : nil
        }
    }

    static func dictionary(_ object: CGPDFObjectRef) -> PDFDictionary? {
        var value: CGPDFDictionaryRef?
        return CGPDFObjectGetValue(object, .dictionary, &value) ? PDFDictionary(value) : nil
    }

    static func stream(_ object: CGPDFObjectRef) -> CGPDFStreamRef? {
        var value: CGPDFStreamRef?
        return CGPDFObjectGetValue(object, .stream, &value) ? value : nil
    }

    static func bytes(_ stream: CGPDFStreamRef) -> [UInt8] {
        var format = CGPDFDataFormat.raw
        return (CGPDFStreamCopyData(stream, &format) as Data?).map([UInt8].init) ?? []
    }
}

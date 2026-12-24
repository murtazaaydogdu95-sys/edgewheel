import CoreGraphics
import CoreText
import Foundation

/// What a PDF's font says about its characters: which letter each code
/// stands for, how wide it is, and how the font looks.
final class PDFTextFont {
    struct Character {
        /// Nil when the PDF doesn't say which letter it is.
        var text: String?
        /// In parts of the font size.
        var width: CGFloat
        var isSingleByteSpace: Bool
        /// The code as it stands in the PDF.
        var bytes: [UInt8]
    }

    let name: String
    /// The size on the page for a font size of 1.
    private(set) var scale: CGFloat = 1
    let isBold: Bool, isItalic: Bool, isSerif: Bool, isMonospaced: Bool
    /// PDFs often keep one font in several parts, which look the same.
    var look: String { "\(name) \(isBold) \(isItalic)" }
    /// False for the rare encodings this doesn't read.
    private(set) var isSupported = true

    private let isComposite: Bool
    private var letters: [Int: String] = [:]
    private var widths: [Int: CGFloat] = [:]
    private var defaultWidth: CGFloat = 0

    init(_ font: PDFDictionary) {
        let kind = font.name("Subtype") ?? ""
        isComposite = kind == "Type0"
        let descendant = isComposite ? font.array("DescendantFonts")?.first.flatMap(PDFObject.dictionary) : nil
        let descriptor = (descendant ?? font).dictionary("FontDescriptor")

        var name = font.name("BaseFont") ?? descriptor?.name("FontName") ?? font.name("Name") ?? ""
        if let tag = name.range(of: "^/?[A-Z]{6}\\+", options: .regularExpression) { name.removeSubrange(tag) }
        self.name = name
        let flags = Int(descriptor?.number("Flags") ?? 0)
        let style = name.lowercased()
        let weight = descriptor?.number("FontWeight") ?? 0
        isBold = weight >= 600 || flags & (1 << 18) != 0
            || ["bold", "black", "heavy", "-bd", "demi"].contains { style.contains($0) }
        isItalic = flags & (1 << 6) != 0 || abs(descriptor?.number("ItalicAngle") ?? 0) > 1
            || ["italic", "oblique"].contains { style.contains($0) }
        isSerif = flags & 2 != 0 || ["times", "georgia", "serif", "garamond", "cambria", "cmr"].contains { style.contains($0) && !style.contains("sans") }
        isMonospaced = flags & 1 != 0 || ["courier", "mono", "consolas", "menlo"].contains { style.contains($0) }

        if isComposite {
            readComposite(font, descendant)
        } else {
            readSimple(font, descriptor, kind: kind, flags: flags)
        }
        if let map = font.stream("ToUnicode") { readUnicodeMap(PDFObject.bytes(map)) }
        letters = letters.mapValues(Self.plain)
    }

    func characters(_ bytes: [UInt8]) -> [Character] {
        if isComposite {
            return stride(from: 0, to: bytes.count - 1, by: 2).map { index in
                let code = Int(bytes[index]) << 8 | Int(bytes[index + 1])
                return Character(text: letters[code], width: widths[code] ?? defaultWidth, isSingleByteSpace: false, bytes: Array(bytes[index...index + 1]))
            }
        }
        return bytes.map { Character(text: letters[Int($0)], width: widths[Int($0)] ?? defaultWidth, isSingleByteSpace: $0 == 32, bytes: [$0]) }
    }

    // MARK: - Reading

    private func readComposite(_ font: PDFDictionary, _ descendant: PDFDictionary?) {
        // Other maps (for Chinese, Japanese and Korean) and vertical text.
        isSupported = font.name("Encoding") == "Identity-H"
        defaultWidth = (descendant?.number("DW") ?? 1000) / 1000
        let list = descendant?.array("W") ?? []
        var index = 0
        while index + 1 < list.count {
            guard let first = PDFObject.number(list[index]).map({ Int($0) }) else { break }
            if let each = PDFObject.array(list[index + 1]) {
                for (offset, width) in each.enumerated() { widths[first + offset] = (PDFObject.number(width) ?? 0) / 1000 }
                index += 2
            } else {
                guard index + 2 < list.count, let last = PDFObject.number(list[index + 1]).map({ Int($0) }),
                      let width = PDFObject.number(list[index + 2]), first <= last, last <= 0xFFFF else { break }
                for code in first...last { widths[code] = width / 1000 }
                index += 3
            }
        }
    }

    private func readSimple(_ font: PDFDictionary, _ descriptor: PDFDictionary?, kind: String, flags: Int) {
        let encoding = font.dictionary("Encoding")
        let base = encoding?.name("BaseEncoding") ?? font.name("Encoding")
        let isEmbedded = ["FontFile", "FontFile2", "FontFile3"].contains { descriptor?.stream($0) != nil }
        let isSymbols = ["Symbol", "ZapfDingbats", "Wingdings"].contains { name.hasPrefix($0) }
        // An embedded font of symbols without a table: the codes mean nothing.
        if kind != "Type3", !isSymbols, base != nil || !(isEmbedded && flags & 4 != 0) {
            for code in 32..<256 {
                let bytes = Data([UInt8(code)])
                switch base {
                case "WinAnsiEncoding": letters[code] = String(data: bytes, encoding: .windowsCP1252)
                case "MacRomanEncoding": letters[code] = String(data: bytes, encoding: .macOSRoman)
                default: letters[code] = code < 127 ? (Self.standard[code] ?? String(UnicodeScalar(UInt8(code)))) : Self.standard[code]
                }
            }
        }
        var code = 0
        for item in encoding?.array("Differences") ?? [] {
            if let start = PDFObject.number(item) { code = Int(start) } else if let glyph = PDFObject.name(item) {
                letters[code] = Self.letter(glyph: glyph)
                code += 1
            }
        }

        var unit: CGFloat = 0.001
        if kind == "Type3", let matrix = font.matrix("FontMatrix") {
            unit = abs(matrix.a)
            scale = max(abs(matrix.d), 1e-6) * 1000
        }
        defaultWidth = (descriptor?.number("MissingWidth") ?? 0) * unit
        if let list = font.numbers("Widths") {
            let first = Int(font.number("FirstChar") ?? 0)
            for (index, width) in list.enumerated() { widths[first + index] = width * unit }
        } else {
            // One of the fourteen fonts every reader has.
            let own = CTFontCreateWithName(name as CFString, 1000, nil)
            for (code, letter) in letters { widths[code] = PDFFontMatch.width(of: letter, in: own) / 1000 }
        }
    }

    private func readUnicodeMap(_ bytes: [UInt8]) {
        func code(_ bytes: [UInt8]) -> Int { bytes.suffix(4).reduce(0) { $0 << 8 | Int($1) } }
        func text(_ bytes: [UInt8]) -> String {
            bytes.count == 1 ? String(UnicodeScalar(bytes[0])) : String(decoding: stride(from: 0, to: bytes.count - 1, by: 2)
                .map { UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]) }, as: UTF16.self)
        }
        for instruction in PDFInstructions(bytes) {
            let items = instruction.operands
            if instruction.name == "endbfchar" {
                for index in stride(from: 0, to: items.count - 1, by: 2) {
                    if let from = items[index].string, let to = items[index + 1].string { set(code(from), text(to)) }
                }
            } else if instruction.name == "endbfrange" {
                for index in stride(from: 0, to: items.count - 2, by: 3) {
                    guard let first = items[index].string.map(code), let last = items[index + 1].string.map(code),
                          first <= last, last <= 0xFFFF else { continue }
                    if case .array(let each) = items[index + 2] {
                        for (offset, item) in each.prefix(last - first + 1).enumerated() {
                            if let to = item.string { set(first + offset, text(to)) }
                        }
                    } else if let to = items[index + 2].string {
                        var units = Array(text(to).unicodeScalars)
                        guard let start = units.popLast() else { continue }
                        for offset in 0...(last - first) {
                            guard let scalar = UnicodeScalar(start.value + UInt32(offset)) else { continue }
                            var letter = String.UnicodeScalarView(units)
                            letter.append(scalar)
                            set(first + offset, String(letter))
                        }
                    }
                }
            }
        }
    }

    private func set(_ code: Int, _ text: String) {
        // Symbol fonts keep their signs in Unicode's private area.
        let signs: [String: String] = ["\u{F0B7}": "•", "\u{F0A7}": "▪", "\u{F0D8}": "➢", "\u{F0FC}": "✓", "\u{F06F}": "o", "\u{F020}": " "]
        if let sign = signs[text] { letters[code] = sign; return }
        // Line ends and tabs have no shape: nothing to draw, nothing to read.
        if !text.isEmpty, text.unicodeScalars.allSatisfy({ $0.value < 32 || $0.value == 0x2028 || $0.value == 0x2029 }) { letters[code] = " "; return }
        let isReadable = !text.isEmpty && text.unicodeScalars.allSatisfy {
            $0.value != 0xFFFD && $0.properties.generalCategory != .privateUse && ($0.value >= 32 || $0.value == 9)
        }
        letters[code] = isReadable ? text : nil
    }

    /// Joined letters ("ﬁ") as separate ones, and signs for the parts of
    /// Chinese characters as the characters themselves, so words can be found.
    private static func plain(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { (0xFB00...0xFB06).contains($0.value) || (0x2E80...0x2FDF).contains($0.value) }) else { return text }
        return String(text.map { radicals[$0] ?? $0 }).precomposedStringWithCompatibilityMapping
    }

    // MARK: - Tables

    /// The ones Unicode itself has no plain form for.
    private static let radicals: [Swift.Character: Swift.Character] = [
        "\u{2E9F}": "母", "\u{2EA0}": "民", "\u{2EC1}": "虎", "\u{2EC4}": "西", "\u{2EC5}": "见", "\u{2EC6}": "角", "\u{2ECB}": "车", "\u{2ED3}": "长",
        "\u{2ED8}": "青", "\u{2EDA}": "页", "\u{2EDB}": "风", "\u{2EDC}": "飞", "\u{2EDD}": "食", "\u{2EE2}": "马", "\u{2EE3}": "骨", "\u{2EE5}": "鱼",
        "\u{2EE6}": "鸟", "\u{2EE8}": "麦", "\u{2EE9}": "黄", "\u{2EEC}": "齐", "\u{2EEE}": "齿", "\u{2EF0}": "龙", "\u{2EF3}": "龟"]

    /// Where Adobe's standard encoding differs from ASCII.
    private static let standard: [Int: String] = [
        0x27: "’", 0x60: "‘", 0xA1: "¡", 0xA2: "¢", 0xA3: "£", 0xA5: "¥", 0xA7: "§", 0xA9: "'", 0xAA: "“", 0xAB: "«", 0xAC: "‹", 0xAD: "›",
        0xAE: "fi", 0xAF: "fl", 0xB1: "–", 0xB2: "†", 0xB3: "‡", 0xB4: "·", 0xB6: "¶", 0xB7: "•", 0xB8: "‚", 0xB9: "„", 0xBA: "”", 0xBB: "»",
        0xBC: "…", 0xBD: "‰", 0xBF: "¿", 0xD0: "—", 0xE1: "Æ", 0xE8: "Ł", 0xE9: "Ø", 0xEA: "Œ", 0xF1: "æ", 0xF5: "ı", 0xF8: "ł", 0xF9: "ø",
        0xFA: "œ", 0xFB: "ß"]

    /// Adobe's names for letters ("eacute"), as this Mac's own fonts have them.
    private static let glyphNames: [String: String] = {
        var names = ["ff": "ff", "fi": "fi", "fl": "fl", "ffi": "ffi", "ffl": "ffl", "f_f": "ff", "f_i": "fi", "f_l": "fl", "f_f_i": "ffi",
                     "nbspace": " ", "space": " ", "Euro": "€", "bullet": "•", "arrowright": "→", "minus": "−"]
        for family in ["Times-Roman", "Helvetica", "Symbol"] {
            let font = CTFontCopyGraphicsFont(CTFontCreateWithName(family as CFString, 12, nil), nil)
            let text = CTFontCreateWithName(family as CFString, 12, nil)
            for range in [0x20...0x24F, 0x2B0...0x2DD, 0x370...0x45F, 0x2010...0x2044, 0x20A0...0x20BF, 0x2100...0x22FF] as [ClosedRange<UInt16>] {
                for unit in range {
                    var character = unit, glyph = CGGlyph(0)
                    guard CTFontGetGlyphsForCharacters(text, &character, &glyph, 1), let name = font.name(for: glyph) as String?,
                          let scalar = UnicodeScalar(unit), names[name] == nil else { continue }
                    names[name] = String(scalar)
                }
            }
        }
        return names
    }()

    private static func letter(glyph: String) -> String? {
        if let known = glyphNames[glyph] { return known }
        let base = glyph.split(separator: ".", omittingEmptySubsequences: false).first.map(String.init) ?? glyph
        if let known = glyphNames[base] { return known }
        for prefix in ["uni", "u"] where base.hasPrefix(prefix) && base.count >= prefix.count + 4 {
            if let value = UInt32(base.dropFirst(prefix.count).prefix(prefix == "uni" ? 4 : 6), radix: 16), let scalar = UnicodeScalar(value) {
                return String(scalar)
            }
        }
        return nil
    }
}

/// The font a Word file should name for a font in a PDF.
struct PDFFontMatch {
    let family: String
    /// To measure with; nil when this Mac doesn't have the font itself.
    let measure: CTFont?
    /// The PDF's own font, so its letters are as wide as in the PDF.
    let isExact: Bool

    init(_ font: PDFTextFont) {
        if let own = Self.installed(font.name) {
            (family, measure, isExact) = (own.family, own.font, true)
            return
        }
        // Word brings these itself, also where macOS doesn't have them.
        let compact = font.name.replacingOccurrences(of: " ", with: "").lowercased()
        let office = ["Calibri Light", "Calibri", "Cambria", "Candara", "Consolas", "Constantia", "Corbel", "Aptos Display", "Aptos", "Segoe UI",
                      "Franklin Gothic Book", "Century Gothic", "Garamond", "Book Antiqua", "Tw Cen MT", "Gill Sans MT"]
        if let known = office.first(where: { compact.hasPrefix($0.replacingOccurrences(of: " ", with: "").lowercased()) }) {
            (family, measure, isExact) = (known, nil, true)
            return
        }
        let similar = font.isMonospaced ? "Courier New" : font.isSerif ? "Times New Roman" : "Arial"
        var traits = CTFontSymbolicTraits()
        if font.isBold { traits.insert(.traitBold) }
        if font.isItalic { traits.insert(.traitItalic) }
        let plain = CTFontCreateWithName(similar as CFString, 1000, nil)
        (family, measure, isExact) = (similar, CTFontCreateCopyWithSymbolicTraits(plain, 1000, nil, traits, [.traitBold, .traitItalic]) ?? plain, false)
    }

    /// Only a font that really has this name; macOS otherwise gives another.
    private static func installed(_ name: String) -> (family: String, font: CTFont)? {
        guard !name.isEmpty, !name.hasPrefix(".") else { return nil }
        let family = name.replacingOccurrences(of: "[-,].*$", with: "", options: .regularExpression)
        for (key, value) in [(kCTFontNameAttribute, name), (kCTFontFamilyNameAttribute, family)] {
            let wanted = CTFontDescriptorCreateWithAttributes([key: value] as CFDictionary)
            guard let found = CTFontDescriptorCreateMatchingFontDescriptor(wanted, NSSet(object: key)) else { continue }
            let font = CTFontCreateWithFontDescriptor(found, 1000, nil)
            let foundFamily = CTFontCopyFamilyName(font) as String
            if !foundFamily.hasPrefix(".") { return (foundFamily, font) }
        }
        return nil
    }

    static func width(of text: String, in font: CTFont) -> CGFloat {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font]))
        return CTLineGetTypographicBounds(line, nil, nil, nil)
    }
}

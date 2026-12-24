import CoreGraphics
import Foundation

/// Reads what a PDF page draws: every letter with its exact place, font and
/// colour, and where the lines, areas and pictures are. PDFKit's own text
/// isn't enough: it breaks words that the PDF places letter by letter, and
/// says nothing about pictures.
///
/// Places are in points from the page's top left, y down, on the page as a
/// reader sees it (turned and cropped).
final class PDFPageReader {
    struct Glyph {
        var text: String
        var x: CGFloat
        var baseline: CGFloat
        var width: CGFloat
        var size: CGFloat
        var font: PDFTextFont
        var color: PDFColor
        var isBlank: Bool
    }

    /// Something drawn that isn't text.
    struct Mark {
        enum Kind { case fill, stroke, image, text }
        var kind: Kind
        var rect: CGRect
        var color: PDFColor?
    }

    /// A piece of a content stream and what takes its place, so the page can
    /// be drawn without the letters that become text in Word.
    typealias Edits = [(range: Range<Int>, replacement: String)]

    private(set) var glyphs: [Glyph] = []
    private(set) var marks: [Mark] = []
    /// Letters drawn invisibly: the text layer that scanners add.
    private(set) var hidden: [Glyph] = []
    /// Letters and digits found anywhere, also the ones left in the picture.
    private(set) var letterCount = 0
    private(set) var contents: [UInt8] = []
    private(set) var pageEdits: Edits = []
    private(set) var formEdits: [Int: Edits] = [:]
    let size: CGSize
    /// From the PDF's own coordinates to `size`'s, but still y up.
    let toPage: CGAffineTransform
    let resources: PDFDictionary?

    private struct State {
        var matrix = CGAffineTransform.identity
        var fill = PDFColor.black, stroke = PDFColor.black
        var fillComponents = 1, strokeComponents = 1
        var fillIsTint = false, strokeIsTint = false
        var fillAlpha: CGFloat = 1, strokeAlpha: CGFloat = 1
        var lineWidth: CGFloat = 1
        var clip: CGRect
        var font: PDFTextFont?
        var fontSize: CGFloat = 0
        var characterSpace: CGFloat = 0, wordSpace: CGFloat = 0, stretch: CGFloat = 1, leading: CGFloat = 0, rise: CGFloat = 0
        var mode = 0
    }

    private var state: State
    private var stack: [State] = []
    private var fonts: [Int: PDFTextFont] = [:]
    private var depth = 0

    init?(_ page: CGPDFPage, scale: CGFloat = 1) {
        let box = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox))
        guard !box.isEmpty, box.width.isFinite, box.height.isFinite else { return nil }
        let turn = ((page.rotationAngle % 360) + 360) % 360
        var matrix = CGAffineTransform(translationX: -box.minX, y: -box.minY)
        switch turn {
        case 90: matrix = matrix.concatenating(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: box.width))
        case 180: matrix = matrix.concatenating(CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: box.width, ty: box.height))
        case 270: matrix = matrix.concatenating(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: box.height, ty: 0))
        default: break
        }
        toPage = matrix.concatenating(CGAffineTransform(scaleX: scale, y: scale))
        let upright = turn % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
        size = CGSize(width: upright.width * scale, height: upright.height * scale)
        state = State(clip: CGRect(origin: .zero, size: size))
        state.matrix = toPage

        var dictionary = page.dictionary.map(PDFDictionary.init)
        var found: PDFDictionary?
        for _ in 0..<50 where found == nil {
            found = dictionary?.dictionary("Resources")
            dictionary = dictionary?.dictionary("Parent")
        }
        resources = found

        for part in Self.contentStreams(page) { contents += PDFObject.bytes(part) + [10] }
        pageEdits = read(contents, resources)
    }

    private static func contentStreams(_ page: CGPDFPage) -> [CGPDFStreamRef] {
        guard let page = page.dictionary.map(PDFDictionary.init) else { return [] }
        return page.stream("Contents").map { [$0] } ?? page.array("Contents")?.compactMap(PDFObject.stream) ?? []
    }

    // MARK: - Instructions

    private func read(_ bytes: [UInt8], _ resources: PDFDictionary?) -> Edits {
        var edits: Edits = []
        var textMatrix = CGAffineTransform.identity, lineMatrix = CGAffineTransform.identity
        var path = CGRect.null, point = CGPoint.zero
        var pendingClip = false, clippedText = false
        let bottom = stack.count

        func add(_ x: CGFloat, _ y: CGFloat) {
            point = CGPoint(x: x, y: y)
            let place = point.applying(state.matrix)
            path = path.union(CGRect(x: place.x, y: place.y, width: 0, height: 0))
        }
        func finishPath() {
            if pendingClip { state.clip = path.isNull ? .zero : state.clip.intersection(path) }
            pendingClip = false
            path = .null
        }
        func moveLine(_ x: CGFloat, _ y: CGFloat) {
            lineMatrix = CGAffineTransform(translationX: x, y: y).concatenating(lineMatrix)
            textMatrix = lineMatrix
        }

        for instruction in PDFInstructions(bytes) {
            let n = instruction.operands.map { $0.number ?? 0 }
            switch instruction.name {
            case "q": if stack.count < 1000 { stack.append(state) }
            case "Q": if stack.count > bottom { state = stack.removeLast() }
            case "cm" where n.count == 6:
                state.matrix = CGAffineTransform(a: n[0], b: n[1], c: n[2], d: n[3], tx: n[4], ty: n[5]).concatenating(state.matrix)
            case "w" where n.count == 1: state.lineWidth = n[0]
            case "gs":
                guard let settings = instruction.operands.first?.name.flatMap({ resources?.dictionary("ExtGState")?.dictionary($0) }) else { break }
                if let alpha = settings.number("ca") { state.fillAlpha = alpha }
                if let alpha = settings.number("CA") { state.strokeAlpha = alpha }
                if let width = settings.number("LW") { state.lineWidth = width }
                if let list = settings.array("Font"), list.count == 2, let font = PDFObject.dictionary(list[0]) {
                    state.font = self.font(font)
                    state.fontSize = PDFObject.number(list[1]) ?? state.fontSize
                }

            // Colours
            case "g", "rg", "k": (state.fill, state.fillComponents, state.fillIsTint) = (PDFColor(n), n.count, false)
            case "G", "RG", "K": (state.stroke, state.strokeComponents, state.strokeIsTint) = (PDFColor(n), n.count, false)
            case "cs":
                state.fillIsTint = isTint(instruction.operands.first?.name, resources)
                state.fill = .black
            case "CS":
                state.strokeIsTint = isTint(instruction.operands.first?.name, resources)
                state.stroke = .black
            case "sc", "scn": state.fill = color(instruction.operands, tint: state.fillIsTint)
            case "SC", "SCN": state.stroke = color(instruction.operands, tint: state.strokeIsTint)

            // Paths: only how far they reach
            case "m" where n.count == 2, "l" where n.count == 2: add(n[0], n[1])
            case "c" where n.count == 6, "v" where n.count == 4, "y" where n.count == 4:
                for index in stride(from: 0, to: n.count, by: 2) { add(n[index], n[index + 1]) }
            case "re" where n.count == 4:
                for (x, y) in [(0, 0), (n[2], 0), (n[2], n[3]), (0, n[3])] as [(CGFloat, CGFloat)] { add(n[0] + x, n[1] + y) }
            case "W", "W*": pendingClip = true
            case "n": finishPath()
            case "f", "F", "f*", "b", "b*", "B", "B*", "s", "S":
                if !["s", "S"].contains(instruction.name), state.fillAlpha > 0.01 { mark(.fill, path, state.fill) }
                if !["f", "F", "f*"].contains(instruction.name), state.strokeAlpha > 0.01, !path.isNull {
                    let scale = abs(state.matrix.a * state.matrix.d - state.matrix.b * state.matrix.c).squareRoot()
                    let width = max(state.lineWidth * scale, 0.25) / 2
                    mark(.stroke, path.insetBy(dx: -width, dy: -width), state.stroke)
                }
                finishPath()
            case "sh": mark(.image, state.clip, nil)
            case "BI": mark(.image, CGRect(x: 0, y: 0, width: 1, height: 1).applying(state.matrix), nil)
            case "Do":
                guard let name = instruction.operands.first?.name, let object = resources?.dictionary("XObject")?.stream(name),
                      let details = PDFDictionary(CGPDFStreamGetDictionary(object)) else { break }
                if details.name("Subtype") == "Form" {
                    form(object, details, resources)
                } else if state.fillAlpha > 0.01 {
                    mark(.image, CGRect(x: 0, y: 0, width: 1, height: 1).applying(state.matrix), nil)
                }

            // Text
            case "BT": (textMatrix, lineMatrix) = (.identity, .identity)
            case "ET":
                // Letters that cut out a shape: without them, nothing shows.
                if clippedText { edits.append((instruction.range, " ET 0 0 0 0 re W n ")) }
                clippedText = false
            case "Tf":
                if let name = instruction.operands.first?.name, let font = resources?.dictionary("Font")?.dictionary(name) {
                    state.font = self.font(font)
                }
                state.fontSize = n.last ?? 0
            case "Tc" where n.count == 1: state.characterSpace = n[0]
            case "Tw" where n.count == 1: state.wordSpace = n[0]
            case "Tz" where n.count == 1: state.stretch = n[0] / 100
            case "TL" where n.count == 1: state.leading = n[0]
            case "Ts" where n.count == 1: state.rise = n[0]
            case "Tr" where n.count == 1: state.mode = Int(n[0])
            case "Td" where n.count == 2: moveLine(n[0], n[1])
            case "TD" where n.count == 2:
                state.leading = -n[1]
                moveLine(n[0], n[1])
            case "Tm" where n.count == 6:
                lineMatrix = CGAffineTransform(a: n[0], b: n[1], c: n[2], d: n[3], tx: n[4], ty: n[5])
                textMatrix = lineMatrix
            case "T*": moveLine(0, -state.leading)
            case "Tj", "TJ", "'", "\"":
                var before = ""
                if instruction.name == "\"", n.count == 3 {
                    (state.wordSpace, state.characterSpace) = (n[0], n[1])
                    before = "\(n[0]) Tw \(n[1]) Tc "
                }
                if instruction.name == "'" || instruction.name == "\"" {
                    moveLine(0, -state.leading)
                    before += "T* "
                }
                guard let last = instruction.operands.last else { break }
                let parts: [PDFToken] = if case .array(let items) = last { items } else { [last] }
                let (advance, rest) = show(parts, textMatrix)
                textMatrix = CGAffineTransform(translationX: advance, y: 0).concatenating(textMatrix)
                if let rest {
                    edits.append((instruction.range, " \(before)[\(rest)] TJ "))
                    if state.mode >= 4 { clippedText = true }
                }
            default: break
            }
        }
        if stack.count > bottom {
            state = stack[bottom]
            stack.removeSubrange(bottom...)
        }
        return edits
    }

    private func form(_ stream: CGPDFStreamRef, _ details: PDFDictionary, _ inherited: PDFDictionary?) {
        guard depth < 12 else { return }
        depth += 1
        let before = state
        if let matrix = details.matrix("Matrix") { state.matrix = matrix.concatenating(state.matrix) }
        if let box = details.numbers("BBox"), box.count == 4 {
            let rect = CGRect(x: min(box[0], box[2]), y: min(box[1], box[3]), width: abs(box[2] - box[0]), height: abs(box[3] - box[1]))
            state.clip = state.clip.intersection(rect.applying(state.matrix))
        }
        formEdits[PDFObject.identity(stream)] = read(PDFObject.bytes(stream), details.dictionary("Resources") ?? inherited)
        state = before
        depth -= 1
    }

    // MARK: - Drawing

    private func flipped(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: size.height - rect.maxY, width: rect.width, height: rect.height)
    }

    private func mark(_ kind: Mark.Kind, _ rect: CGRect, _ color: PDFColor?) {
        guard !rect.isNull, !state.clip.isNull else { return }
        // A hairline has no area of its own, so widen it a little.
        let visible = rect.insetBy(dx: rect.width < 0.2 ? -0.1 : 0, dy: rect.height < 0.2 ? -0.1 : 0).intersection(state.clip)
        guard !visible.isNull, visible.width > 0, visible.height > 0 else { return }
        marks.append(Mark(kind: kind, rect: flipped(visible), color: color))
    }

    private func isTint(_ name: String?, _ resources: PDFDictionary?) -> Bool {
        guard let name, let space = resources?.dictionary("ColorSpace")?.array(name)?.first.flatMap(PDFObject.name) else { return false }
        return space == "Separation" || space == "DeviceN"
    }

    private func color(_ operands: [PDFToken], tint: Bool) -> PDFColor {
        let n = operands.compactMap(\.number)
        // An amount of ink: 1 is dark, whatever the ink.
        if tint { return PDFColor([1 - min(1, n.max() ?? 1)]) }
        return PDFColor(n)
    }

    // MARK: - Letters

    private func font(_ dictionary: PDFDictionary) -> PDFTextFont {
        if let known = fonts[PDFObject.identity(dictionary.reference)] { return known }
        let font = PDFTextFont(dictionary)
        fonts[PDFObject.identity(dictionary.reference)] = font
        return font
    }

    /// How far the text moves on, and what's still to draw once its letters
    /// are taken as text: only moves, so that what follows on the line stays
    /// where it is, and letters that aren't known. Nil leaves all as it is,
    /// which is for slanted and turned text.
    private func show(_ parts: [PDFToken], _ textMatrix: CGAffineTransform) -> (advance: CGFloat, rest: String?) {
        guard let font = state.font else { return (0, nil) }
        let place = textMatrix.concatenating(state.matrix)
        var found: [Glyph] = [], unknown: [Glyph] = [], advance: CGFloat = 0, rest = "", move: CGFloat = 0
        let size = abs(state.fontSize) * hypot(place.c, place.d) * font.scale
        let across = hypot(place.a, place.b)

        let unit = state.fontSize * state.stretch / 1000
        func takeMove() {
            if move != 0, unit != 0 { rest += " \(PDFPicture.number(-move / unit)) " }
            move = 0
        }
        for part in parts {
            if let shift = part.number {
                advance -= shift * unit
                move -= shift * unit
                continue
            }
            for character in font.characters(part.string ?? []) {
                let width = character.width * state.fontSize
                let origin = CGPoint(x: advance, y: state.rise).applying(place)
                let isBlank = character.text?.allSatisfy(\.isWhitespace) ?? (width == 0)
                letterCount += character.text?.filter { $0.isLetter || $0.isNumber }.count ?? 0
                let glyph = Glyph(text: character.text ?? "", x: origin.x, baseline: self.size.height - origin.y,
                                   width: abs(width * state.stretch) * across, size: size, font: font, color: state.fill, isBlank: isBlank)
                let step = (width + state.characterSpace + (character.isSingleByteSpace ? state.wordSpace : 0)) * state.stretch
                advance += step
                if character.text == nil, !isBlank {
                    unknown.append(glyph)
                    takeMove()
                    rest += "<" + character.bytes.map { String(format: "%02X", $0) }.joined() + ">"
                } else {
                    found.append(glyph)
                    move += step
                }
            }
        }
        // Outside the page, or cut away: a reader doesn't see it either.
        let page = flipped(state.clip).insetBy(dx: -1, dy: -1)
        takeMove()
        let isVisible = { (glyph: Glyph) in page.contains(CGPoint(x: glyph.x + glyph.width / 2, y: glyph.baseline - 0.25 * glyph.size)) }

        let isUpright = place.a * state.fontSize > 0 && place.d * state.fontSize > 0
            && abs(place.b) < 0.02 * across && abs(place.c) < 0.4 * abs(place.d) && size > 0.5
        if state.mode == 3 || state.fillAlpha <= 0.01 {
            if isUpright { hidden += found.filter(isVisible) }
            return (advance, rest)
        }
        let isText = isUpright && font.isSupported
        for glyph in isText ? unknown : found + unknown where !glyph.isBlank && isVisible(glyph) {
            let reach = max(glyph.size, glyph.width)
            marks.append(Mark(kind: .text, rect: isUpright
                ? CGRect(x: glyph.x, y: glyph.baseline - glyph.size, width: glyph.width, height: 1.25 * glyph.size)
                : CGRect(x: glyph.x - reach, y: glyph.baseline - reach, width: 2 * reach, height: 2 * reach), color: nil))
        }
        guard isText else { return (advance, nil) }
        glyphs += found.filter(isVisible)
        return (advance, rest)
    }
}

/// A colour as 8-bit red, green and blue.
struct PDFColor: Hashable {
    var red: UInt8, green: UInt8, blue: UInt8
    static let black = PDFColor([0])

    /// One number is grey, three are RGB, four CMYK.
    init(_ n: [CGFloat]) {
        func byte(_ value: CGFloat) -> UInt8 { UInt8(max(0, min(1, value.isFinite ? value : 0)) * 255 + 0.5) }
        switch n.count {
        case 1: (red, green, blue) = (byte(n[0]), byte(n[0]), byte(n[0]))
        case 3: (red, green, blue) = (byte(n[0]), byte(n[1]), byte(n[2]))
        case 4: (red, green, blue) = (byte((1 - n[0]) * (1 - n[3])), byte((1 - n[1]) * (1 - n[3])), byte((1 - n[2]) * (1 - n[3])))
        default: (red, green, blue) = (0, 0, 0)
        }
    }

    var isWhite: Bool { min(red, green, blue) >= 252 }
    var hex: String { String(format: "%02X%02X%02X", red, green, blue) }
}

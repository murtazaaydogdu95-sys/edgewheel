import CoreGraphics
import CoreText
import Foundation

/// Text as it goes into the Word file.
struct WordRun {
    struct Style: Hashable {
        var family = "Arial"
        var size: CGFloat = 12
        var isBold = false, isItalic = false, isUnderlined = false, isStruck = false, isRaised = false, isLowered = false
        var color = PDFColor.black
        /// Extra room between letters, in points; also makes a font that
        /// stands in for another as wide as the PDF's own.
        var spacing: CGFloat = 0
    }
    var text: String
    var style: Style
}

struct WordParagraph {
    enum Alignment: String { case left, center, right, both }
    var runs: [WordRun]
    var alignment = Alignment.left
    /// Room left of the text, and how much less the first line has.
    var indent: CGFloat = 0, hanging: CGFloat = 0
    /// Room above, and the distance from line to line.
    var before: CGFloat = 0, pitch: CGFloat = 14
}

/// One PDF page, ready to be written.
struct WordPage {
    struct Picture {
        var rect: CGRect
        var data: Data
        var isJPEG: Bool
    }
    struct Box {
        var rect: CGRect
        var paragraphs: [WordParagraph]
        /// One line stays one line when its text is changed.
        var isSingleLine: Bool
    }
    enum Item { case paragraph(WordParagraph, top: CGFloat, bottom: CGFloat, minX: CGFloat, maxX: CGFloat), picture(Picture) }
    enum Content {
        /// An ordinary page of text, with pictures between the paragraphs.
        case flow([Item])
        /// Text beside text or on top of drawings: everything keeps its place.
        case fixed([Picture], [Box])
    }
    var size: CGSize
    var content: Content
}

/// Turns loose letters into lines, columns and paragraphs.
struct PDFLayout {
    struct Line {
        var runs: [WordRun]
        var minX: CGFloat, maxX: CGFloat, baseline: CGFloat
        var size: CGFloat
        var text: String { runs.map(\.text).joined() }
        var ink: CGRect { CGRect(x: minX, y: baseline - 0.72 * size, width: maxX - minX, height: 0.9 * size) }
        var top: CGFloat { baseline - size }
        var bottom: CGFloat { baseline + Self.descent * size }
        /// Room under the baseline, as Word's usual fonts have it.
        static let descent: CGFloat = 0.21
    }

    let size: CGSize
    private var lines: [Line] = []
    private var marks: [PDFPageReader.Mark]

    // MARK: - Lines

    init(_ reader: PDFPageReader, useHidden: Bool = false) {
        size = reader.size
        marks = useHidden ? [] : reader.marks.filter { !($0.kind != .image && $0.kind != .text && $0.color?.isWhite == true) }
        var glyphs = useHidden ? reader.hidden : reader.glyphs
        if useHidden { for index in glyphs.indices { glyphs[index].color = .black } }

        let fonts = Self.styles(for: glyphs)
        for row in Self.rows(glyphs) {
            for piece in pieces(row) {
                if let line = line(piece, fonts) { lines.append(line) }
            }
        }
        takeBullets()
        lines.sort { abs($0.baseline - $1.baseline) > 1 ? $0.baseline < $1.baseline : $0.minX < $1.minX }
    }

    /// Browsers and slides draw the dots of a list as small shapes.
    private mutating func takeBullets() {
        for (index, mark) in marks.enumerated().reversed() where mark.kind == .fill || mark.kind == .stroke {
            let rect = mark.rect
            guard max(rect.width, rect.height) < 8, abs(rect.width - rect.height) < 0.25 * rect.width else { continue }
            guard let at = lines.firstIndex(where: { line in
                let distance = line.minX - rect.maxX
                return max(rect.width, rect.height) < 0.6 * line.size && rect.width > 0.15 * line.size
                    && distance > 0.1 * line.size && distance < 1.6 * line.size
                    && abs(rect.midY - (line.baseline - 0.33 * line.size)) < 0.2 * line.size
            }), var style = lines[at].runs.first?.style else { continue }
            guard !PDFPageText.startsListItem(lines[at].text) else { continue }
            (style.isBold, style.isItalic, style.isUnderlined, style.isStruck) = (false, false, false, false)
            if let color = mark.color { style.color = color }
            lines[at].runs.insert(WordRun(text: "• ", style: style), at: 0)
            lines[at].minX = rect.minX
            // Lying on a drawing it is part of that picture as well, so the
            // text only takes over a dot that stands by itself.
            marks.remove(at: index)
        }
    }

    private typealias Glyph = PDFPageReader.Glyph

    /// Word's font for each of the PDF's, and the room between letters (as a
    /// part of the size) with which lines keep their length.
    private static func styles(for glyphs: [Glyph]) -> [String: (style: WordRun.Style, spacing: CGFloat)] {
        var result: [String: (style: WordRun.Style, spacing: CGFloat)] = [:]
        for (id, used) in Dictionary(grouping: glyphs, by: \.font.look) {
            let font = used[0].font, match = PDFFontMatch(font)
            var spacing: CGFloat = 0
            let style = WordRun.Style(family: match.family, isBold: font.isBold, isItalic: font.isItalic)
            if !match.isExact, let measure = match.measure {
                let letters = used.filter { !$0.isBlank }.prefix(2000)
                let wanted = letters.reduce(0) { $0 + $1.width / max($1.size, 0.1) }
                let own = PDFFontMatch.width(of: letters.map(\.text).joined(), in: measure) / 1000
                if wanted > 0, own > 0 { spacing = min(0.2, max(-0.12, (wanted - own) / CGFloat(letters.count))) }
            }
            result[id] = (style, spacing)
        }
        return result
    }

    /// Letters on the same line, whatever order the PDF draws them in.
    private static func rows(_ glyphs: [Glyph]) -> [[Glyph]] {
        var rows: [(baseline: CGFloat, size: CGFloat, glyphs: [Glyph])] = []
        for glyph in glyphs where !glyph.text.isEmpty {
            let near = rows.indices.reversed().first {
                // Raised and lowered letters belong to the line too.
                abs(rows[$0].baseline - glyph.baseline) <= 0.45 * min(rows[$0].size, glyph.size)
                    || (abs(rows[$0].baseline - glyph.baseline) <= 0.6 * min(rows[$0].size, glyph.size)
                        && min(rows[$0].size, glyph.size) < 0.9 * max(rows[$0].size, glyph.size)
                        && abs((rows[$0].glyphs.last.map { $0.x + $0.width } ?? 0) - glyph.x) < glyph.size)
            }
            if let near {
                rows[near].glyphs.append(glyph)
                if glyph.size > 1.1 * rows[near].size { (rows[near].baseline, rows[near].size) = (glyph.baseline, glyph.size) }
            } else {
                rows.append((glyph.baseline, glyph.size, [glyph]))
            }
        }
        return rows.map { row in
            row.glyphs.enumerated().sorted { ($0.element.x, $0.offset) < ($1.element.x, $1.offset) }.map(\.element)
        }
    }

    /// Splits a row where columns, cells or cards are apart.
    private func pieces(_ row: [Glyph]) -> [[Glyph]] {
        var pieces: [[Glyph]] = [], piece: [Glyph] = [], blanks: [Glyph] = []
        // The sides of cards and cells: text never runs on across those.
        let sides = marks.filter { $0.kind != .text && $0.rect.height > 0.9 * (row.first?.size ?? 0) }
        // Widely spaced letters aren't columns.
        let gaps = zip(row, row.dropFirst()).map { $1.x - $0.x - $0.width }.sorted()
        let usual = gaps.isEmpty ? 0 : max(0, min(gaps[gaps.count / 2], 0.6 * row[0].size))
        for glyph in row {
            if glyph.isBlank { blanks.append(glyph); continue }
            // A space that the next letter covers marks where a word may be
            // broken; a reader sees no space there.
            blanks.removeAll { $0.width > 0 && $0.x + 0.5 * $0.width > glyph.x }
            if let last = piece.last {
                // Drawn twice in the same place to look bold.
                if last.text == glyph.text, abs(last.x - glyph.x) < 0.12 * glyph.size { continue }
                let gap = glyph.x - (last.x + last.width)
                let marker = piece.map(\.text).joined()
                let isDivided = gap > 0.3 * glyph.size && sides.contains { side in
                    side.rect.minY < glyph.baseline - 0.35 * glyph.size && side.rect.maxY > glyph.baseline - 0.35 * glyph.size
                        && [side.rect.minX, side.rect.maxX].contains { $0 > last.x + last.width - 0.5 && $0 < glyph.x + 0.5 }
                }
                if isDivided || gap - usual > 1.4 * max(last.size, glyph.size) && (!PDFPageText.startsListItem(marker + " ") || gap > 5 * glyph.size) {
                    pieces.append(piece)
                    (piece, blanks) = ([], [])
                }
            }
            if !piece.isEmpty { piece += blanks }
            blanks = []
            piece.append(glyph)
        }
        return piece.isEmpty ? pieces : pieces + [piece]
    }

    private func line(_ glyphs: [Glyph], _ fonts: [String: (style: WordRun.Style, spacing: CGFloat)]) -> Line? {
        let letters = glyphs.filter { !$0.isBlank }
        guard let first = letters.first, let last = letters.last, let largest = letters.max(by: { $0.size < $1.size }) else { return nil }
        // The size most letters have, not that of one large initial.
        let size = Dictionary(grouping: letters, by: { ($0.size * 2).rounded() / 2 }).max { ($0.value.count, $0.key) < ($1.value.count, $1.key) }?.key ?? largest.size
        let baseline = letters.filter { abs($0.size - size) < 0.5 }.first?.baseline ?? first.baseline

        // Headings in capitals often have extra room between all letters.
        let gaps = zip(glyphs, glyphs.dropFirst()).map { $1.x - $0.x - $0.width }.sorted()
        let usual = gaps.isEmpty ? 0 : gaps[gaps.count / 2]
        let spacing = gaps.count >= 3 && usual > 0.03 * size ? (usual * 10).rounded() / 10 : 0
        let hasBlanks = glyphs.contains(where: \.isBlank)

        let rules = marks.filter { $0.kind != .image && $0.kind != .text && $0.rect.height <= max(1.6, 0.14 * size)
            && $0.rect.minX >= first.x - 0.6 * size && $0.rect.maxX <= last.x + last.width + 0.6 * size }
        var runs: [WordRun] = [], previous: Glyph?
        for glyph in glyphs {
            var text = glyph.isBlank ? " " : glyph.text
            if let previous, !glyph.isBlank, !previous.isBlank {
                let gap = glyph.x - previous.x - previous.width - max(0, usual)
                if gap > (hasBlanks ? 0.5 : 0.18) * glyph.size { text = " " + text }
            }
            let font = fonts[glyph.font.look]
            var style = font?.style ?? .init()
            style.size = max(1, (glyph.size * 2).rounded() / 2)
            style.color = glyph.color
            style.spacing = ((spacing + (font?.spacing ?? 0) * glyph.size) * 20).rounded() / 20
            let raise = baseline - glyph.baseline
            if glyph.size < 0.9 * size, abs(raise) > 0.1 * size, !glyph.isBlank {
                (style.isRaised, style.isLowered, style.size) = (raise > 0, raise < 0, max(1, (size * 2).rounded() / 2))
            }
            let middle = glyph.x + glyph.width / 2
            for rule in rules where rule.rect.minX <= middle && middle <= rule.rect.maxX {
                let below = rule.rect.midY - glyph.baseline
                if below > -0.02 * glyph.size, below < 0.32 * glyph.size { style.isUnderlined = true }
                if below < -0.15 * glyph.size, below > -0.45 * glyph.size { style.isStruck = true }
            }
            previous = glyph
            if text.hasPrefix(" "), runs.last?.text.hasSuffix(" ") ?? true { text.removeFirst() }
            if text.isEmpty { continue }
            if let at = runs.indices.last, runs[at].style == style || text == " " { runs[at].text += text } else { runs.append(WordRun(text: text, style: style)) }
        }
        return Line(runs: runs, minX: first.x, maxX: letters.map { $0.x + $0.width }.max() ?? last.x, baseline: baseline, size: size)
    }

    // MARK: - Pages

    func page(pictures: PDFPicture?) -> WordPage {
        let plain = marks.filter { mark in !lines.contains { Self.isRule(mark, of: $0) } }
        let groups = Self.groups(plain.map(\.rect), in: size)
        let images = { (rects: [CGRect]) in
            rects.compactMap { rect in pictures?.image(of: rect).map { WordPage.Picture(rect: rect, data: $0.data, isJPEG: $0.isJPEG) } }
        }
        let found = images(groups)
        if isPlainText(beside: found.map(\.rect)) { return WordPage(size: size, content: .flow(flow(found))) }
        // Underlines are part of the picture here, so they aren't text too.
        let all = Self.groups(marks.map(\.rect), in: size)
        var boxes = Self.inReadingOrder(boxes())
        for box in boxes.indices {
            for paragraph in boxes[box].paragraphs.indices {
                for run in boxes[box].paragraphs[paragraph].runs.indices {
                    boxes[box].paragraphs[paragraph].runs[run].style.isUnderlined = false
                    boxes[box].paragraphs[paragraph].runs[run].style.isStruck = false
                }
            }
        }
        return WordPage(size: size, content: .fixed(images(all), boxes))
    }

    private static func isRule(_ mark: PDFPageReader.Mark, of line: Line) -> Bool {
        guard mark.kind == .fill || mark.kind == .stroke, mark.rect.height <= max(1.6, 0.14 * line.size),
              mark.rect.minX >= line.minX - 0.6 * line.size, mark.rect.maxX <= line.maxX + 0.6 * line.size else { return false }
        let below = mark.rect.midY - line.baseline
        return (below > -0.02 * line.size && below < 0.32 * line.size) || (below < -0.15 * line.size && below > -0.45 * line.size)
    }

    /// Whether everything on the page simply comes one below the other.
    private func isPlainText(beside pictures: [CGRect]) -> Bool {
        let rects = lines.map(\.ink)
        for (index, line) in rects.enumerated() {
            for other in rects.dropFirst(index + 1) {
                if other.minY > line.maxY { continue }
                if min(line.maxY, other.maxY) - max(line.minY, other.minY) > 0.3 * min(line.height, other.height) { return false }
            }
            for picture in pictures where min(line.maxY, picture.maxY) - max(line.minY, picture.minY) > 0.15 * line.height { return false }
        }
        for (index, picture) in pictures.enumerated() {
            for other in pictures.dropFirst(index + 1) where min(picture.maxY, other.maxY) - max(picture.minY, other.minY) > 1 { return false }
        }
        return true
    }

    /// Drawings that touch or nearly touch are one picture.
    static func groups(_ rects: [CGRect], in size: CGSize) -> [CGRect] {
        let page = CGRect(origin: .zero, size: size)
        let rects = rects.map { $0.intersection(page) }.filter { !$0.isNull && !$0.isEmpty }
        guard !rects.isEmpty else { return [] }
        let everything = rects.reduce(CGRect.null) { $0.union($1) }
        let covering = rects.contains { $0.width * $0.height > 0.7 * page.width * page.height }
        if covering { return [page] }

        // A coarse map of the page: which cells have something in them.
        let cell: CGFloat = 4
        let columns = Int(size.width / cell) + 1, rowCount = Int(size.height / cell) + 1
        guard rects.count < 20_000, columns * rowCount < 1_000_000 else { return [everything] }
        var map = [Bool](repeating: false, count: columns * rowCount)
        for rect in rects {
            let left = max(0, Int(rect.minX / cell) - 1), right = min(columns - 1, Int(rect.maxX / cell) + 1)
            for row in max(0, Int(rect.minY / cell) - 1)...min(rowCount - 1, Int(rect.maxY / cell) + 1) {
                for column in left...right { map[row * columns + column] = true }
            }
        }
        var label = [Int](repeating: -1, count: map.count), count = 0
        for start in map.indices where map[start] && label[start] < 0 {
            var waiting = [start]
            label[start] = count
            while let at = waiting.popLast() {
                let column = at % columns
                for next in [at - columns, at + columns, column > 0 ? at - 1 : -1, column < columns - 1 ? at + 1 : -1]
                where map.indices.contains(next) && map[next] && label[next] < 0 {
                    label[next] = count
                    waiting.append(next)
                }
            }
            count += 1
        }
        guard count <= 40 else { return [everything] }
        var groups = [CGRect](repeating: .null, count: count)
        for rect in rects {
            let group = label[Int(rect.minY / cell) * columns + Int(rect.minX / cell)]
            groups[group] = groups[group].union(rect)
        }
        var index = 0
        while index < groups.count {
            if let other = groups.indices.first(where: { $0 != index && groups[$0].intersects(groups[index]) }) {
                groups[index] = groups[index].union(groups[other])
                groups.remove(at: other)
                index = 0
            } else { index += 1 }
        }
        // A little air, so that soft edges aren't cut.
        return groups.map { $0.insetBy(dx: -0.75, dy: -0.75).intersection(page) }.sorted { ($0.minY, $0.minX) < ($1.minY, $1.minX) }
    }

    // MARK: - Paragraphs

    private static func wraps(_ lines: [Line], shortLines: Bool) -> [Bool] {
        PDFPageText.wraps(lines.map {
            PDFPageText.Line(text: $0.text, frame: CGRect(x: $0.minX, y: -$0.baseline, width: $0.maxX - $0.minX, height: $0.size), fontSize: $0.size)
        }, shortLines: shortLines)
    }

    private static func distance(_ lines: ArraySlice<Line>) -> CGFloat? {
        guard let first = lines.first, let last = lines.last, lines.count > 1 else { return nil }
        return (last.baseline - first.baseline) / CGFloat(lines.count - 1)
    }

    /// The runs of `lines` as one text; true in `breaks` keeps a line's end.
    private static func joined(_ lines: ArraySlice<Line>, breaks: Set<Int> = []) -> [WordRun] {
        var runs: [WordRun] = []
        func add(_ run: WordRun) {
            if let at = runs.indices.last, runs[at].style == run.style { runs[at].text += run.text } else { runs.append(run) }
        }
        for (index, line) in zip(lines.indices, lines) {
            line.runs.forEach(add)
            guard index < lines.endIndex - 1, let at = runs.indices.last else { break }
            if breaks.contains(index) {
                runs[at].text += "\n"
            } else if runs[at].text.hasSuffix("\u{AD}") {
                runs[at].text.removeLast()
            } else if !runs[at].text.hasSuffix("-"), !runs[at].text.hasSuffix(" ") {
                // A visible hyphen stays: it may belong to the word.
                runs[at].text += " "
            }
        }
        return runs
    }

    private static func ranges(_ wrapped: [Bool]) -> [Range<Int>] {
        var ranges: [Range<Int>] = [], start = 0
        for index in wrapped.indices where !wrapped[index] {
            ranges.append(start..<(index + 1))
            start = index + 1
        }
        return ranges
    }

    private func flow(_ pictures: [WordPage.Picture]) -> [WordPage.Item] {
        var items: [WordPage.Item] = pictures.map { .picture($0) }
        for range in Self.ranges(Self.wraps(lines, shortLines: false)) {
            let part = lines[range], first = part[range.lowerBound]
            let minX = part.map(\.minX).min()!, maxX = part.map(\.maxX).max()!
            let next = part.count > 1 ? part[range.lowerBound + 1].minX : first.minX
            var paragraph = WordParagraph(runs: Self.joined(part), indent: next, hanging: next - first.minX,
                                          pitch: Self.distance(part) ?? 1.2 * first.size)
            if part.count > 2, part.dropLast().allSatisfy({ abs($0.maxX - maxX) < 1 }) { paragraph.alignment = .both }
            items.append(.paragraph(paragraph, top: first.baseline + Line.descent * first.size - paragraph.pitch, bottom: part.last!.bottom,
                                    minX: minX, maxX: maxX))
        }
        func top(_ item: WordPage.Item) -> CGFloat {
            switch item {
            case .paragraph(_, let top, _, _, _): top
            case .picture(let picture): picture.rect.minY
            }
        }
        return items.sorted { top($0) < top($1) }
    }

    /// Rows from top to bottom, and columns from left to right within them.
    static func inReadingOrder(_ boxes: [WordPage.Box]) -> [WordPage.Box] {
        guard boxes.count > 1 else { return boxes }
        for isRow in [true, false] {
            let start = { (box: WordPage.Box) in isRow ? box.rect.minY : box.rect.minX }
            // A box has some room to spare at its right and bottom.
            let end = { (box: WordPage.Box) in isRow ? box.rect.minY + 0.8 * box.rect.height : box.rect.minX + 0.8 * box.rect.width }
            let sorted = boxes.sorted { start($0) < start($1) }
            var parts: [[WordPage.Box]] = [[sorted[0]]], reach = end(sorted[0])
            for box in sorted.dropFirst() {
                if start(box) >= reach { parts.append([box]) } else { parts[parts.count - 1].append(box) }
                reach = max(reach, end(box))
            }
            if parts.count > 1 { return parts.flatMap(inReadingOrder) }
        }
        return boxes
    }

    /// Lines that belong together: same column, close below each other.
    private func boxes() -> [WordPage.Box] {
        var groups: [(lines: [Line], isCentered: Bool)] = []
        let edges = marks.filter { $0.kind != .text }.map(\.rect)
        for line in lines {
            let found = groups.indices.reversed().first { index in
                let group = groups[index], last = group.lines.last!, first = group.lines[0]
                let gap = line.baseline - last.baseline, larger = max(last.size, line.size)
                guard gap > 0.7 * min(last.size, line.size), gap < 1.75 * larger, larger < 1.6 * min(last.size, line.size) else { return false }
                // The top or bottom of a card or cell in between.
                let middle = (max(line.minX, last.minX) + min(line.maxX, last.maxX)) / 2
                if edges.contains(where: { edge in
                    edge.minX < middle && edge.maxX > middle && edge.width > 2 * line.size && [edge.minY, edge.maxY].contains {
                        $0 > last.baseline + 0.34 * last.size && $0 < line.baseline - 0.8 * line.size
                    }
                }) { return false }
                let near = 0.2 * line.size
                if group.isCentered || group.lines.count == 1,
                   abs((line.minX + line.maxX) - (last.minX + last.maxX)) < 2, abs(line.minX - last.minX) > near,
                   abs(line.size - last.size) < 0.5 { return true }
                guard !group.isCentered else { return false }
                if abs(line.minX - first.minX) < near || abs(line.minX - last.minX) < near { return true }
                let indent = line.minX - last.minX
                return PDFPageText.startsListItem(last.text) && indent > 0 && indent < 3 * line.size && abs(line.size - last.size) < 0.5
            }
            if let found {
                if groups[found].lines.count == 1 {
                    groups[found].isCentered = abs(line.minX - groups[found].lines[0].minX) > 0.2 * line.size
                        && !PDFPageText.startsListItem(groups[found].lines[0].text)
                }
                groups[found].lines.append(line)
            } else {
                groups.append(([line], false))
            }
        }
        return groups.map { box($0.lines, isCentered: $0.isCentered) }
    }

    private func box(_ lines: [Line], isCentered: Bool) -> WordPage.Box {
        let minX = lines.map(\.minX).min()!, maxX = lines.map(\.maxX).max()!
        let wrapped = Self.wraps(lines, shortLines: true)

        // Wide enough for every line, but not for the next line's first word.
        let fits = lines.indices.dropLast().map { index -> CGFloat in
            guard wrapped[index] else { return .infinity }
            let next = lines[index + 1], text = next.text
            let word = CGFloat(text.prefix { $0 != " " }.count) / CGFloat(max(text.count, 1)) * (next.maxX - next.minX)
            return (isCentered ? minX + lines[index].maxX - lines[index].minX : lines[index].maxX) + 0.25 * next.size + word
        }
        let room = 0.02 * (maxX - minX) + 1
        let limit = fits.filter { $0 > maxX + 2 * room }.min() ?? .infinity
        // Text that doesn't wrap gets more room, in case letters turn out wider.
        let isWrapping = wrapped.contains(true)
        let right = min(maxX + (isWrapping ? max(4, 0.04 * (maxX - minX)) : max(8, 0.2 * (maxX - minX))), limit == .infinity ? .infinity : (maxX + limit) / 2)
        let breaks = Set(fits.indices.filter { fits[$0] <= right })

        var paragraphs: [WordParagraph] = [], previous: Line?, top: CGFloat = 0
        for range in Self.ranges(wrapped) {
            let part = lines[range], first = part[range.lowerBound]
            var paragraph = WordParagraph(runs: Self.joined(part, breaks: breaks), pitch: Self.distance(part) ?? 1.2 * first.size)
            if isCentered { paragraph.alignment = .center } else {
                if part.count > 2, part.dropLast().allSatisfy({ abs($0.maxX - maxX) < 1 }) { paragraph.alignment = .both }
                let next = part.count > 1 ? part[range.lowerBound + 1].minX : first.minX
                (paragraph.indent, paragraph.hanging) = (next - minX, next - first.minX)
            }
            let start = first.baseline + Line.descent * first.size - paragraph.pitch
            if let previous {
                paragraph.before = start - previous.bottom
                if paragraph.before < 0 {
                    if part.count == 1 { paragraph.pitch += paragraph.before }
                    paragraph.before = 0
                }
            } else { top = start }
            previous = part.last
            paragraphs.append(paragraph)
        }
        let extra = isCentered ? (right - maxX) / 2 : 0
        return WordPage.Box(rect: CGRect(x: minX - extra, y: top, width: right - minX, height: previous!.bottom - top + 0.3 * previous!.size),
                            paragraphs: paragraphs, isSingleLine: lines.count == 1)
    }
}

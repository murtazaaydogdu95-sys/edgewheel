import Foundation

/// Reads and writes comma, semicolon, tab and pipe separated text.
enum CSV {
    /// The rows of `text`, each cell as typed: what `Reader` can't be sure
    /// is a number or date stays text.
    static func read(_ text: String, isTabSeparated: Bool = false) -> [[Workbook.Cell]] {
        var text = Substring(text)
        var separator: Character?
        // Excel's own hint for the separator, on the first line.
        if text.lowercased().hasPrefix("sep="), let mark = text.dropFirst(4).first, mark != "\n" {
            separator = mark
            text = text.dropFirst(5)
            if text.first == "\n" { text = text.dropFirst() }
        }
        let chosen = separator ?? (isTabSeparated ? "\t" : detectSeparator(text))
        let rows = split(text, by: chosen)
        // "1,50" in a semicolon separated file is Dutch or German for 1.50.
        let usesDecimalComma = chosen != "," && rows.contains { $0.contains { isDecimalComma($0) } }
        return rows.map { row in
            var cells = row.map { cell($0, usesDecimalComma: usesDecimalComma) }
            while cells.last == .empty { cells.removeLast() }
            return cells
        }
    }

    static func write(_ rows: [[Workbook.Cell]]) -> String {
        let columns = rows.map(\.count).max() ?? 0
        var result = ""
        for row in rows {
            for column in 0..<columns {
                if column > 0 { result += "," }
                guard column < row.count else { continue }
                let text = row[column].text
                let needsQuotes = text.utf8.contains { [0x22, 0x2C, 0x0A, 0x0D].contains($0) } || text.first == " " || text.last == " "
                result += needsQuotes ? "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : text
            }
            result += "\r\n"
        }
        return result
    }

    /// The separator that divides the first lines most evenly.
    static func detectSeparator(_ text: Substring) -> Character {
        let sample = text.prefix(64 * 1024)
        var best: (separator: Character, score: Int) = (",", 0)
        for separator in [",", ";", "\t", "|"] as [Character] {
            var rows = split(sample, by: separator)
            // The sample may end halfway a line.
            if sample.endIndex < text.endIndex, rows.count > 1 { rows.removeLast() }
            let counts = rows.prefix(50).filter { $0 != [""] }.map(\.count)
            guard let columns = counts.first, columns > 1 else { continue }
            // Rows as wide as the first count most; then more columns.
            let score = counts.filter { $0 == columns }.count * 1000 / counts.count * 1000 + min(columns, 999)
            if score > best.score { best = (separator, score) }
        }
        return best.separator
    }

    /// RFC 4180: quoted cells may hold separators, line ends and `""`.
    static func split(_ text: Substring, by separator: Character) -> [[String]] {
        let utf8 = Array(text.utf8)
        let separatorBytes = Array(String(separator).utf8)
        guard let mark = separatorBytes.first, separatorBytes.count == 1 else { return [] }
        var rows: [[String]] = [], row: [String] = [], cell: [UInt8] = []
        var isQuoted = false, atStart = true
        var index = 0
        func finishCell() {
            row.append(String(decoding: cell, as: UTF8.self))
            cell.removeAll(keepingCapacity: true)
            atStart = true
        }
        while index < utf8.count {
            let byte = utf8[index]
            index += 1
            if isQuoted {
                if byte != 0x22 { cell.append(byte) }
                else if index < utf8.count, utf8[index] == 0x22 { cell.append(byte); index += 1 }
                else { isQuoted = false }
            } else if byte == 0x22, atStart { isQuoted = true; atStart = false }
            else if byte == mark { finishCell() }
            else if byte == 0x0A { finishCell(); rows.append(row); row = [] }
            else { cell.append(byte); atStart = false }
        }
        if !cell.isEmpty || !row.isEmpty || !atStart { finishCell(); rows.append(row) }
        return rows
    }

    private static func isDecimalComma(_ text: String) -> Bool {
        text.contains(",") && text.range(of: "^-?(\\d+|\\d{1,3}(\\.\\d{3})+),\\d+$", options: .regularExpression) != nil
    }

    /// Numbers stay text when Excel would change them: leading zeros (phone
    /// numbers, postcodes), a plus sign, exponents, over 15 digits.
    static func cell(_ text: String, usesDecimalComma: Bool) -> Workbook.Cell {
        let bytes = text.utf8
        guard let first = bytes.first, bytes.count <= 24, first == 0x2D || (48...57).contains(first) else { return .init(text: text) }
        if let day = ExcelDate.serial(text) { return .init(text: text, kind: .date(day)) }
        var plain = text
        if usesDecimalComma {
            if isDecimalComma(text) { plain = text.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".") }
            // Could be 1234 or 1.234, so it isn't guessed.
            else if text.contains(".") { return .init(text: text) }
        }
        let digits = plain.hasPrefix("-") ? plain.dropFirst() : Substring(plain)
        let parts = digits.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              parts[0] == "0" || !parts[0].hasPrefix("0"),
              parts.joined().drop(while: { $0 == "0" }).count <= 15, let value = Double(plain), plain != "-0" else { return .init(text: text) }
        return .init(text: text, kind: .number(value, decimals: parts.count == 2 ? parts[1].count : 0))
    }
}

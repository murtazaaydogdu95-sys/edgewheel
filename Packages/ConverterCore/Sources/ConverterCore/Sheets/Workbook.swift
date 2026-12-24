import Foundation

/// Tables as CSV and Excel files hold them.
struct Workbook: Equatable {
    struct Sheet: Equatable {
        var name: String
        var rows: [[Cell]]
        var columnCount: Int { rows.map(\.count).max() ?? 0 }
    }

    struct Cell: Equatable {
        enum Kind: Equatable {
            case text
            case number(Double, decimals: Int)
            /// Days since 30 December 1899, as Excel counts them.
            case date(Double)
        }
        /// What it reads as, and what a CSV gets.
        var text: String
        var kind = Kind.text
        static let empty = Cell(text: "")
    }

    var sheets: [Sheet]

    /// Excel's own limits.
    static let maximumRows = 1_048_576, maximumColumns = 16_384, maximumCellLength = 32_767
}

/// Excel's day numbers.
enum ExcelDate {
    /// Days from 1 January 1970 for a date (Howard Hinnant's algorithm).
    private static func days(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        return era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
    }

    private static func civil(_ days: Int) -> (year: Int, month: Int, day: Int) {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let dayOfEra = z - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let part = (5 * dayOfYear + 2) / 153
        let month = part < 10 ? part + 3 : part - 9
        return (yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month, dayOfYear - (153 * part + 2) / 5 + 1)
    }

    private static let epoch = days(1899, 12, 30)

    /// The number of a real `yyyy-mm-dd` date from 1 March 1900 on (Excel
    /// believes 1900 was a leap year, so earlier ones are off by one).
    static func serial(_ text: String) -> Double? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard text.utf8.count == 10, parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]), (1...12).contains(month) else { return nil }
        let number = days(year, month, day)
        guard civil(number) == (year, month, day), number - epoch >= 61 else { return nil }
        return Double(number - epoch)
    }

    enum Style { case date, time, dateAndTime, duration }

    /// `2026-12-24`, `13:05:00` or `2026-12-24 13:05:00`.
    static func text(_ serial: Double, _ style: Style, from1904: Bool) -> String? {
        guard serial >= 0, serial < 2_958_466 else { return nil }
        let seconds = Int((serial * 86_400).rounded())
        var day = seconds / 86_400
        let rest = seconds % 86_400
        func two(_ number: Int) -> String { number < 10 ? "0\(number)" : "\(number)" }
        let time = "\(two(rest / 3600)):\(two(rest / 60 % 60)):\(two(rest % 60))"
        if style == .duration { return "\(seconds / 3600):\(two(seconds / 60 % 60)):\(two(seconds % 60))" }
        if style == .time { return time }
        if from1904 { day += 1462 } else if day < 60 { day += 1 }
        let (year, month, date) = civil(epoch + day)
        let written = String(repeating: "0", count: max(0, 4 - "\(year)".count)) + "\(year)-\(two(month))-\(two(date))"
        return style == .date && rest == 0 ? written : "\(written) \(time)"
    }

    /// What a number format shows, or nil for ordinary numbers.
    static func style(format id: Int, code: String?) -> Style? {
        guard let code else {
            switch id {
            case 14...17, 27...31, 34...36, 50...54, 57, 58: return .date
            case 18...21, 32, 33, 45, 47, 55, 56: return .time
            case 22: return .dateAndTime
            case 46: return .duration
            default: return nil
            }
        }
        // Only the part for positive numbers, without quoted text, escaped
        // letters and [colours].
        let first = code.replacingOccurrences(of: "\"[^\"]*\"|\\\\.|_.|\\*.", with: "", options: .regularExpression)
            .components(separatedBy: ";")[0].lowercased()
        if first.range(of: "\\[(h+|m+|s+)\\]", options: .regularExpression) != nil { return .duration }
        let plain = first.replacingOccurrences(of: "\\[[^\\]]*\\]", with: "", options: .regularExpression)
        if plain.contains("general") { return nil }
        let hasDate = plain.contains("y") || plain.contains("d") || (plain.contains("m") && !plain.contains("h") && !plain.contains("s"))
        let hasTime = plain.contains("h") || plain.contains("s")
        return hasDate ? (hasTime ? .dateAndTime : .date) : hasTime ? .time : nil
    }
}

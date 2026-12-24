import Foundation
import ImageIO

/// How new names are made. Extensions always stay as they are.
struct RenameRule: Equatable {
    enum Kind: String, CaseIterable, Identifiable {
        case number, date, replace

        var id: String { rawValue }
        var title: String {
            switch self {
            case .number: return "Number"
            case .date: return "Add Date"
            case .replace: return "Find & Replace"
            }
        }
    }

    var kind: Kind = .number
    /// Shared name for numbered files; empty keeps each file's own name.
    var name = ""
    var start = 1
    /// The number or date comes before the name instead of after it.
    var before = false
    var find = ""
    var replacement = ""
    var matchCase = false

    func baseName(for base: String, index: Int, count: Int, date: String?) -> String {
        switch kind {
        case .number:
            let digits = String(start + max(count - 1, 0)).count
            let number = String(start + index)
            let shared = name.trimmingCharacters(in: .whitespaces)
            return join(shared.isEmpty ? base : shared, String(repeating: "0", count: max(0, digits - number.count)) + number)
        case .date:
            return date.map { join(base, $0) } ?? base
        case .replace:
            guard !find.isEmpty else { return base }
            return base.replacingOccurrences(of: find, with: replacement, options: matchCase ? [] : .caseInsensitive)
        }
    }

    private func join(_ name: String, _ part: String) -> String {
        before ? "\(part) \(name)" : "\(name) \(part)"
    }
}

/// The rename window's state: the files, the rule, and what every file
/// would be called, with anything that stands in the way.
@MainActor
final class RenameModel: ObservableObject {
    struct Row: Identifiable, Equatable {
        let url: URL
        let newName: String
        var problem: String?
        var id: URL { url }
        var isChanged: Bool { newName != url.lastPathComponent }
        var move: FileMove { FileMove(from: url, to: url.deletingLastPathComponent().appendingPathComponent(newName)) }
    }

    /// In Finder's name order, which is also the order of the numbers.
    let urls: [URL]
    @Published var rule = RenameRule() { didSet { if rule != oldValue { refresh() } } }
    @Published private(set) var rows: [Row] = []
    @Published private(set) var error: String?
    /// "2026-12-24" per file; empty until they have been read.
    @Published private(set) var dates: [URL: String] = [:]

    /// Called with what was renamed.
    var onRenamed: ([FileMove]) -> Void = { _ in }
    var onFinish: () -> Void = {}

    private let folders: Set<URL>

    init(urls: [URL]) {
        var seen = Set<URL>()
        self.urls = urls.map(\.standardizedFileURL).filter { seen.insert($0).inserted }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        folders = Set(self.urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true })
        refresh()
    }

    func loadDates() async {
        let urls = urls
        dates = await Task.detached { Dictionary(uniqueKeysWithValues: urls.compactMap { url in FileDate.day(of: url).map { (url, $0) } }) }.value
        refresh()
    }

    var changes: [Row] { rows.filter(\.isChanged) }
    var problemCount: Int { rows.filter { $0.problem != nil }.count }
    var canRename: Bool { problemCount == 0 && !changes.isEmpty }

    func rename() {
        refresh() // the folder may have changed while the window was open
        guard canRename else { return }
        let moves = changes.map(\.move)
        do {
            try FileRenamer.rename(moves)
        } catch {
            self.error = "\(error.localizedDescription) No names were changed."
            return
        }
        onRenamed(moves)
        onFinish()
    }

    func cancel() { onFinish() }

    private func refresh() {
        error = nil
        var rows = urls.enumerated().map { index, url -> Row in
            // A folder keeps its whole name ("v1.2" isn't an extension).
            let isFolder = folders.contains(url)
            let ext = isFolder ? "" : url.pathExtension
            let base = isFolder ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
            let new = rule.baseName(for: base, index: index, count: urls.count, date: dates[url])
            return Row(url: url, newName: ext.isEmpty ? new : "\(new).\(ext)", problem: Self.problem(withBase: new, extension: ext))
        }
        let targets = Dictionary(grouping: rows.indices) { FileRenamer.key(rows[$0].move.to) }
        let current = Set(urls.map(FileRenamer.key))
        for index in rows.indices where rows[index].problem == nil && rows[index].isChanged {
            let target = FileRenamer.key(rows[index].move.to)
            if targets[target, default: []].count > 1 {
                rows[index].problem = "Another file gets this name too"
            } else if !current.contains(target), FileManager.default.fileExists(atPath: rows[index].move.to.path) {
                rows[index].problem = "This name is already taken"
            }
        }
        self.rows = rows
    }

    private static func problem(withBase base: String, extension ext: String) -> String? {
        if base.trimmingCharacters(in: .whitespaces).isEmpty { return "The name would be empty" }
        if base.contains("/") || base.contains(":") { return "A name can't contain / or :" }
        if base.hasPrefix(".") { return "A name starting with a dot would be hidden" }
        if base.utf8.count + ext.utf8.count + 1 > 255 { return "The name is too long" }
        return nil
    }
}

/// The day a photo was taken, or else the day a file was created.
enum FileDate {
    static func day(of url: URL) -> String? {
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let taken = exif[kCGImagePropertyExifDateTimeOriginal] as? String,
           taken.range(of: #"^[12]\d{3}:\d{2}:\d{2}"#, options: .regularExpression) != nil {
            // "2026:12:24 10:00:00", in the camera's own time.
            return taken.prefix(10).replacingOccurrences(of: ":", with: "-")
        }
        guard let created = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: created)
    }
}

import AppKit
import ConverterCore

/// What the app did to files, newest last, so the latest step can be taken
/// back: results go to the Trash, moved and renamed files go back. Kept
/// until the app quits. Originals are never deleted.
@MainActor
final class UndoHistory {
    private enum Step {
        case created([(url: URL, fingerprint: FileFingerprint)])
        case moved([FileMove])
        case renamed([FileMove])
    }

    private var steps: [Step] = []
    private let limit = 20
    /// Puts a file in the Trash (tests use a folder of their own).
    var trash: @MainActor (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    /// Tells the user what couldn't be undone.
    var report: @MainActor (String, String) -> Void = FileActionPerformer.alert
    /// Called with the results that went to the Trash.
    var onTrashed: ([URL]) -> Void = { _ in }

    func recordResults(_ urls: [URL]) {
        let files = urls.compactMap { url in FileFingerprint(url).map { (url: url, fingerprint: $0) } }
        if !files.isEmpty { add(.created(files)) }
    }

    func recordMove(_ moves: [FileMove]) {
        if !moves.isEmpty { add(.moved(moves)) }
    }

    func recordRename(_ moves: [FileMove]) {
        if !moves.isEmpty { add(.renamed(moves)) }
    }

    private func add(_ step: Step) {
        steps.append(step)
        if steps.count > limit { steps.removeFirst() }
    }

    /// What undoing does now, for the menu; nil when there is nothing to undo.
    var title: String? {
        switch steps.last {
        case .created(let files):
            return files.count == 1 ? "Move Result “\(Self.short(files[0].url.lastPathComponent))” to Trash"
                                    : "Move Last \(files.count) Results to Trash"
        case .moved(let moves): return "Undo Move of \(Self.name(moves))"
        case .renamed(let moves): return "Undo Rename of \(Self.name(moves))"
        case nil: return nil
        }
    }

    func undo() {
        guard let step = steps.popLast() else { return }
        switch step {
        case .created(let files): trashResults(files)
        case .moved(let moves): moveBack(moves)
        case .renamed(let moves):
            do {
                try FileRenamer.rename(moves.map { FileMove(from: $0.to, to: $0.from) })
            } catch {
                report("The old names couldn't be put back", error.localizedDescription)
            }
        }
    }

    private func trashResults(_ files: [(url: URL, fingerprint: FileFingerprint)]) {
        var trashed: [URL] = [], problems: [String] = []
        for (url, fingerprint) in files {
            // Already deleted or moved by the user: nothing to do.
            guard let now = FileFingerprint(url) else { continue }
            guard now == fingerprint else {
                problems.append("\(url.lastPathComponent) was changed after it was made, so it was left alone.")
                continue
            }
            do {
                try trash(url)
                trashed.append(url)
            } catch {
                problems.append(error.localizedDescription)
            }
        }
        if !trashed.isEmpty { onTrashed(trashed) }
        if !problems.isEmpty { report("Some results are still there", problems.joined(separator: "\n")) }
    }

    private func moveBack(_ moves: [FileMove]) {
        let problems = moves.compactMap { move -> String? in
            do {
                // Refuses to replace a file that has taken the old place.
                try FileManager.default.moveItem(at: move.to, to: move.from)
                return nil
            } catch {
                return error.localizedDescription
            }
        }
        if !problems.isEmpty { report("Some files couldn't be moved back", problems.joined(separator: "\n")) }
    }

    private static func name(_ moves: [FileMove]) -> String {
        moves.count == 1 ? "“\(short(moves[0].to.lastPathComponent))”" : "\(moves.count) Items"
    }

    private static func short(_ name: String) -> String {
        name.count <= 32 ? name : "\(name.prefix(18))…\(name.suffix(12))"
    }
}

/// Enough about a file to tell whether it's still the one the app made.
struct FileFingerprint: Equatable {
    private let number: Int
    /// For a file. A folder's date also changes when Finder looks inside.
    private let modified: Date?
    /// What a folder holds, without Finder's own .DS_Store.
    private let contents: Set<String>?

    init?(_ url: URL) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let number = attributes[.systemFileNumber] as? Int else { return nil }
        self.number = number
        if attributes[.type] as? FileAttributeType == .typeDirectory {
            modified = nil
            contents = Set((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).subtracting([".DS_Store"])
        } else {
            modified = attributes[.modificationDate] as? Date
            contents = nil
        }
    }
}

import Darwin
import Foundation

struct FileMove: Equatable {
    var from: URL
    var to: URL
}

/// Renames a set of files as one step: all of them or none, and never over
/// another file. Names may pass from one file to the next (1 → 2, 2 → 3) or
/// be swapped.
enum FileRenamer {
    static func rename(_ moves: [FileMove]) throws {
        var pending = moves.filter { $0.from.path != $0.to.path }
        var done: [FileMove] = []
        do {
            while !pending.isEmpty {
                var occupied = Set(pending.map { key($0.from) })
                var waiting: [FileMove] = []
                for move in pending {
                    if key(move.from) != key(move.to), occupied.contains(key(move.to)) {
                        waiting.append(move)
                        continue
                    }
                    try renameOne(move)
                    done.append(move)
                    occupied.remove(key(move.from))
                }
                if waiting.count == pending.count {
                    // Files swapping names: one steps aside under a name
                    // that still says what it is.
                    let aside = FileMove(from: waiting[0].from, to: spareName(for: waiting[0].from))
                    try renameOne(aside)
                    done.append(aside)
                    waiting[0].from = aside.to
                }
                pending = waiting
            }
        } catch {
            for move in done.reversed() { try? renameOne(FileMove(from: move.to, to: move.from)) }
            throw error
        }
    }

    /// Two paths with the same key are the same place on a normal Mac disk,
    /// where "Photo" and "photo" can't both exist.
    static func key(_ url: URL) -> String {
        url.standardizedFileURL.path.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func spareName(for url: URL) -> URL {
        let ext = url.pathExtension.isEmpty ? "" : ".\(url.pathExtension)"
        let base = url.deletingPathExtension().lastPathComponent
        return url.deletingLastPathComponent()
            .appendingPathComponent("\(base) (renaming \(UUID().uuidString.prefix(8)))\(ext)")
    }

    private static func renameOne(_ move: FileMove) throws {
        let name = move.to.lastPathComponent
        if key(move.from) == key(move.to), isSameFile(move.from, move.to) {
            // Only the capitals change; the "existing" file is this one.
            guard Darwin.rename(move.from.path, move.to.path) == 0 else { throw failure(name, errno) }
            return
        }
        if renamex_np(move.from.path, move.to.path, UInt32(RENAME_EXCL)) == 0 { return }
        let code = errno
        guard code == ENOTSUP || code == EINVAL else { throw failure(name, code) }
        // Some network and older disks lack the exclusive rename; this one
        // refuses to replace a file too.
        try FileManager.default.moveItem(at: move.from, to: move.to)
    }

    private static func isSameFile(_ a: URL, _ b: URL) -> Bool {
        var first = stat(), second = stat()
        return lstat(a.path, &first) == 0 && lstat(b.path, &second) == 0
            && first.st_ino == second.st_ino && first.st_dev == second.st_dev
    }

    private static func failure(_ name: String, _ code: Int32) -> any Error {
        let reason = code == EEXIST ? "a file with that name already exists" : String(cString: strerror(code))
        return RenameError(errorDescription: "Couldn't rename to “\(name)”: \(reason).")
    }
}

struct RenameError: LocalizedError {
    let errorDescription: String?
}

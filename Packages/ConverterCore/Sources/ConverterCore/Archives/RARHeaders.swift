import Foundation

/// What a RAR archive's headers say about whether it can be extracted.
/// `tar` can't decrypt, and may write a stored encrypted file's scrambled
/// bytes without an error, so this is checked first.
enum RARHeaders {
    enum Problem { case encrypted, multipleVolumes }

    static func problem(in archive: URL) -> Problem? {
        guard let file = try? FileHandle(forReadingFrom: archive) else { return nil }
        defer { try? file.close() }
        guard let start = try? file.read(upToCount: 8) else { return nil }
        let signature: [UInt8] = [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07]
        guard start.count == 8, Array(start.prefix(6)) == signature else { return nil }
        let bytes = Array(start)
        if bytes[6] == 1, bytes[7] == 0 { return version5(file) }
        return bytes[6] == 0 ? version4(file) : nil
    }

    private static func read(_ file: FileHandle, at offset: UInt64, _ count: Int) -> [UInt8]? {
        guard (try? file.seek(toOffset: offset)) != nil, let data = try? file.read(upToCount: count) else { return nil }
        return Array(data)
    }

    private static func version4(_ file: FileHandle) -> Problem? {
        var offset: UInt64 = 7
        while let head = read(file, at: offset, 40), head.count >= 7 {
            func number(_ at: Int, _ size: Int) -> UInt64 {
                (0..<size).reduce(0) { at + $1 < head.count ? $0 | UInt64(head[at + $1]) << (8 * UInt64($1)) : $0 }
            }
            let type = head[2], flags = number(3, 2), size = number(5, 2)
            guard size >= 7 else { return nil }
            if type == 0x73 {
                if flags & 0x80 != 0 { return .encrypted }
                if flags & 0x01 != 0 { return .multipleVolumes }
            }
            if type == 0x74, flags & 0x04 != 0 { return .encrypted }
            if type == 0x7B { return nil }
            var next = size
            if type == 0x74 || type == 0x7A || flags & 0x8000 != 0 { next += number(7, 4) }
            if type == 0x74 || type == 0x7A, flags & 0x100 != 0 { next += number(32, 4) << 32 }
            let (sum, overflow) = offset.addingReportingOverflow(next)
            guard !overflow else { return nil }
            offset = sum
        }
        return nil
    }

    private static func version5(_ file: FileHandle) -> Problem? {
        var offset: UInt64 = 8
        while let start = read(file, at: offset, 4 + 10), start.count > 5 {
            var reader = VariableReader(bytes: start, position: 4)
            guard let size = reader.next(), size > 0, size <= 2 << 20,
                  let header = read(file, at: offset + UInt64(reader.position), Int(size)), header.count == Int(size) else { return nil }
            let headerEnd = offset + UInt64(reader.position) + size
            var fields = VariableReader(bytes: header, position: 0)
            guard let type = fields.next(), let flags = fields.next() else { return nil }
            let extraSize = flags & 1 != 0 ? fields.next() ?? 0 : 0
            let dataSize = flags & 2 != 0 ? fields.next() ?? 0 : 0
            switch type {
            case 1: if let archiveFlags = fields.next(), archiveFlags & 1 != 0 { return .multipleVolumes }
            case 2 where extraSize <= size:
                var extra = VariableReader(bytes: header, position: header.count - Int(extraSize))
                while let recordSize = extra.next(), recordSize > 0, recordSize <= extraSize {
                    let end = extra.position + Int(recordSize)
                    if extra.next() == 1 { return .encrypted }
                    extra.position = end
                }
            case 4: return .encrypted
            case 5: return nil
            default: break
            }
            let (next, overflow) = headerEnd.addingReportingOverflow(dataSize)
            guard !overflow else { return nil }
            offset = next
        }
        return nil
    }

    /// RAR 5 numbers: seven bits a byte, lowest first.
    private struct VariableReader {
        let bytes: [UInt8]
        var position: Int

        mutating func next() -> UInt64? {
            var value: UInt64 = 0
            for shift in stride(from: UInt64(0), to: 63, by: 7) {
                guard position >= 0, position < bytes.count else { return nil }
                let byte = bytes[position]
                position += 1
                value |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return value }
            }
            return nil
        }
    }
}

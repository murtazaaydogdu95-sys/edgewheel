import Foundation
import zlib

/// Reads single files out of a ZIP (Word and Excel files are ZIPs).
struct ZipReader {
    private struct Entry { let method: UInt16; let compressed: Int; let size: Int; let offset: Int }
    /// More than any real document part, to stop a file made to fill memory.
    private static let maximumSize = 1 << 30

    private let data: Data
    private var entries: [String: Entry] = [:]
    let url: URL

    init(url: URL) throws {
        self.url = url
        data = try Data(contentsOf: url, options: .mappedIfSafe)
        // The end record sits in the last 64 KB, before an optional comment.
        guard data.count >= 22, let end = stride(from: data.count - 22, through: max(0, data.count - 65_557), by: -1)
            .first(where: { number($0, 4) == 0x0605_4B50 }) else { throw ConversionError.unreadableInput(url) }
        var at = number(end + 16, 4)
        for _ in 0..<number(end + 10, 2) {
            guard at + 46 <= data.count, number(at, 4) == 0x0201_4B50 else { throw ConversionError.unreadableInput(url) }
            let nameLength = number(at + 28, 2)
            guard at + 46 + nameLength <= data.count else { throw ConversionError.unreadableInput(url) }
            let name = String(decoding: data[(at + 46)..<(at + 46 + nameLength)], as: UTF8.self)
            entries[name] = Entry(method: UInt16(number(at + 10, 2)), compressed: number(at + 20, 4),
                                  size: number(at + 24, 4), offset: number(at + 42, 4))
            at += 46 + nameLength + number(at + 30, 2) + number(at + 32, 2)
        }
    }

    private func number(_ at: Int, _ size: Int) -> Int {
        guard at >= 0, at + size <= data.count else { return 0 }
        return (0..<size).reduce(0) { $0 | Int(data[at + $1]) << (8 * $1) }
    }

    /// The file's contents, or nil when the ZIP has no file with that name.
    func contents(_ name: String) throws -> Data? {
        guard let entry = entries[name] else { return nil }
        let start = entry.offset + 30 + number(entry.offset + 26, 2) + number(entry.offset + 28, 2)
        guard number(entry.offset, 4) == 0x0403_4B50, start + entry.compressed <= data.count,
              entry.size <= Self.maximumSize else { throw ConversionError.unreadableInput(url) }
        let packed = data.subdata(in: start..<(start + entry.compressed))
        switch entry.method {
        case 0: return packed
        // Foundation's "zlib" is the bare DEFLATE stream that ZIP uses.
        case 8: return entry.size == 0 ? Data() : try (packed as NSData).decompressed(using: .zlib) as Data
        default: throw ConversionError.unreadableInput(url)
        }
    }
}

/// Builds a ZIP in memory.
struct ZipWriter {
    private var body = Data()
    private var directory = Data()
    private var count = 0

    mutating func add(_ name: String, _ contents: Data) throws {
        let packed = contents.isEmpty ? contents : try (contents as NSData).compressed(using: .zlib) as Data
        guard contents.count < UInt32.max, body.count + packed.count < UInt32.max else {
            throw ConversionError.unsupported("This is too large for one file.")
        }
        let checksum = contents.withUnsafeBytes { buffer in
            crc32(0, buffer.bindMemory(to: UInt8.self).baseAddress, UInt32(buffer.count))
        }
        let offset = body.count
        // Version, UTF-8 names, DEFLATE, 1 January 1980, checksum and sizes.
        var fields = Data()
        for value in [20, 0x800, contents.isEmpty ? 0 : 8, 0, 0x21] { fields.little(value, 2) }
        for value in [Int(checksum), packed.count, contents.count] { fields.little(value, 4) }
        fields.little(name.utf8.count, 2)
        fields.little(0, 2)
        body.little(0x0403_4B50, 4)
        body.append(fields)
        body.append(Data(name.utf8))
        body.append(packed)
        directory.little(0x0201_4B50, 4)
        directory.little(20, 2)
        directory.append(fields)
        for (value, size) in [(0, 2), (0, 2), (0, 2), (0, 4), (offset, 4)] { directory.little(value, size) }
        directory.append(Data(name.utf8))
        count += 1
    }

    mutating func add(_ name: String, _ xml: String) throws {
        try add(name, Data(("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n" + xml).utf8))
    }

    func finished() -> Data {
        var result = body
        result.append(directory)
        result.little(0x0605_4B50, 4)
        for (value, size) in [(0, 2), (0, 2), (count, 2), (count, 2), (directory.count, 4), (body.count, 4), (0, 2)] {
            result.little(value, size)
        }
        return result
    }
}

private extension Data {
    mutating func little(_ value: Int, _ size: Int) {
        for index in 0..<size { append(UInt8(truncatingIfNeeded: value >> (8 * index))) }
    }
}

extension String {
    /// Safe in XML and HTML text and attributes. Control characters, which
    /// XML can't hold, are left out.
    var xmlEscaped: String {
        var result = ""
        result.reserveCapacity(utf8.count)
        for scalar in unicodeScalars {
            switch scalar {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "\t", "\n", "\r": result.unicodeScalars.append(scalar)
            case _ where scalar.value < 0x20 || scalar.value == 0xFFFE || scalar.value == 0xFFFF: break
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }
}

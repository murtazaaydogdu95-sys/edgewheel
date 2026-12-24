import Foundation
import XCTest
@testable import ConverterCore

/// Extracts real RAR files. macOS can't make them, so these small ones come
/// from libarchive's own tests (https://github.com/libarchive/libarchive,
/// BSD 2-Clause License).
final class RARTests: XCTestCase {
    /// RAR 4: files, a folder, an empty folder and a link.
    static let version4 = "UmFyIRoHAM+QcwAADQAAAAAAAACEUnQgkDIAFAAAABQAAAADQqLIvrd22j4UMAgApIEAAHRlc3QudHh0gAi3dto+t3baPnRlc3QgdGV4dCBkb2N1bWVudA0KnS90IJAyAAgAAAAIAAAAA3tEybbRTNg+FDAIAP+hAAB0ZXN0bGlua8AI0UzYPlBf2j50ZXN0LnR4dM3gdCCQOgAUAAAAFAAAAANCosi+Y3faPhQwEACkgQAAdGVzdGRpclx0ZXN0LnR4dMDMY3faPmN32j50ZXN0IHRleHQgZG9jdW1lbnQNCqHIdOCQMQAAAAAAAAAAAAMAAAAAY3faPhQwBwDtQQAAdGVzdGRpcsDMY3faPmR32j7m53TgkDYAAAAAAAAAAAADAAAAAJ2r1T4UMAwA7UEAAHRlc3RlbXB0eWRpcoDMnavVPsVd2j7EPXsAQAcA"
    /// RAR 4 with Japanese names.
    static let unicode = "UmFyIRoHAM+QcwAADQAAAAAAAACoKXQgkpQAAAAAAAAAAAACAAAAACJp4T4UMG8AIAAAAJVcgr6C5lyQVoK1gqKDdINIg4uDX1yQVotLg2WDTINYg2cgg2iDTIOFg4GDk4NnLnR4dACIaGhgMIgwXKqwZVcwRDDVMKipMOswwDBcqrBlj4nGMK0workwyDAgyTCqrTDlMOEw8zCAyDAudHgAdADwJjmE5Jh0IJKTAAUAAAAFAAAAAtydb0K2VHQ+FDBuACAAAACVXIK+guZcir+OmpK3gqKDdINAg0ODi5a8bG9uZy1maWxlbmFtZS1pbi2Kv46aLnR4dACIaGhgMIgwXKoib1dbd5VEMKrVMKEwpDDrMIANVGxvbgBnLWZpAGxlbmEAbWUtaQpuLSJvV1sALnR4dACwdnpoa2FuammULHTgklMAAAAAAAAAAAACAAAAACJp4T4UMC4AEAAAAJVcgr6C5lyQVoK1gqKDdINIg4uDXwCIaGhgMIgwXKqwZVcwRDDVMKipMOswwDAA8CY5hG14dOCSMwAAAAAAAAAAAAIAAAAAD2nhPhQwDgAQAAAAlVyCvoLmAIhoaGAwiDAA8OoJflkOdCCCSAA2AAAANgAAAAMlgvtdWFQLPxQwKADtoQAA6KGo44Gg44KIXOODleOCoeOCpOODqwCIaGhgMIgwXKrVMKEwpDDrMOa8ouWtl+mVt+OBhOODleOCoeOCpOODq+WQjWxvbmctZmlsZW5hbWUtaW4t5ryi5a2XLnR4dJtqdCCAQAAPAAAAEAAAAAMF0LYV3YRnQB0zIAC0gQAAYWJjZGVmZ2hpamtsbW5vcHFyc+ODhuOCueODiC50eHQAkP8Qf+S5/CeDMD0uHNLEPXsAQAcA"
    /// RAR 5, compressed.
    static let version5 = "UmFyIRoHAQDz4YLrCwEFBwAGAQGAgIAAicZf2iYCAwvpAgSwCaSDAs1wynyABQEIdGVzdC5iaW4KAxOLV6xb+BitHsr0ZQEnZWBUH1V2Xb+UknHJz2WWWQxw2WWTGMWSE4ZCSSThkJCSSSQk45JJIQhJJCEJJJCSSEISEs21b3t9Mw6AfR0Drj+eup/3Qf732vfdea86X+gAQAEAyCCfn49vX08vHv7uzr6uno5+Xk4+Lh4N/d3NrZ19bV1NPS0M/NzMrJyMfGxcTDwb+9vLu5uLe2tbSzsrGvrq2rqqmnpaSjoqGgn52cm5mXlpSTSyUjIR6FAfjoyKiYc6cNmoaEgoB+fHt6eHZ0c3Jxb21raWdlY2FfXVtZV1VTITf1/I/QJT6JTn+ESXRYowZ5YXajgppimUF+ZC0XadRjLDOMCoR/+glMZpCl9lUKxWVguLAZFoNy4HdeEGwA8xBIyCeZhWNAumoZbYN5uHg4Bgcg+uYROgpnYYDwNt6Hu9h1fQjfxYQI0YMecKHk0Jg2L44OY6HCIEqeGFFjtjQ/nxUIBsIQ0IhNIxnJAvJQAdd1ZRAwUEAA=="
    /// RAR 5, stored without compression.
    static let stored5 = "UmFyIRoHAQAzkrXlCgEFBgAFAQGAgAA4MAZjLAIDC50ABJ0ApIMCtEOglYAAAQ5oZWxsb3dvcmxkLnR4dAoDE34Oq1tW6Q4aaGVsbG8gbGliYXJjaGl2ZSB0ZXN0IHN1aXRlIQodd1ZRAwUEAA=="
    /// RAR 4 whose files have a password.
    static let encrypted4 = "UmFyIRoHAM+QcwAADQAAAAAAAABd/HQkhC8AIAAAABAAAAADXIatpqVMMUMdMwcAtIEAAGZvby50eHRPA7zZ1hZM30VAGpKSiN8VK46ez3C5QOjJR+bO1r9E4rg1qJzoZTcBB0V0JIQvACAAAAAQAAAAA77ikM2mTDFDHTMHALSBAABiYXIudHh0TwO82dYWTN9wdHpIiYgPZlt95Qa5ch6oJVX4yjcBo+308RTzI2TRocQ9ewBABwA="

    var folder: URL!

    override func setUp() async throws { folder = try makeTemporaryFolder("RAR") }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func input(_ name: String, _ base64: String) throws -> InputFile {
        try input(name, XCTUnwrap(Data(base64Encoded: base64)))
    }

    private func input(_ name: String, _ data: Data) throws -> InputFile {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return try InputFile(url: url)
    }

    private func text(_ path: String) throws -> String {
        try String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)
    }

    func testExtractsVersion4And5() async throws {
        let extract = ExtractArchiveConverter()
        _ = try await JobRunner.run(extract, on: input("old.rar", Self.version4))
        XCTAssertEqual(try text("old/test.txt"), "test text document\r\n")
        XCTAssertEqual(try text("old/testdir/test.txt"), "test text document\r\n")
        _ = try await JobRunner.run(extract, on: input("names.rar", Self.unicode))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("names/表だよ/漢字長いファイル名long-filename-in-漢字.txt").path))
        _ = try await JobRunner.run(extract, on: input("new.rar", Self.version5))
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("new/test.bin")).count, 1200)
        _ = try await JobRunner.run(extract, on: input("stored.rar", Self.stored5))
        XCTAssertEqual(try text("stored/helloworld.txt"), "hello libarchive test suite!\n")
    }

    func testConvertsToZIP() async throws {
        let zip = try await JobRunner.run(ConvertArchiveConverter(.zip), on: input("stored.rar", Self.stored5))
        let out = folder.appendingPathComponent("out")
        try await Archives.extract(.zip, from: zip, into: out)
        XCTAssertEqual(try text("out/helloworld.txt"), "hello libarchive test suite!\n")
    }

    private func assertRefused(_ input: InputFile, _ message: String) async throws {
        let before = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        do {
            _ = try await JobRunner.run(ExtractArchiveConverter(), on: input)
            XCTFail("extracted \(input.url.lastPathComponent)")
        } catch { XCTAssertTrue(error.localizedDescription.contains(message), error.localizedDescription) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), before.sorted(), "left something behind")
    }

    func testRefusesPasswordsAndSplitArchives() async throws {
        try await assertRefused(input("secret.rar", Self.encrypted4), "password-protected")

        // RAR 5 with encrypted headers: an encryption header comes first.
        let signature = Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00])
        try await assertRefused(input("hidden.rar", signature + Data([0, 0, 0, 0, 3, 4, 0, 0])), "password-protected")
        // RAR 5 with one encrypted file: main header, then a file header
        // whose extra area holds record type 1.
        let main = Data([0, 0, 0, 0, 3, 1, 0, 0]), file = Data([0, 0, 0, 0, 6, 2, 1, 2, 9, 1, 1])
        try await assertRefused(input("file.rar", signature + main + file), "password-protected")
        try await assertRefused(input("movie.part1.rar", signature + Data([0, 0, 0, 0, 3, 1, 0, 1])), "split RAR archive")
    }

    func testDamagedArchivesFail() async throws {
        let data = try XCTUnwrap(Data(base64Encoded: Self.version5))
        try await assertRefused(input("cut.rar", data.prefix(200)), "tar")
        try await assertRefused(input("text.rar", Data("not really".utf8)), "tar")
    }
}
